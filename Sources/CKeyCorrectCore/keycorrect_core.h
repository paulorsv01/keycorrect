#ifndef KEYCORRECT_CORE_H
#define KEYCORRECT_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct KC_Engine KC_Engine;

enum {
    KC_INPUT_TEXT = 0,
    KC_INPUT_BACKSPACE = 1,
    KC_INPUT_SPACE = 2,
    KC_INPUT_RETURN = 3,
    KC_INPUT_RESET = 4,
    KC_INPUT_UNRELIABLE = 5,
};

enum {
    KC_FOCUS_CONFIRMED = 0,
    KC_FOCUS_UNAVAILABLE = 1,
    KC_FOCUS_CONTRADICTED = 2,
    KC_FOCUS_SECURE = 3,
    KC_FOCUS_SENTENCE_START = 4,
};

/*
 * All strings are length-delimited UTF-8. Pointers borrow storage only until
 * the callback returns. Callbacks run synchronously on the caller's thread.
 * Never reenter, release, or concurrently access the same engine.
 *
 * spell receives the NFC core and the raw token including wrappers. Copy a single
 * candidate to out and return its byte length, or return 0 to leave it alone.
 * An oversized or invalid UTF-8 result is treated as no candidate.
 *
 * focus receives the raw tracked token (including wrappers), plus its Space
 * delimiter when checking undo. If unavailable, return KC_FOCUS_UNAVAILABLE.
 * Sentence start also indicates confirmed focus. Undo requires confirmed focus.
 * Unknown statuses are handled as contradicted focus.
 *
 * apply receives a count of extended graphemes to delete. On correction,
 * insert replaces the changed suffix and the caller forwards the delimiter.
 * On undo, deletes include the previously forwarded space. original and
 * corrected always describe the forward change, with wrappers; core is the
 * original NFC core (empty for a double-Space period). Return true only when the edit was posted.
 */
typedef size_t (*KC_SpellCallback)(void *context, const uint8_t *core, size_t core_len,
                                   const uint8_t *raw, size_t raw_len,
                                   uint8_t *out, size_t out_capacity);
typedef uint32_t (*KC_FocusCallback)(void *context, const uint8_t *text, size_t text_len);
typedef bool (*KC_ApplyCallback)(void *context, size_t delete_count,
                                 const uint8_t *insert, size_t insert_len, bool undo,
                                 const uint8_t *original, size_t original_len,
                                 const uint8_t *corrected, size_t corrected_len,
                                 const uint8_t *core, size_t core_len);

/* Returns bytes written, -1 to preserve the input, or 0 for no local match. */
ptrdiff_t kc_pt_br_accents(const uint8_t *word, size_t len, uint8_t *out, size_t capacity);

/* Portuguese word frequency in hundredths of Zipf, or zero if absent. */
uint16_t kc_pt_zipf(const uint8_t *word, size_t len);
/* Number of corpus occurrences of a word or space-separated word pair. */
uint32_t kc_pt_context_count(const uint8_t *key, size_t len);

KC_Engine *kc_engine_new(void);
void kc_engine_free(KC_Engine *engine);

/* Clears token, PID, and pending undo. Session ignores live until free. */
void kc_engine_reset(KC_Engine *engine);

/*
 * Pass text only for KC_INPUT_TEXT. Empty, invalid, or overlong text and
 * unknown input kinds are treated as unreliable. A nonpositive PID resets
 * tracking. Use one monotonic millisecond clock for all calls.
 * Missing spell/apply callbacks disable correction. Missing focus is
 * treated as unavailable. The return value tells the caller to suppress
 * this key event, after a successfully posted undo or a redundant second Space after a period.
 */
bool kc_engine_handle(KC_Engine *engine, uint32_t kind, int32_t pid, uint64_t monotonic_ms,
                      const uint8_t *text, size_t text_len, bool repeated, void *context,
                      bool brazilian_portuguese,
                      KC_SpellCallback spell, KC_FocusCallback focus, KC_ApplyCallback apply);

#ifdef __cplusplus
}
#endif

#endif
