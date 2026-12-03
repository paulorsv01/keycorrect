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
};

/*
 * All strings are length-delimited UTF-8. Pointers borrow storage only until
 * the callback returns. Callbacks run synchronously on the caller's thread.
 * Never reenter, release, or concurrently access the same engine.
 *
 * spell receives an NFC core without punctuation wrappers. Copy a single
 * candidate to out and return its byte length, or return 0 to leave it alone.
 * An oversized or invalid UTF-8 result is treated as no candidate.
 *
 * focus receives the raw tracked token (including wrappers), plus its Space
 * delimiter when checking undo. If unavailable, return KC_FOCUS_UNAVAILABLE.
 * Undo requires KC_FOCUS_CONFIRMED.
 * Unknown statuses are handled as contradicted focus.
 *
 * apply receives a count of extended graphemes to delete. On correction,
 * insert replaces the changed suffix and the caller forwards the delimiter.
 * On undo, deletes include the previously forwarded space. original and
 * corrected always describe the forward change, with wrappers; core is the
 * original NFC core. Return true only when the edit was posted.
 */
typedef size_t (*KC_SpellCallback)(void *context, const uint8_t *core, size_t core_len,
                                   uint8_t *out, size_t out_capacity);
typedef uint32_t (*KC_FocusCallback)(void *context, const uint8_t *text, size_t text_len);
typedef bool (*KC_ApplyCallback)(void *context, size_t delete_count,
                                 const uint8_t *insert, size_t insert_len, bool undo,
                                 const uint8_t *original, size_t original_len,
                                 const uint8_t *corrected, size_t corrected_len,
                                 const uint8_t *core, size_t core_len);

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
 * this key event, which happens only after a successfully posted undo.
 */
bool kc_engine_handle(KC_Engine *engine, uint32_t kind, int32_t pid, uint64_t monotonic_ms,
                      const uint8_t *text, size_t text_len, bool repeated, void *context,
                      KC_SpellCallback spell, KC_FocusCallback focus, KC_ApplyCallback apply);

#ifdef __cplusplus
}
#endif

#endif
