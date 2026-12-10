use keycorrect_core::{Callbacks, Edit, EditPlan, Engine, Focus, Input};
use unicode_segmentation::UnicodeSegmentation;

struct Field<'a> {
    text: String,
    focus: Focus,
    fail_apply: bool,
    candidate: Option<&'a str>,
    lookups: Vec<String>,
    focus_reads: Vec<String>,
    changes: Vec<(String, String, String, bool)>,
}

impl Default for Field<'_> {
    fn default() -> Self {
        Self {
            text: String::new(),
            focus: Focus::Confirmed,
            fail_apply: false,
            candidate: None,
            lookups: Vec::new(),
            focus_reads: Vec::new(),
            changes: Vec::new(),
        }
    }
}

impl Field<'_> {
    fn backspace(&mut self) {
        if let Some((start, _)) = self.text.grapheme_indices(true).next_back() {
            self.text.truncate(start);
        }
    }
}

impl Callbacks for Field<'_> {
    fn spell(&mut self, core: &str, _raw: &str) -> Option<String> {
        self.lookups.push(core.into());
        self.candidate
            .or(match core {
                "voce" => Some("você"),
                "battata" => Some("batata"),
                "Voce" => Some("Você"),
                "d'avocé" => Some("d'avocê"),
                "cañao" => Some("canção"),
                _ => None,
            })
            .map(str::to_owned)
    }

    fn focus(&mut self, text: &str) -> Focus {
        self.focus_reads.push(text.into());
        match self.focus {
            Focus::Confirmed
                if !self.text.strip_suffix(text).is_some_and(|prefix| {
                    prefix.chars().next_back().is_none_or(char::is_whitespace)
                }) =>
            {
                Focus::Contradicted
            }
            status => status,
        }
    }

    fn apply(&mut self, edit: Edit<'_>) -> bool {
        if self.fail_apply {
            return false;
        }
        for _ in 0..edit.plan.delete_count {
            self.backspace();
        }
        self.text.push_str(edit.plan.insert);
        self.changes.push((
            edit.original.into(),
            edit.corrected.into(),
            edit.core.into(),
            edit.undo,
        ));
        true
    }
}

#[derive(Default)]
struct Session<'a> {
    engine: Engine,
    field: Field<'a>,
    time: u64,
    pid: i32,
}

impl Session<'_> {
    fn event(&mut self, input: Input<'_>, repeated: bool) -> bool {
        self.time += 1;
        let swallowed =
            self.engine
                .handle(input, self.pid + 100, self.time, repeated, &mut self.field);
        if !swallowed {
            match input {
                Input::Text(text) => self.field.text.push_str(text),
                Input::Space => self.field.text.push(' '),
                Input::Return => self.field.text.push('\n'),
                Input::Backspace => self.field.backspace(),
                Input::Unreliable | Input::Reset => {}
            }
        }
        swallowed
    }

    fn word(&mut self, text: &str) {
        for grapheme in text.graphemes(true) {
            self.event(Input::Text(grapheme), false);
        }
    }
}

#[test]
fn corrects_on_space_and_return_and_keeps_valid_words() {
    let mut session = Session::default();
    session.word("voce");
    assert_eq!(session.field.text, "voce");
    assert!(!session.event(Input::Space, false));
    session.word("battata");
    assert!(!session.event(Input::Return, false));
    session.word("esta");
    session.event(Input::Space, false);
    assert_eq!(session.field.text, "você batata\nesta ");
    assert_eq!(session.field.changes.len(), 2);
}

#[test]
fn reads_accessibility_only_before_an_eligible_correction() {
    let mut session = Session::default();
    session.word("esta");
    session.event(Input::Space, false);
    assert!(session.field.focus_reads.is_empty());

    session.word("voce");
    session.event(Input::Space, false);
    assert_eq!(session.field.focus_reads, ["voce"]);
    assert_eq!(session.field.text, "esta você ");
}

#[test]
fn preserves_wrappers_and_accepts_apostrophe_and_letter_from_one_event() {
    let mut session = Session::default();
    session.word("“(battata),”");
    session.event(Input::Space, false);
    session.word("d");
    session.event(Input::Text("'a"), false);
    session.word("vocé");
    session.event(Input::Space, false);
    assert_eq!(session.field.text, "“(batata),” d'avocê ");
    assert_eq!(session.field.changes[0].2, "battata");
}

#[test]
fn backspace_deletes_one_grapheme_and_spell_checks_nfc() {
    let mut session = Session::default();
    session.word("can");
    session.event(Input::Text("\u{303}"), false);
    session.word("x\u{301}");
    session.event(Input::Backspace, false);
    session.word("ao");
    session.event(Input::Space, false);
    assert_eq!(session.field.lookups, ["cañao"]);
    assert_eq!(session.field.text, "canção ");
}

#[test]
fn matching_or_unavailable_focus_permit_a_token_after_reset() {
    for focus in [Focus::Confirmed, Focus::Unavailable] {
        let mut session = Session::default();
        session.field.focus = focus;
        session.event(Input::Reset, false);
        session.word("voce");
        session.event(Input::Space, false);
        assert_eq!(session.field.text, "você ");
    }
}

#[test]
fn contradicted_and_secure_focus_leave_the_field_untouched() {
    for focus in [Focus::Confirmed, Focus::Secure] {
        let mut session = Session::default();
        session.word("voce");
        if matches!(focus, Focus::Confirmed) {
            session.field.text = "outro".into();
        }
        session.field.focus = focus;
        let expected = format!("{} ", session.field.text);
        session.event(Input::Space, false);
        assert_eq!(session.field.text, expected);
        assert!(session.field.changes.is_empty());
    }
}

#[test]
fn skips_ineligible_tokens_without_consulting_spell_service() {
    let mut session = Session::default();
    for token in [
        "https://voce.com",
        "@voce",
        "#voce",
        "voce🙂",
        "/voce",
        "foo.bar",
        "foo@exemplo.com",
        ":voce:",
        "voce123",
        "vOce",
        "v",
        "d''agua",
        "voce..",
        "voce--",
        "voce--battata",
    ] {
        session.word(token);
        session.event(Input::Space, false);
    }
    session.word(&"v".repeat(41));
    session.event(Input::Space, false);
    assert!(session.field.lookups.is_empty());
}

#[test]
fn unreliable_events_resume_tracking_only_after_commit() {
    for kind in [Input::Text("x"), Input::Unreliable] {
        let mut session = Session::default();
        session.event(kind, matches!(kind, Input::Text(_)));
        session.word("voce");
        session.event(Input::Space, false);
        session.word("voce");
        session.event(Input::Space, false);
        assert_eq!(session.field.lookups, ["voce"]);
        assert!(session.field.text.ends_with("voce você "));
    }
}

#[test]
fn length_caps_include_raw_bytes_and_remain_sticky_through_backspace() {
    let tokens = ["v".repeat(65), format!("v{}", "\u{303}".repeat(300))];
    for token in &tokens {
        let mut session = Session::default();
        session.event(Input::Text(token), false);
        for _ in token.graphemes(true) {
            session.event(Input::Backspace, false);
        }
        session.word("voce");
        session.event(Input::Space, false);
        session.word("voce");
        session.event(Input::Space, false);
        assert_eq!(session.field.text, "voce você ");
    }
}

#[test]
fn rejects_bad_candidates_and_only_changes_diacritics_for_titlecase() {
    for (source, suggestion) in [
        ("voce", "voce"),
        ("voce", "Voce"),
        ("voce", "você!"),
        ("voce", "você outro"),
        ("voce", "v🙂"),
        ("voce", "v"),
        ("Voce", "você"),
        ("Voce", "Vida"),
        ("Voce", "VOCÊ"),
        ("VOCE", "VIDA"),
        ("você", "voce\u{302}"),
    ] {
        let mut session = Session::default();
        session.field.candidate = Some(suggestion);
        session.word(source);
        session.event(Input::Space, false);
        assert_eq!(session.field.text, format!("{source} "));
        assert!(session.field.changes.is_empty());
    }
    let mut session = Session::default();
    session.word("Voce");
    session.event(Input::Space, false);
    assert_eq!(session.field.text, "Você ");

    session.field.candidate = Some("NÃO");
    session.word("NAO");
    session.event(Input::Return, false);
    assert_eq!(session.field.text, "Você NÃO\n");
}

#[test]
fn input_accepted_by_spell_service_is_left_alone() {
    let mut session = Session::default();
    session.word("hello");
    session.event(Input::Space, false);
    assert_eq!(session.field.lookups, ["hello"]);
    assert_eq!(session.field.text, "hello ");
    assert!(session.field.changes.is_empty());
}

#[test]
fn edit_plan_changes_only_the_suffix_counting_graphemes() {
    assert_eq!(
        EditPlan::between("battata", "batata"),
        EditPlan {
            delete_count: 4,
            insert: "ata"
        },
    );
    assert_eq!(
        EditPlan::between("ab🙂e\u{301}", "abê"),
        EditPlan {
            delete_count: 2,
            insert: "ê"
        },
    );
}

#[test]
fn immediate_undo_restores_token_and_ignores_core_for_the_session() {
    let mut session = Session::default();
    session.word("(voce)");
    session.event(Input::Space, false);
    assert!(session.event(Input::Backspace, false));
    assert_eq!(session.field.text, "(voce)");
    assert_eq!(
        session.field.changes,
        [
            ("(voce)".into(), "(você)".into(), "voce".into(), false),
            ("(voce)".into(), "(você)".into(), "voce".into(), true),
        ],
    );
    session.event(Input::Space, false);
    session.event(Input::Reset, false);
    session.pid = 7;
    session.word("voce");
    session.event(Input::Space, false);
    assert_eq!(session.field.lookups, ["voce"]);
    assert_eq!(session.field.text, "(voce) voce ");
}

#[test]
fn undo_only_after_immediate_space_at_same_pid_within_deadline() {
    for (delimiter, elapsed, intervene, pid, repeat) in [
        (Input::Return, 0, false, 0, false),
        (Input::Space, 10_000, false, 0, false),
        (Input::Space, 0, true, 0, false),
        (Input::Space, 0, false, 1, false),
        (Input::Space, 0, false, 0, true),
    ] {
        let mut session = Session::default();
        session.word("voce");
        session.event(delimiter, false);
        if intervene {
            session.event(Input::Text("a"), false);
        }
        session.time += elapsed;
        session.pid = pid;
        assert!(!session.event(Input::Backspace, repeat));
        assert_eq!(session.field.changes.len(), 1);
    }
}

#[test]
fn failed_application_does_not_consume_backspace_or_add_session_ignore() {
    let mut session = Session::default();
    session.field.fail_apply = true;
    session.word("voce");
    session.event(Input::Space, false);
    session.field.fail_apply = false;
    assert!(!session.event(Input::Backspace, false));
    assert_eq!(session.field.text, "voce");
    session.event(Input::Space, false);
    session.word("voce");
    session.event(Input::Space, false);
    assert!(session.field.text.ends_with("você "));
    session.field.fail_apply = true;
    assert!(!session.event(Input::Backspace, false));
    session.field.fail_apply = false;
    session.event(Input::Space, false);
    session.word("voce");
    session.event(Input::Space, false);
    assert_eq!(session.field.text, "voce você você ");
}

#[test]
fn pid_gate_and_empty_backspace_prevent_reusing_previous_token() {
    let mut session = Session::default();
    session.word("vo");
    session.pid = 1;
    session.word("ce");
    session.event(Input::Space, false);
    assert!(session.field.changes.is_empty());
    session.event(Input::Backspace, false);
    session.word("battata");
    session.event(Input::Space, false);
    assert_eq!(session.field.text, "vocebattata ");
}

#[test]
fn undo_requires_focus_that_is_still_safe() {
    for focus in [Focus::Contradicted, Focus::Secure] {
        let mut session = Session::default();
        session.word("voce");
        session.event(Input::Space, false);
        session.field.focus = focus;
        assert!(!session.event(Input::Backspace, false));
        assert_eq!(session.field.text, "você");
    }
}

#[test]
fn backspace_passes_through_if_another_field_cannot_be_verified() {
    for initial_focus in [Focus::Confirmed, Focus::Unavailable] {
        let mut session = Session::default();
        session.field.focus = initial_focus;
        session.word("battata");
        session.event(Input::Space, false);
        assert_eq!(session.field.text, "batata ");

        session.field.text = "ABCD".into();
        session.field.focus = Focus::Unavailable;
        assert!(!session.event(Input::Backspace, false));
        assert_eq!(session.field.text, "ABC");
    }
}

#[test]
fn backspace_over_boundary_requires_confirmed_focus_until_next_boundary() {
    let mut session = Session::default();
    session.field.focus = Focus::Unavailable;
    session.word("https://");
    session.event(Input::Space, false);
    session.event(Input::Backspace, false);
    session.word("x");
    session.event(Input::Backspace, false);
    session.word("battata");
    session.event(Input::Space, false);
    session.word("battata");
    session.event(Input::Space, false);
    assert_eq!(session.field.text, "https://battata batata ");
}

#[test]
fn confirmed_boundary_permits_correction_after_empty_backspace() {
    let mut session = Session::default();
    session.field.text = "prefix ".into();
    session.event(Input::Space, false);
    session.event(Input::Backspace, false);
    session.word("battata");
    session.event(Input::Space, false);
    assert_eq!(session.field.text, "prefix batata ");
}

#[test]
fn session_ignore_matches_case_and_canonical_equivalents() {
    let mut session = Session::default();
    session.field.candidate = Some("você");
    session.word("vocé");
    session.event(Input::Space, false);
    assert!(session.event(Input::Backspace, false));
    session.event(Input::Space, false);
    session.field.candidate = Some("Você");
    session.word("Voce\u{301}");
    session.event(Input::Space, false);
    assert_eq!(session.field.lookups, ["vocé"]);
    assert_eq!(session.field.text, "vocé Voce\u{301} ");
}

#[test]
fn rejects_corrections_that_expand_the_whole_token_past_64_graphemes() {
    let mut session = Session::default();
    session.field.candidate = Some("aplicativo");
    let token = format!("plicativo{}", ")".repeat(55));
    session.word(&token);
    session.event(Input::Space, false);
    assert_eq!(session.field.text, format!("{token} "));
}

#[test]
fn rejects_corrections_that_expand_the_whole_token_past_512_bytes() {
    let candidate = format!("a{}b", "\u{303}".repeat(255));
    let mut session = Session::default();
    session.field.candidate = Some(&candidate);
    session.word("(abc)");
    session.event(Input::Return, false);
    assert_eq!(session.field.text, "(abc)\n");
}
