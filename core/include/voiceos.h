/*
 * VoiceOS core — C interface.
 *
 * Hand-written rather than generated, so the notes explaining the calling
 * convention live next to the declarations the hosts actually read.
 *
 * Strings: every function that returns text writes NUL-terminated UTF-8 into
 * `out` and returns the number of bytes required, terminator included. If that
 * number is larger than `cap`, nothing was written — size a buffer and call
 * again. A negative return means failure; call vo_last_error.
 *
 * Action lists: the session functions write a list of vo_action values into a
 * caller-provided array and return how many there were, with the same
 * too-small-buffer rule. Perform them in the order given.
 *
 * Time: `now` is seconds from any monotonic source the host likes, as long as
 * it is consistent. The core never reads a clock of its own.
 */

#ifndef VOICEOS_H
#define VOICEOS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct VoContext VoContext;

/* Both directories may be NULL, in which case the platform defaults are used:
 * ~/Library/Application Support/VoiceOS on macOS, %APPDATA%\VoiceOS on Windows.
 * Pass them explicitly to keep a development build away from real settings. */
VoContext *vo_init(const char *config_dir, const char *model_dir);
void vo_free(VoContext *ctx);

int vo_last_error(VoContext *ctx, char *out, size_t cap);
int vo_model_dir(VoContext *ctx, char *out, size_t cap);

/* ---- Settings ---------------------------------------------------------- */

/* One JSON object. vo_config_set replaces the whole thing and persists it;
 * partial updates are deliberately not supported. */
int vo_config_get(VoContext *ctx, char *out, size_t cap);
int vo_config_set(VoContext *ctx, const char *json);

/* ---- Text pipeline ------------------------------------------------------ */

/* Flags force a setting on for one call without changing it: used by the
 * dictation modes that co-held modifier keys select. */
#define VO_FORCE_LOWERCASE          (1u << 0)
#define VO_FORCE_REMOVE_PUNCTUATION (1u << 1)

int vo_text_process(VoContext *ctx, const char *raw, uint32_t flags, char *out, size_t cap);
/* Strips whisper's bracketed non-speech annotations. Run on raw model output,
 * before vo_text_process. */
int vo_text_clean(VoContext *ctx, const char *raw, char *out, size_t cap);

/* ---- Spoken commands ---------------------------------------------------- */

typedef enum {
    VO_CMD_NONE    = 0,
    VO_CMD_SEND    = 1,
    VO_CMD_DISCARD = 2,
    VO_CMD_EXIT    = 3,
    VO_CMD_REVIEW  = 4,
    VO_CMD_RESUME  = 5
} vo_command;

/* Matches a rolling transcription window. `reviewing` changes the answer
 * entirely: with the text on screen, only send and resume apply.
 *
 * Writes into *silence_seconds how long the room must have been quiet for the
 * command to count. Zero means act at once. The host owns the microphone, so
 * the host applies that test — see vo_audio_tail_is_silent. */
int vo_command_detect(VoContext *ctx, const char *window, int reviewing,
                      double *silence_seconds);

/* Whisper hears the command phrase too, so take it back off before inserting. */
int vo_command_strip(VoContext *ctx, const char *text, char *out, size_t cap);
/* Removes a word from the END only, so ordinary use of it earlier survives. */
int vo_command_strip_trailing(VoContext *ctx, const char *text, const char *word,
                              char *out, size_t cap);

/* ---- Audio judgements --------------------------------------------------- */

/* Samples are 32-bit float, mono, at whatever rate the host captured. */
#define VO_SILENCE_THRESHOLD 0.006f
#define VO_TAIL_THRESHOLD    0.012f

/* Silence must never reach whisper: fed nothing, it invents a phrase. */
int vo_audio_is_silent(const float *samples, size_t count, float threshold);
/* True when the last `seconds` are quiet — the speaker has stopped. */
int vo_audio_tail_is_silent(const float *samples, size_t count, size_t sample_rate,
                            double seconds, float threshold);
/* True when the transcript is one of the phrases whisper invents from silence. */
int vo_audio_is_phantom(const char *text);

/* ---- Tap counting ------------------------------------------------------- */

typedef enum {
    VO_MODE_NORMAL     = 0,
    VO_MODE_CLEANUP    = 1,  /* force lowercase and strip punctuation */
    VO_MODE_QUICK_NOTE = 2   /* send the result to a note */
} vo_dictation_mode;

typedef enum {
    VO_TAP_NONE       = 0,
    VO_TAP_HOLD_START = 1,
    VO_TAP_HOLD_END   = 2,
    VO_TAP_DOUBLE     = 3,
    VO_TAP_TRIPLE     = 4,
    VO_TAP_CANCEL     = 5
} vo_tap_event;

int vo_tap_down(VoContext *ctx, double now, int mode);
int vo_tap_up(VoContext *ctx, double now);
/* Call from the host's existing timer. This is what lets a third tap claim a
 * sequence that already looked like a double, so it must keep being called. */
int vo_tap_tick(VoContext *ctx, double now);
/* Esc while the key is held. */
int vo_tap_cancel(VoContext *ctx);
int vo_tap_mode(VoContext *ctx);

/* ---- Conversation session ----------------------------------------------- */

typedef enum {
    VO_STATE_OFF       = 0,
    VO_STATE_LISTENING = 1,
    VO_STATE_THINKING  = 2,
    VO_STATE_REVIEW    = 3,
    VO_STATE_WAITING   = 4
} vo_state;

typedef enum {
    VO_SESSION_LATCHED       = 0,
    VO_SESSION_LOOP          = 1,
    VO_SESSION_AUTO_QUESTION = 2
} vo_session_mode_t;

typedef enum {
    VO_ACTION_OPEN_MIC           = 0,
    VO_ACTION_OPEN_MIC_REVIEWING = 1,
    VO_ACTION_CLOSE_MIC          = 2,
    VO_ACTION_TRANSCRIBE_ALL     = 3,
    VO_ACTION_SHOW_INDICATOR     = 4,
    VO_ACTION_HIDE_INDICATOR     = 5,
    VO_ACTION_INSERT_TEXT        = 6,
    VO_ACTION_INSERT_APPENDED    = 7,
    VO_ACTION_PRESS_RETURN       = 8,
    VO_ACTION_HAND_OVER_TURN     = 9,
    VO_ACTION_START_TURN_POLLING = 10,
    VO_ACTION_STOP_TURN_POLLING  = 11,
    VO_ACTION_RECORD_HISTORY     = 12,
    VO_ACTION_FLASH_DONE         = 13,
    VO_ACTION_FLASH_NOTHING_SAID = 14
} vo_action;

int vo_session_state(VoContext *ctx);
int vo_session_mode(VoContext *ctx);
/* The interval the host's watch timer should use right now. */
double vo_session_watch_interval(VoContext *ctx);
/* Seconds to wait for speech before closing again; negative means stay open.
 * Only a microphone that opened by itself closes by itself. */
double vo_session_idle_close_seconds(VoContext *ctx);

int vo_session_start(VoContext *ctx, int mode, int *out, size_t cap);
int vo_session_stop(VoContext *ctx, int *out, size_t cap);
int vo_session_toggle_loop(VoContext *ctx, int *out, size_t cap);
int vo_session_toggle_latched(VoContext *ctx, int *out, size_t cap);
/* A command was heard; the host has already applied the silence it asked for. */
int vo_session_command(VoContext *ctx, int command, int *out, size_t cap);
int vo_session_finish(VoContext *ctx, int send, int review, int *out, size_t cap);
int vo_session_transcript_ready(VoContext *ctx, int review, int *out, size_t cap);
int vo_session_nothing_was_said(VoContext *ctx, int *out, size_t cap);
int vo_session_turn_handed_back(VoContext *ctx, int *out, size_t cap);
int vo_session_idle_timeout(VoContext *ctx, int *out, size_t cap);

#ifdef __cplusplus
}
#endif

#endif /* VOICEOS_H */
