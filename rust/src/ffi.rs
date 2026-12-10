use crate::accents::{self, AccentMatch};
use crate::{Callbacks, Edit, Engine, Focus, Input, MAX_TOKEN_BYTES};
use std::{ffi::c_void, slice, str};

type Spell =
    unsafe extern "C" fn(*mut c_void, *const u8, usize, *const u8, usize, *mut u8, usize) -> usize;
type ReadFocus = unsafe extern "C" fn(*mut c_void, *const u8, usize) -> u32;
type Apply = unsafe extern "C" fn(
    *mut c_void,
    usize,
    *const u8,
    usize,
    bool,
    *const u8,
    usize,
    *const u8,
    usize,
    *const u8,
    usize,
) -> bool;

struct ForeignCallbacks {
    context: *mut c_void,
    brazilian_portuguese: bool,
    spell: Option<Spell>,
    focus: Option<ReadFocus>,
    apply: Option<Apply>,
}

impl Callbacks for ForeignCallbacks {
    fn brazilian_portuguese(&self) -> bool {
        self.brazilian_portuguese
    }
    fn sentence_formatting(&self) -> bool {
        true
    }

    fn spell(&mut self, core: &str, raw: &str) -> Option<String> {
        let spell = self.spell?;
        self.apply?;
        let mut output = [0; MAX_TOKEN_BYTES];
        // C owns the callbacks and context for this synchronous invocation.
        let written = unsafe {
            spell(
                self.context,
                core.as_ptr(),
                core.len(),
                raw.as_ptr(),
                raw.len(),
                output.as_mut_ptr(),
                output.len(),
            )
        };
        str::from_utf8(output.get(..written)?)
            .ok()
            .map(str::to_owned)
    }

    fn focus(&mut self, text: &str) -> Focus {
        let Some(focus) = self.focus else {
            return Focus::Unavailable;
        };
        match unsafe { focus(self.context, text.as_ptr(), text.len()) } {
            0 => Focus::Confirmed,
            1 => Focus::Unavailable,
            3 => Focus::Secure,
            4 => Focus::SentenceStart,
            _ => Focus::Contradicted,
        }
    }

    fn apply(&mut self, edit: Edit<'_>) -> bool {
        let Some(apply) = self.apply else {
            return false;
        };
        unsafe {
            apply(
                self.context,
                edit.plan.delete_count,
                edit.plan.insert.as_ptr(),
                edit.plan.insert.len(),
                edit.undo,
                edit.original.as_ptr(),
                edit.original.len(),
                edit.corrected.as_ptr(),
                edit.corrected.len(),
                edit.core.as_ptr(),
                edit.core.len(),
            )
        }
    }
}

#[unsafe(no_mangle)]
extern "C" fn kc_engine_new() -> *mut Engine {
    Box::into_raw(Box::new(Engine::default()))
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kc_engine_free(engine: *mut Engine) {
    if !engine.is_null() {
        // The caller transfers ownership of the pointer returned by kc_engine_new.
        drop(unsafe { Box::from_raw(engine) });
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kc_engine_reset(engine: *mut Engine) {
    // Non-null handles must belong to the caller and be exclusively borrowed.
    if let Some(engine) = unsafe { engine.as_mut() } {
        engine.reset();
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kc_engine_handle(
    engine: *mut Engine,
    kind: u32,
    pid: i32,
    monotonic_ms: u64,
    text: *const u8,
    text_len: usize,
    repeated: bool,
    context: *mut c_void,
    brazilian_portuguese: bool,
    spell: Option<Spell>,
    focus: Option<ReadFocus>,
    apply: Option<Apply>,
) -> bool {
    // Non-null handles must belong to the caller and be exclusively borrowed.
    let Some(engine) = (unsafe { engine.as_mut() }) else {
        return false;
    };
    let input = match kind {
        0 if !text.is_null() && (1..=MAX_TOKEN_BYTES).contains(&text_len) => {
            // C supplies readable storage for this bounded slice until the call returns.
            let bytes = unsafe { slice::from_raw_parts(text, text_len) };
            str::from_utf8(bytes).map_or(Input::Unreliable, Input::Text)
        }
        1 => Input::Backspace,
        2 => Input::Space,
        3 => Input::Return,
        4 => Input::Reset,
        _ => Input::Unreliable,
    };
    engine.handle(
        input,
        pid,
        monotonic_ms,
        repeated,
        &mut ForeignCallbacks {
            context,
            brazilian_portuguese,
            spell,
            focus,
            apply,
        },
    )
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kc_pt_br_accents(
    word: *const u8,
    len: usize,
    out: *mut u8,
    capacity: usize,
) -> isize {
    if word.is_null() || out.is_null() || !(1..=MAX_TOKEN_BYTES).contains(&len) {
        return 0;
    }
    // The C caller supplies readable input and writable, nonoverlapping output.
    let Ok(word) = str::from_utf8(unsafe { slice::from_raw_parts(word, len) }) else {
        return 0;
    };
    match accents::lookup(word) {
        AccentMatch::Missing => 0,
        AccentMatch::Keep => -1,
        AccentMatch::Replace(result) if result.len() <= capacity => {
            unsafe { std::ptr::copy_nonoverlapping(result.as_ptr(), out, result.len()) };
            result.len() as isize
        }
        AccentMatch::Replace(_) => 0,
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kc_pt_zipf(word: *const u8, len: usize) -> u16 {
    if word.is_null() || !(1..=MAX_TOKEN_BYTES).contains(&len) {
        return 0;
    }
    // The C caller supplies a readable UTF-8 buffer for this call.
    let bytes = unsafe { slice::from_raw_parts(word, len) };
    str::from_utf8(bytes).map_or(0, accents::zipf)
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kc_pt_context_count(key: *const u8, len: usize) -> u32 {
    if key.is_null() || !(1..=MAX_TOKEN_BYTES).contains(&len) {
        return 0;
    }
    // The C caller supplies a readable UTF-8 buffer for this call.
    let bytes = unsafe { slice::from_raw_parts(key, len) };
    str::from_utf8(bytes).map_or(0, accents::context_count)
}
