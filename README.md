# KeyCorrect

KeyCorrect is a spelling corrector for the menu bar on macOS 27 and Apple silicon. It restores missing Brazilian Portuguese accents using a local dictionary, corrects supported subject–verb agreement, and uses AppKit’s spelling service for other spelling corrections. Word-level edits are applied before Space or Return in most apps. In the native WhatsApp app with Brazilian Portuguese selected, word and sentence corrections run together after 1.8 seconds without keyboard activity when the caret and draft can be verified. With verified text context, KeyCorrect capitalizes the first word of a sentence and turns two quick presses of Space into a period followed by one space. Its Rust engine tracks the current token, checks whether the edit is eligible, and computes the smallest replacement.

## Install

1. Clone the repository and build the app from source with Xcode 27 and Rust. Run `./scripts/bundle.sh --app-only` from the repository root. [Build instructions](#build-and-test)
2. Copy `dist/KeyCorrect.app` to **Applications** and open it there.
3. Grant **Accessibility** in the KeyCorrect setup window. If the app needs another permission, follow the instructions in that window. The menu bar icon shows the current status.

## Use

- **Language** selects the primary dictionary. **Also accept words in** preserves valid words during the AppKit spelling lookup. In Brazilian Portuguese mode, unambiguous accent restoration has priority.
- **Enabled** pauses correction everywhere. **Correct in …** changes the setting for the current app. Correction is off by default in terminals, code editors, and password managers.
- **Backspace** immediately after a Space-triggered correction restores the original word, removes the space, and ignores that word until KeyCorrect quits, provided the app can confirm focus. **Never correct** in the recent corrections menu saves that choice for future sessions.
- **Launch at Login** is optional. Enable it from a copy in **Applications** and approve the login item in System Settings if prompted.

Accessibility lets KeyCorrect receive keystrokes and apply corrections in the focused app. KeyCorrect holds the current token and, when enabled, up to 10 recent corrections in memory. It saves settings and words you explicitly choose to ignore. The app works offline and does not log keystrokes.

## Limitations

- Space and Return trigger word correction outside the Brazilian Portuguese WhatsApp review. The WhatsApp timer starts after a text edit and restarts with further typing, including when a draft has no closing punctuation. The review edits only an unchanged draft with the caret at the end. Return cancels a pending review and is forwarded immediately. LanguageTool and its Portuguese dictionary help distinguish verbs from nouns, rank spelling suggestions with the surrounding sentence, and correct supported cases of agreement, crase, and impersonal verbs. Colloquial forms such as `tá` keep their register. The review makes up to three passes so later checks can use the corrected context. Backspace can undo a verified draft edit. Capitalization requires a verified beginning of a field, a new line, or sentence-ending punctuation. Two Space presses within 500 ms insert a period and one space after an eligible word. A second Space within that interval after an existing period is skipped. Punctuation stays with the word until the next delimiter. Return may send a message, so corrections triggered by Return do not support immediate undo.
- Hyphenated words, digits, mixed capitalization, URLs, mentions, and other technical tokens pass through as typed. Words with more than one possible accent pattern, such as `esta` and `está`, are preserved when the intended spelling is ambiguous.
- With a clear complement, Brazilian Portuguese also restores the verb in phrases such as `não e isso → não é isso`. Conjunctions such as `pão e leite` are preserved. Outside the WhatsApp draft review, agreement is limited to supported verbs with an explicit subject at the beginning of the sentence and requires Accessibility to confirm the text.
- Correction pauses with composing input methods. Ambiguous dead keys and the press-and-hold accent picker can cause KeyCorrect to skip the current token.
- Dictation, paste, and autofill can change text outside the observed keystroke stream. If the focused app does not expose text through Accessibility, KeyCorrect may use the token it observed. Undo requires Accessibility to confirm the field and its text.
- Spotlight and other panels that do not become the active app follow the settings of the app behind them. An ad hoc signed update may require a new Accessibility grant.
- The M0 probe records which macOS behaviors were measured and which still need an interactive session with Accessibility. [M0 findings](docs/m0.md)

## Build and test

Select Xcode 27 and install Rust, then run the following commands.

```sh
cargo test --locked --manifest-path rust/Cargo.toml
./scripts/build-core.sh
swift test
./scripts/bundle.sh
```

Packaging downloads the pinned LanguageTool 6.6 and Temurin Java build dependencies into `.build/grammar` and embeds the runtime. The installed app reviews drafts locally through a child process using private pipes.

Packaging creates `dist/KeyCorrect.dmg` and its SHA-256 checksum without launching the app. Use `./scripts/bundle.sh --app-only` for a local app bundle in `dist`. The Codex **Run** action uses `script/build_and_run.sh` to open that bundle.

## Uninstall

Turn off **Launch at Login** if it is enabled and select **Quit** from the menu. Move KeyCorrect from **Applications** to the Trash and remove its entry in **System Settings › Privacy & Security › Accessibility**. If the app requested **Input Monitoring**, remove its entry there as well.

## Specification

### Goal

Correct words just typed in the focused app using the macOS spelling dictionary for the chosen language. The motivating case is WhatsApp on Mac Catalyst. It can suggest a correction for words such as `voce` and still leave them as typed even when automatic spelling correction is enabled. The same integration can correct words in Electron apps and text fields elsewhere. The app corrects the current token. In Brazilian Portuguese it can also use verified preceding text for agreement, for example `Nós vai → Nós vamos` and `Eles tem → Eles têm`.

### Architecture

| Component | Responsibility |
|---|---|
| SwiftUI and AppKit | Native menu, settings, permissions, preferences, login item, dictionary access, and contextual agreement. The app uses `LSUIElement` and opens settings or setup windows as needed. |
| Swift keyboard adapter | Active session event tap, event classification, per-app settings, pausing for IMEs and Secure Input, focus checking, and injection of Backspace and Unicode events. |
| Rust engine | Token state, word classification, local accent lookup, candidate validation, grapheme-based edit plans, and immediate undo. |
| C bridge | Synchronous calls that borrow UTF-8 for the duration of each call. Swift provides spelling, focus verification, and event injection. Rust suppresses Backspace only after the undo edit has been posted. The executable links the Rust library statically. |

The project structure follows the SwiftPM and C integration described by Diego Rojas. The build uses the SwiftPM, SwiftUI, and packaging workflows from the official macOS app plugin. [Integrating Rust and SwiftUI](https://dfrojas.com/software/integrating-Rust-and-SwiftUI.html) · [Build macOS Apps](https://github.com/openai/plugins/tree/main/plugins/build-macos-apps)

### Events and per-app scope

- The tap observes key-down and mouse-down events. It runs on the main run loop in common modes so `NSSpellChecker` and event injection can run in the same callback. Space or Return ends the token when the key code, modifiers, and text match the delimiter. The tap proxy posts the replacement before the original event, including when Return sends a message.
- A click, app switch, Command or Control shortcut, Tab, Escape, or cursor movement resets the token. Option on its own can produce text. A plain Backspace shortens the token. Repeated letters, dead keys, and ambiguous composition make the current token ineligible. KeyCorrect marks and ignores events it injects.
- Changing input sources resets tracking. An input method other than a keyboard layout pauses correction. The app checks Secure Input before editing. The runtime handles permission revocation, wake, and tap disablement. After four timeouts within a minute, the app waits for **Resume**. Turning off the global toggle disables the tap.
- Correction starts enabled outside KeyCorrect itself and a list covering terminals, editors, password managers, and remote desktop clients. The list includes Terminal, Rex, Xcode, VS Code, and JetBrains apps. Per-app preferences override these defaults. KeyCorrect itself is always excluded.

### Tokens, dictionaries, and focus

The keyboard token is the source of the word. It holds up to 64 graphemes and 512 bytes. Sequences that may turn into ellipses or dashes, key repetition, and other ambiguous input make the word ineligible until the next delimiter. The engine separates leading and trailing punctuation from the word, checks the word in NFC, and uses the original graphemes to compute the edit.

The word must contain 2 to 40 graphemes, with letters and internal apostrophes only. It can be lowercase, begin with a single capital letter, or be all caps. URLs, email addresses, hashtags, mentions, emoji, paths, hyphens, digits, snake_case, and mixed case pass through. Words beginning with a capital letter and all-caps words can receive diacritic changes only. Supported surrounding punctuation is preserved. For example, `voce,` can become `você,` at the next Space.

Brazilian Portuguese uses a local accent index derived from VERO. It restores a unique spelling with the same letters, keeps already typed accents, and preserves ambiguous forms. When the index has no entry, KeyCorrect asks `NSSpellChecker` for a direct correction with an explicit language, the full UTF-16 range, and its own spell document tag. For Brazilian Portuguese, AppKit typo corrections consider one-letter omissions, additions, substitutions, and adjacent transpositions. The WhatsApp draft review also ranks spelling alternatives using Portuguese word frequencies from wordfreq and word-pair, trigram, and sentence co-occurrence counts from Tatoeba. The review filters out optional style and register suggestions. It keeps the original spelling when the leading alternative has insufficient support. The AppKit path preserves words valid in the primary or an additional accepted dictionary. Explicitly ignored words are preserved on all paths. The initial language is `pt_BR` when available, otherwise the first compatible macOS dictionary.

Before applying an edit, the Accessibility (AX) check inspects secure or protected fields, focus, the selection, and a short segment before the caret, with a 50 ms budget. Mismatched text or an active selection prevents the edit. If the field shows a prefix of at least half the token with at most two graphemes missing, the check reads it again within the same budget and requires the full token. Small fields that provide a character count and value can be read when range lookup is unavailable. When the field does not expose this information, the captured token can be used, including for the first word after a click. After Backspace on an empty token, correction requires an AX-confirmed word boundary until the next delimiter. KeyCorrect leaves the focused apps' Accessibility settings as they are.

### Apply and undo

The edit plan preserves the longest common prefix and deletes only the remaining graphemes. The injector posts Backspace and Unicode key-down and key-up pairs, with one grapheme per Unicode event. It clears modifier flags and leaves the clipboard untouched.

The next Backspace can undo a Space-triggered correction within 10 seconds in the same field, provided Accessibility confirms the corrected text and space. Undo removes the space, restores the token, marks the recent entry as reverted, and ignores the word until the app quits. A click, another keystroke, or an app switch cancels pending undo. Return never enables undo. **Never correct** in the recent corrections menu adds the word to the private persistent list. The AppKit lookup respects learned words, and KeyCorrect leaves the global dictionary untouched.

### Interface, permissions, and privacy

The menu includes status, the global toggle, the focused app's setting, the primary language, additional accepted languages, recent corrections, Launch at Login, Settings, and Quit. Settings shows per-app overrides and apps disabled by default, ignored words, the history toggle, and permission status. The interface is in English.

On first launch, setup explains local processing, requests Accessibility, and tracks its status. If the tap still needs Input Monitoring or a relaunch, the interface offers the next action. The login item uses `SMAppService.mainApp`. The app runs outside App Sandbox and the executable in the DMG uses Hardened Runtime.

The current token, pending undo, session-only ignored words, and up to 10 optional recent entries stay in memory. **Clear** removes recent entries. The app writes only preferences and words explicitly chosen for the ignore list. It never sends keystrokes over the network or logs text or key codes. The development probe is excluded from the bundle.

### Validation

- Simulated text field tests cover spelling, punctuation, Unicode input, eligibility checks, token state, minimal edits, and undo. Swift tests also cover keyboard classification, AX suffix matching, dictionary selection, and the Rust bridge.
- The macOS probe checked candidates for 30 words, latency, the spelling APIs, behavior with system autocorrection disabled, and permission preflights. [M0 findings and reproduction steps](docs/m0.md)
- Interactive validation still requires a running app with its permissions granted. It covers typing, Return-to-send, and Backspace in WhatsApp and Slack, editable fields and address bars in browsers, Notes with native autocorrection, excluded terminals and editors, secure fields, dead keys, press-and-hold accents, IMEs, app switching, and permission revocation.

## License

KeyCorrect uses the [BSD Zero Clause License (0BSD)](LICENSE). Third-party components have [their own notices](Resources/Third-Party-Notices.txt).
