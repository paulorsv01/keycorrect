mod ffi;

use std::collections::HashSet;
use std::mem;
use unicode_normalization::{UnicodeNormalization, char::is_combining_mark};
use unicode_segmentation::UnicodeSegmentation;

const MAX_TOKEN_GRAPHEMES: usize = 64;
const MAX_TOKEN_BYTES: usize = 512;
const UNDO_WINDOW_MS: u64 = 10_000;
const LEADING: &str = "([{\"'“‘¿¡";
const TRAILING: &str = ".,;:!?)]}\"'”’…";

#[derive(Debug, PartialEq, Eq)]
pub struct EditPlan<'a> {
    pub delete_count: usize,
    pub insert: &'a str,
}

impl<'a> EditPlan<'a> {
    pub fn between(original: &str, corrected: &'a str) -> Self {
        let prefix_bytes = original
            .graphemes(true)
            .zip(corrected.graphemes(true))
            .take_while(|(before, after)| before == after)
            .map(|(grapheme, _)| grapheme.len())
            .sum();
        Self {
            delete_count: original[prefix_bytes..].graphemes(true).count(),
            insert: &corrected[prefix_bytes..],
        }
    }
}

#[derive(Clone, Copy)]
pub enum Input<'a> {
    Text(&'a str),
    Backspace,
    Space,
    Return,
    Reset,
    Unreliable,
}

#[derive(Clone, Copy)]
pub enum Focus {
    Confirmed,
    Unavailable,
    Contradicted,
    Secure,
}

impl Focus {
    fn permits_correction(self, prefix_unreliable: bool) -> bool {
        matches!(self, Self::Confirmed) || (!prefix_unreliable && matches!(self, Self::Unavailable))
    }
}

pub struct Edit<'a> {
    pub plan: EditPlan<'a>,
    pub undo: bool,
    pub original: &'a str,
    pub corrected: &'a str,
    pub core: &'a str,
}

pub trait Callbacks {
    fn spell(&mut self, core: &str) -> Option<String>;
    fn focus(&mut self, text: &str) -> Focus;
    fn apply(&mut self, edit: Edit<'_>) -> bool;
}

enum Token {
    Tracking(String),
    Suppressed(String),
    Unreliable,
}

impl Default for Token {
    fn default() -> Self {
        Self::Tracking(String::new())
    }
}

impl Token {
    fn append(&mut self, text: &str) {
        let (Self::Tracking(raw) | Self::Suppressed(raw)) = self else {
            return;
        };
        if text.is_empty()
            || text.len() > MAX_TOKEN_BYTES - raw.len()
            || text.chars().any(|c| c.is_whitespace() || c.is_control())
        {
            *self = Self::Unreliable;
            return;
        }

        raw.push_str(text);
        if raw.contains("..")
            || raw.contains("--")
            || raw.graphemes(true).count() > MAX_TOKEN_GRAPHEMES
        {
            *self = Self::Unreliable;
        }
    }

    fn backspace(&mut self) -> bool {
        let (Self::Tracking(raw) | Self::Suppressed(raw)) = self else {
            return false;
        };
        if let Some((start, _)) = raw.grapheme_indices(true).next_back() {
            raw.truncate(start);
            false
        } else {
            *self = Self::default();
            true
        }
    }
}

#[derive(PartialEq, Eq)]
enum LetterCase {
    Lower,
    InitialUpper,
}

fn word_case(core: &str) -> Option<LetterCase> {
    let first = core.chars().next()?;
    let letter_case = if first.is_uppercase() {
        LetterCase::InitialUpper
    } else {
        LetterCase::Lower
    };

    let mut count = 0;
    let mut previous_was_letter = false;
    for grapheme in core.graphemes(true) {
        let initial = count == 0;
        count += 1;
        if matches!(grapheme, "'" | "’") {
            if !previous_was_letter {
                return None;
            }
            previous_was_letter = false;
            continue;
        }

        let mut scalars = grapheme.chars();
        let base = scalars.next()?;
        let permitted_case = if initial && letter_case == LetterCase::InitialUpper {
            base.is_uppercase()
        } else {
            base.is_lowercase()
        };
        if !base.is_alphabetic()
            || is_combining_mark(base)
            || !permitted_case
            || !scalars.all(is_combining_mark)
        {
            return None;
        }
        previous_was_letter = true;
    }
    (previous_was_letter && (2..=40).contains(&count)).then_some(letter_case)
}

fn ignore_key(core: &str) -> String {
    core.to_lowercase().nfc().collect()
}

fn proposed_change(
    raw: String,
    callbacks: &mut impl Callbacks,
    ignores: &HashSet<String>,
    prefix_unreliable: bool,
) -> Option<Change> {
    let after_leading = raw.trim_start_matches(|c| LEADING.contains(c));
    let prefix_end = raw.len() - after_leading.len();
    let raw_core = after_leading.trim_end_matches(|c| TRAILING.contains(c));
    let suffix_start = prefix_end + raw_core.len();
    let core: String = raw_core.nfc().collect();
    let letter_case = word_case(&core)?;
    if ignores.contains(&ignore_key(&core)) {
        return None;
    }

    let suggestion = callbacks.spell(&core)?;
    if suggestion.len() > MAX_TOKEN_BYTES {
        return None;
    }
    let replacement: String = suggestion.nfc().collect();
    if replacement == core || word_case(&replacement)? != letter_case {
        return None;
    }
    if letter_case == LetterCase::InitialUpper
        && !core
            .nfd()
            .filter(|&c| !is_combining_mark(c))
            .eq(replacement.nfd().filter(|&c| !is_combining_mark(c)))
    {
        return None;
    }
    let corrected = format!(
        "{}{replacement}{}",
        &raw[..prefix_end],
        &raw[suffix_start..]
    );
    if corrected.len() > MAX_TOKEN_BYTES
        || corrected.graphemes(true).count() > MAX_TOKEN_GRAPHEMES
        || !callbacks.focus(&raw).permits_correction(prefix_unreliable)
    {
        return None;
    }
    Some(Change {
        original: raw,
        corrected,
        core,
    })
}

struct Change {
    original: String,
    corrected: String,
    core: String,
}

impl Change {
    fn apply(&self, callbacks: &mut impl Callbacks, undo: bool) -> bool {
        let plan = if undo {
            let mut reverse = EditPlan::between(&self.corrected, &self.original);
            reverse.delete_count += 1;
            reverse
        } else {
            EditPlan::between(&self.original, &self.corrected)
        };
        callbacks.apply(Edit {
            plan,
            undo,
            original: &self.original,
            corrected: &self.corrected,
            core: &self.core,
        })
    }
}

struct PendingUndo {
    change: Change,
    posted_at_ms: u64,
}

#[derive(Default)]
pub struct Engine {
    token: Token,
    prefix_unreliable: bool,
    pid: Option<i32>,
    pending_undo: Option<PendingUndo>,
    ignores: HashSet<String>,
}

impl Engine {
    pub fn reset(&mut self) {
        self.pid = None;
        self.token = Token::default();
        self.prefix_unreliable = false;
        self.pending_undo = None;
    }

    pub fn handle(
        &mut self,
        input: Input<'_>,
        pid: i32,
        monotonic_ms: u64,
        repeated: bool,
        callbacks: &mut impl Callbacks,
    ) -> bool {
        if pid <= 0 || matches!(input, Input::Reset) {
            self.reset();
            return false;
        }
        if self.pid != Some(pid) {
            self.reset();
            self.pid = Some(pid);
        }

        let pending = self.pending_undo.take();
        if repeated {
            self.token = match input {
                Input::Space | Input::Return => {
                    self.prefix_unreliable = false;
                    Token::default()
                }
                _ => Token::Unreliable,
            };
            return false;
        }
        match input {
            Input::Text(text) => self.token.append(text),
            Input::Backspace => {
                if let Some(PendingUndo {
                    change,
                    posted_at_ms,
                }) = pending
                    && monotonic_ms
                        .checked_sub(posted_at_ms)
                        .is_some_and(|elapsed| elapsed <= UNDO_WINDOW_MS)
                    && matches!(
                        callbacks.focus(&format!("{} ", change.corrected)),
                        Focus::Confirmed
                    )
                    && change.apply(callbacks, true)
                {
                    self.token = Token::Suppressed(change.original);
                    self.ignores.insert(ignore_key(&change.core));
                    return true;
                }
                self.prefix_unreliable |= self.token.backspace();
            }
            Input::Space | Input::Return => {
                let prefix_unreliable = mem::take(&mut self.prefix_unreliable);
                if let Token::Tracking(raw) = mem::take(&mut self.token)
                    && let Some(change) =
                        proposed_change(raw, callbacks, &self.ignores, prefix_unreliable)
                    && change.apply(callbacks, false)
                    && matches!(input, Input::Space)
                {
                    self.pending_undo = Some(PendingUndo {
                        change,
                        posted_at_ms: monotonic_ms,
                    });
                }
            }
            Input::Unreliable => self.token = Token::Unreliable,
            Input::Reset => self.reset(),
        }
        false
    }
}
