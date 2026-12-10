mod accents;
mod ffi;

use std::collections::HashSet;
use std::mem;
use unicode_normalization::{UnicodeNormalization, char::is_combining_mark};
use unicode_segmentation::UnicodeSegmentation;

const MAX_TOKEN_GRAPHEMES: usize = 64;
const MAX_TOKEN_BYTES: usize = 512;
const UNDO_WINDOW_MS: u64 = 10_000;
const DOUBLE_SPACE_MS: u64 = 500;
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
    SentenceStart,
    Unavailable,
    Contradicted,
    Secure,
}

impl Focus {
    fn confirmed(self) -> bool {
        matches!(self, Self::Confirmed | Self::SentenceStart)
    }

    fn permits_correction(self, prefix_unreliable: bool) -> bool {
        self.confirmed() || (!prefix_unreliable && matches!(self, Self::Unavailable))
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
    fn sentence_formatting(&self) -> bool {
        false
    }

    fn brazilian_portuguese(&self) -> bool {
        false
    }
    fn spell(&mut self, core: &str, raw: &str) -> Option<String>;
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

#[derive(Clone, Copy, PartialEq, Eq)]
enum LetterCase {
    Lower,
    InitialUpper,
    Upper,
}

fn word_case(core: &str) -> Option<LetterCase> {
    let first = core.chars().next()?;
    let letter_case = if first.is_uppercase() && !core.chars().any(char::is_lowercase) {
        LetterCase::Upper
    } else if first.is_uppercase() {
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
        let permitted_case = if letter_case == LetterCase::Upper
            || (initial && letter_case == LetterCase::InitialUpper)
        {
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
    (previous_was_letter && (1..=40).contains(&count)).then_some(letter_case)
}

fn ignore_key(core: &str) -> String {
    core.to_lowercase().nfc().collect()
}

fn proposed_change(
    raw: String,
    callbacks: &mut impl Callbacks,
    ignores: &HashSet<String>,
    prefix_unreliable: bool,
    unaccented_verb: Option<&str>,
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

    let spelling = (core.graphemes(true).count() >= 2)
        .then(|| callbacks.spell(&core, &raw))
        .flatten()
        .filter(|suggestion| suggestion.len() <= MAX_TOKEN_BYTES)
        .map(|suggestion| suggestion.nfc().collect::<String>())
        .filter(|candidate| {
            candidate.graphemes(true).count() >= 2
                && candidate != &core
                && word_case(candidate) == Some(letter_case)
                && (letter_case == LetterCase::Lower
                    || core
                        .nfd()
                        .filter(|&c| !is_combining_mark(c))
                        .eq(candidate.nfd().filter(|&c| !is_combining_mark(c))))
        });
    let capitalize = callbacks.sentence_formatting() && letter_case == LetterCase::Lower;
    let mut replacement = spelling.unwrap_or_else(|| core.clone());
    if let Some(negation) = unaccented_verb
        && prefix_end == 0
        && !prefix_unreliable
        && matches!(
            replacement.as_str(),
            "isso"
                | "isto"
                | "aquilo"
                | "verdade"
                | "possível"
                | "necessário"
                | "suficiente"
                | "justo"
                | "normal"
                | "sério"
                | "obrigatório"
                | "permitido"
                | "fácil"
                | "difícil"
        )
    {
        let original = format!("{negation} e {raw}");
        let focus = callbacks.focus(&original);
        if focus.permits_correction(false) {
            let negation = match (negation, focus) {
                ("não", Focus::SentenceStart) => "Não",
                ("nao", Focus::SentenceStart) => "Nao",
                _ => negation,
            };
            return Some(Change {
                original,
                corrected: format!("{negation} é {replacement}{}", &raw[suffix_start..]),
                core,
            });
        }
    }
    if !capitalize && replacement == core {
        return None;
    }
    let focus = callbacks.focus(&raw);
    if !focus.permits_correction(prefix_unreliable) {
        return None;
    }

    if capitalize && matches!(focus, Focus::SentenceStart) {
        let first = replacement.chars().next()?;
        replacement.replace_range(..first.len_utf8(), &first.to_uppercase().to_string());
    }
    if replacement == core {
        return None;
    }
    let corrected = format!(
        "{}{replacement}{}",
        &raw[..prefix_end],
        &raw[suffix_start..]
    );
    if corrected.len() > MAX_TOKEN_BYTES || corrected.graphemes(true).count() > MAX_TOKEN_GRAPHEMES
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

struct PendingSpace {
    word: String,
    posted_at_ms: u64,
}

impl PendingSpace {
    fn new(word: &str, posted_at_ms: u64) -> Option<Self> {
        let core = word
            .strip_suffix('.')
            .unwrap_or(word)
            .trim_start_matches(|c| LEADING.contains(c));
        word_case(core)?;
        Some(Self {
            word: word.into(),
            posted_at_ms,
        })
    }
}

#[derive(Clone)]
enum PrecedingWords {
    Negation(String),
    VerbWithoutAccent(String),
}

impl PrecedingWords {
    fn after(previous: Option<Self>, word: &str) -> Option<Self> {
        match (previous, word) {
            (_, "nao" | "não" | "Nao" | "Não") => Some(Self::Negation(word.into())),
            (Some(Self::Negation(word)), "e") => Some(Self::VerbWithoutAccent(word)),
            _ => None,
        }
    }
}

#[derive(Default)]
pub struct Engine {
    token: Token,
    prefix_unreliable: bool,
    pid: Option<i32>,
    pending_undo: Option<PendingUndo>,
    pending_space: Option<PendingSpace>,
    preceding_words: Option<PrecedingWords>,
    ignores: HashSet<String>,
}

impl Engine {
    pub fn reset(&mut self) {
        self.pid = None;
        self.token = Token::default();
        self.prefix_unreliable = false;
        self.pending_undo = None;
        self.pending_space = None;
        self.preceding_words = None;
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
        let previous_space = self.pending_space.take();
        if repeated {
            self.preceding_words = None;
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
                self.preceding_words = None;
                if let Some(PendingUndo {
                    change,
                    posted_at_ms,
                }) = pending
                    && monotonic_ms
                        .checked_sub(posted_at_ms)
                        .is_some_and(|elapsed| elapsed <= UNDO_WINDOW_MS)
                    && callbacks
                        .focus(&format!("{} ", change.corrected))
                        .confirmed()
                    && change.apply(callbacks, true)
                {
                    if !change.core.is_empty() {
                        let last = change.original.rsplit(' ').next().unwrap_or_default();
                        self.token = Token::Suppressed(last.into());
                        self.ignores.insert(ignore_key(&change.core));
                    }
                    return true;
                }
                self.prefix_unreliable |= self.token.backspace();
            }
            Input::Space | Input::Return => {
                let prefix_unreliable = mem::take(&mut self.prefix_unreliable);
                let preceding = self.preceding_words.take();
                let Token::Tracking(raw) = mem::take(&mut self.token) else {
                    return false;
                };
                let space = matches!(input, Input::Space);
                if space
                    && raw.is_empty()
                    && let Some(previous) = previous_space
                    && monotonic_ms
                        .checked_sub(previous.posted_at_ms)
                        .is_some_and(|elapsed| elapsed <= DOUBLE_SPACE_MS)
                {
                    let original = format!("{} ", previous.word);
                    if callbacks.focus(&original).confirmed() {
                        if previous.word.ends_with('.') {
                            return true;
                        }
                        let change = Change {
                            corrected: format!("{}.", previous.word),
                            original,
                            core: String::new(),
                        };
                        if change.apply(callbacks, false) {
                            self.pending_undo = Some(PendingUndo {
                                change,
                                posted_at_ms: monotonic_ms,
                            });
                        }
                    }
                    return false;
                }
                if space && !prefix_unreliable && callbacks.sentence_formatting() {
                    self.pending_space = PendingSpace::new(&raw, monotonic_ms);
                }
                let unaccented_verb = match preceding.as_ref() {
                    Some(PrecedingWords::VerbWithoutAccent(word)) => Some(word.as_str()),
                    _ => None,
                };
                if space && !prefix_unreliable && callbacks.brazilian_portuguese() {
                    self.preceding_words = PrecedingWords::after(preceding.clone(), &raw);
                }
                if let Some(change) = proposed_change(
                    raw,
                    callbacks,
                    &self.ignores,
                    prefix_unreliable,
                    unaccented_verb,
                ) && change.apply(callbacks, false)
                    && space
                {
                    if let Some(pending) = self.pending_space.as_mut() {
                        pending.word.clone_from(&change.corrected);
                    }
                    self.preceding_words = match self.preceding_words.take() {
                        Some(PrecedingWords::Negation(_)) => {
                            PrecedingWords::after(None, &change.corrected)
                        }
                        other => other,
                    };
                    self.pending_undo = Some(PendingUndo {
                        change,
                        posted_at_ms: monotonic_ms,
                    });
                }
            }
            Input::Unreliable => {
                self.preceding_words = None;
                self.token = Token::Unreliable;
            }
            Input::Reset => self.reset(),
        }
        false
    }
}
