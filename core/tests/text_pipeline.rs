//! The behaviour contract for the text pipeline.
//!
//! Every case here was derived from the Swift implementation this crate
//! replaces. They exist because the pipeline's output is a string: a regression
//! changes one character and is invisible in normal use until it has been
//! quietly corrupting dictation for a week.

use voiceos_core::commands::{self, Command};
use voiceos_core::session::{Action, Mode, Session, State};
use voiceos_core::tap::{DictationMode, TapEvent, TapMachine, TAP_WINDOW};
use voiceos_core::audio;
use voiceos_core::config::{Config, Replacement};
use voiceos_core::text::{self, FORCE_LOWERCASE, FORCE_REMOVE_PUNCTUATION};

fn english() -> Config {
    Config { language: "en".to_string(), ..Config::default() }
}

fn german() -> Config {
    Config { language: "de".to_string(), ..Config::default() }
}

fn rule(from: &str, to: &str) -> Replacement {
    Replacement { id: String::new(), from: from.to_string(), to: to.to_string() }
}

fn run(raw: &str, config: &Config) -> String {
    text::process(raw, config, 0)
}

// ---------------------------------------------------------------------------
// Filler removal
// ---------------------------------------------------------------------------

#[test]
fn neutral_fillers_go_in_any_language() {
    assert_eq!(run("Well uh we should go there.", &german()), "Well we should go there.");
    assert_eq!(run("Also ähm wir gehen.", &german()), "Also wir gehen.");
    assert_eq!(run("Ja hm das stimmt.", &german()), "Ja das stimmt.");
}

#[test]
fn english_only_fillers_are_left_alone_in_german() {
    // "um", "er" and "ah" are ordinary German words. Stripping them from German
    // dictation silently eats meaning, which is the whole reason for the split.
    assert_eq!(run("Wir treffen uns um acht.", &german()), "Wir treffen uns um acht.");
    assert_eq!(run("Er kommt später.", &german()), "Er kommt später.");
}

#[test]
fn english_only_fillers_go_when_the_language_is_english() {
    assert_eq!(run("Well um we should go.", &english()), "Well we should go.");
}

#[test]
fn a_leading_filler_hands_its_capital_to_the_next_word() {
    assert_eq!(run("Uh, we should go.", &english()), "We should go.");
}

#[test]
fn a_trailing_filler_keeps_the_sentence_stop() {
    // Only the comma is swallowed with the filler; taking the full stop here is
    // the bug this rule exists to prevent.
    assert_eq!(run("I think so, um.", &english()), "I think so.");
}

#[test]
fn fillers_can_be_switched_off() {
    let config = Config { remove_fillers: false, ..english() };
    assert_eq!(run("Well uh we should go.", &config), "Well uh we should go.");
}

// ---------------------------------------------------------------------------
// Dictionary and snippets
// ---------------------------------------------------------------------------

#[test]
fn dictionary_replaces_whole_words_only() {
    let config = Config { dictionary: vec![rule("claude", "Claude")], ..english() };
    assert_eq!(run("ask claude about it.", &config), "ask Claude about it.");
    // Not a whole word, so the rule does not fire. Two words means the
    // short-fragment rule does though, which is why the stop becomes a space.
    assert_eq!(run("claudette waited.", &config), "claudette waited ");
}

#[test]
fn dictionary_matching_ignores_case() {
    let config = Config { dictionary: vec![rule("iphone", "iPhone")], ..english() };
    assert_eq!(run("My IPHONE broke.", &config), "My iPhone broke.");
}

#[test]
fn a_dictionary_replacement_is_inserted_literally() {
    // A rule whose replacement contains regex syntax must insert those
    // characters, not be interpreted.
    let config = Config { dictionary: vec![rule("price", "$100")], ..english() };
    assert_eq!(run("the price is fixed.", &config), "the $100 is fixed.");
}

#[test]
fn snippets_expand_without_word_boundaries() {
    let config = Config { snippets: vec![rule("my address", "12 Example Street")], ..english() };
    assert_eq!(run("Send it to my address.", &config), "Send it to 12 Example Street.");
}

#[test]
fn empty_rules_are_skipped() {
    let config = Config { dictionary: vec![rule("", "x")], ..english() };
    assert_eq!(run("nothing changes here.", &config), "nothing changes here.");
}

// ---------------------------------------------------------------------------
// Smart formatting
// ---------------------------------------------------------------------------

#[test]
fn enter_becomes_a_paragraph_break() {
    assert_eq!(run("first thought enter second thought", &english()), "first thought\n\nsecond thought");
}

#[test]
fn enter_is_unconditional_and_that_is_deliberate() {
    // The documented cost of making "enter" always a command: this sentence
    // splits. Smart formatting is the switch that turns it off.
    assert_eq!(run("I will enter the building", &english()), "I will\n\nthe building");
}

#[test]
fn new_paragraph_and_new_line_differ() {
    assert_eq!(run("one new paragraph two", &english()), "one\n\ntwo");
    assert_eq!(run("line one new line line two", &english()), "line one\nline two");
}

#[test]
fn a_numbered_list_needs_at_least_two_cues() {
    assert_eq!(
        run("number one buy milk number two walk the dog", &english()),
        "\n1. buy milk\n2. walk the dog"
    );
    // A single cue is ordinary speech, not a list.
    assert_eq!(run("number one is fine", &english()), "number one is fine");
}

#[test]
fn a_numbered_list_works_mid_sentence() {
    // Position and ordering gates were tried and removed: they broke lists
    // dictated in the middle of a sentence, which is how they are actually said.
    assert_eq!(
        run("so number one milk number two eggs", &english()),
        "so\n1. milk\n2. eggs"
    );
}

#[test]
fn numbered_lists_accept_digits_and_words() {
    assert_eq!(run("number 1 milk number 2 eggs", &english()), "\n1. milk\n2. eggs");
}

#[test]
fn bullets_become_dashes() {
    assert_eq!(run("bullet point milk bullet point eggs", &english()), "\n- milk\n- eggs");
}

#[test]
fn a_disabled_command_is_left_as_words() {
    let config = Config { disabled_commands: vec!["enter".to_string()], ..english() };
    assert_eq!(run("I will enter the building", &config), "I will enter the building");
}

#[test]
fn smart_formatting_off_disables_all_of_them() {
    let config = Config { smart_formatting: false, ..english() };
    assert_eq!(run("one new line two", &config), "one new line two");
}

// ---------------------------------------------------------------------------
// Short fragments
// ---------------------------------------------------------------------------

#[test]
fn a_short_fragment_loses_its_capital_and_stop_and_gains_a_space() {
    // Whisper returns a dropped-in word as a sentence. It is being typed into
    // the middle of existing text, so it must not look like one.
    assert_eq!(run("Test.", &english()), "test ");
    assert_eq!(run("Quite good.", &english()), "quite good ");
}

#[test]
fn a_fragment_keeps_a_question_or_exclamation() {
    // Whisper writes "?" and "!" only when it heard the intonation, so those
    // mark a complete utterance and are left alone.
    assert_eq!(run("Really?", &english()), "Really?");
    assert_eq!(run("Stop!", &english()), "Stop!");
}

#[test]
fn an_acronym_or_mixed_case_name_keeps_its_capitals() {
    assert_eq!(run("NASA.", &english()), "NASA ");
    assert_eq!(run("iPhone.", &english()), "iPhone ");
}

#[test]
fn three_words_is_not_a_fragment() {
    assert_eq!(run("That works well.", &english()), "That works well.");
}

#[test]
fn fragment_length_is_judged_on_what_was_said() {
    // "That works, uh." survives filler removal as two words, but three were
    // spoken, so it stays a sentence and keeps its full stop.
    assert_eq!(run("That works, uh.", &english()), "That works.");
}

#[test]
fn fragment_handling_can_be_switched_off() {
    let config = Config { plain_short_fragments: false, ..english() };
    assert_eq!(run("Test.", &config), "Test.");
}

// ---------------------------------------------------------------------------
// Tidy
// ---------------------------------------------------------------------------

#[test]
fn runs_of_spaces_collapse() {
    assert_eq!(run("too    many spaces here.", &english()), "too many spaces here.");
}

#[test]
fn spaces_around_a_newline_are_trimmed() {
    assert_eq!(run("one new line   two", &english()), "one\ntwo");
}

#[test]
fn a_leading_newline_survives_trimming() {
    // A spoken "new line" at the very start must still insert a break, so the
    // trim deliberately takes spaces and tabs only.
    assert_eq!(run("new line after this", &english()), "\nafter this");
}

#[test]
fn space_before_punctuation_is_removed() {
    assert_eq!(run("hello , world .", &english()), "hello, world.");
}

// ---------------------------------------------------------------------------
// Forced modes
// ---------------------------------------------------------------------------

#[test]
fn forcing_lowercase_and_stripping_punctuation() {
    let config = english();
    assert_eq!(
        text::process("Hello, World. This Is Fine.", &config, FORCE_LOWERCASE),
        "hello, world. this is fine."
    );
    assert_eq!(
        text::process("Hello, World. This Is Fine.", &config, FORCE_REMOVE_PUNCTUATION),
        "Hello World This Is Fine"
    );
}

#[test]
fn the_settings_do_the_same_as_the_flags() {
    let config = Config { lowercase_output: true, remove_punctuation: true, ..english() };
    // Two words, so this is a fragment as well: no stop, trailing space.
    assert_eq!(run("Hello, World.", &config), "hello world ");
}

// ---------------------------------------------------------------------------
// Whisper output cleaning
// ---------------------------------------------------------------------------

#[test]
fn bracketed_annotations_are_stripped() {
    assert_eq!(text::clean_transcript("[BLANK_AUDIO]"), "");
    assert_eq!(text::clean_transcript("Hello (wind blowing) there"), "Hello there");
    assert_eq!(text::clean_transcript("  spaced   out  \n\n  and more  "), "spaced out\nand more");
}

// ---------------------------------------------------------------------------
// Spoken commands
// ---------------------------------------------------------------------------

fn detect(window: &str) -> Command {
    commands::detect(window, false).command
}

fn detect_reviewing(window: &str) -> Command {
    commands::detect(window, true).command
}

#[test]
fn send_phrases_match_anywhere_and_act_at_once() {
    let found = commands::detect("that is all stop dictation", false);
    assert_eq!(found.command, Command::Send);
    assert_eq!(found.silence_seconds, 0.0);
    assert_eq!(detect("end dictation please"), Command::Send);
    assert_eq!(detect("dictation end"), Command::Send);
}

#[test]
fn bare_send_counts_only_as_the_last_word_and_waits_for_silence() {
    let found = commands::detect("here is the text send", false);
    assert_eq!(found.command, Command::Send);
    // Without the silence rule, "send me the file" would submit on the word.
    assert!(found.silence_seconds > 0.0);
    assert_eq!(detect("send it"), Command::Send);
    assert_eq!(detect("send that"), Command::Send);
}

#[test]
fn a_sentence_merely_mentioning_send_does_not_submit() {
    // The case most likely to misbehave, and the reason for the trailing rule.
    assert_eq!(detect("send me the file tomorrow"), Command::None);
}

#[test]
fn leaving_conversation_mode_beats_ending_a_dictation() {
    assert_eq!(detect("stop conversation"), Command::Exit);
    assert_eq!(detect("end conversation now"), Command::Exit);
    // Even while reviewing, leaving the mode still wins.
    assert_eq!(detect_reviewing("stop conversation"), Command::Exit);
}

#[test]
fn discard_phrases_match_anywhere() {
    assert_eq!(detect("no scratch that"), Command::Discard);
    assert_eq!(detect("forget that please"), Command::Discard);
    assert_eq!(detect("cancel dictation"), Command::Discard);
}

#[test]
fn a_bare_trailing_stop_asks_for_a_review_after_a_longer_silence() {
    let found = commands::detect("this is the text stop", false);
    assert_eq!(found.command, Command::Review);
    assert_eq!(found.silence_seconds, commands::STOP_SILENCE_SECONDS);
    // Not the last word, so it is just a word.
    assert_eq!(detect("stop by the shop later"), Command::None);
}

#[test]
fn reviewing_hears_only_send_and_resume() {
    assert_eq!(detect_reviewing("continue"), Command::Resume);
    assert_eq!(detect_reviewing("keep going"), Command::Resume);
    assert_eq!(detect_reviewing("send"), Command::Send);
    // Discarding is not offered once the words are on screen.
    assert_eq!(detect_reviewing("scratch that"), Command::None);
}

#[test]
fn reviewing_acts_without_waiting_for_silence() {
    // The text is already visible, so acting immediately is safe.
    assert_eq!(commands::detect("send", true).silence_seconds, 0.0);
}

#[test]
fn punctuation_and_case_do_not_affect_matching() {
    // Whisper punctuates the rolling window inconsistently, so matching sees
    // letters only.
    assert_eq!(detect("Stop dictation."), Command::Send);
    assert_eq!(detect("SCRATCH THAT!"), Command::Discard);
    assert_eq!(detect("Send it."), Command::Send);
}

#[test]
fn an_empty_window_means_nothing() {
    assert_eq!(detect(""), Command::None);
    assert_eq!(detect("   "), Command::None);
    assert_eq!(detect("123 456"), Command::None);
}

#[test]
fn command_phrases_come_back_off_the_text() {
    assert_eq!(commands::strip_command_phrases("here is the text send"), "here is the text");
    assert_eq!(commands::strip_command_phrases("that is all stop dictation"), "that is all");
    assert_eq!(commands::strip_command_phrases("no scratch that"), "no");
}

#[test]
fn a_trailing_word_is_stripped_only_when_it_is_its_own_word() {
    assert_eq!(commands::strip_trailing_word("this is the text stop", "stop"), "this is the text");
    // "nonstop" ends in the word but is not the word.
    assert_eq!(commands::strip_trailing_word("we talked nonstop", "stop"), "we talked nonstop");
    // Not at the end, so it survives.
    assert_eq!(commands::strip_trailing_word("stop by later", "stop"), "stop by later");
}

// ---------------------------------------------------------------------------
// Whisper's inventions
// ---------------------------------------------------------------------------

#[test]
fn silence_is_recognised_before_it_reaches_whisper() {
    let quiet = vec![0.0001f32; 16000];
    assert!(audio::is_silent(&quiet, audio::SILENCE_THRESHOLD));
    let loud = vec![0.5f32; 16000];
    assert!(!audio::is_silent(&loud, audio::SILENCE_THRESHOLD));
    assert!(audio::is_silent(&[], audio::SILENCE_THRESHOLD));
}

#[test]
fn phantom_phrases_are_caught() {
    // What whisper reaches for when there is nothing to transcribe.
    assert!(audio::is_phantom("Thank you."));
    assert!(audio::is_phantom("  Thanks for watching! "));
    assert!(audio::is_phantom(""));

    // Bracketed annotations are now caught directly. The Swift original trimmed
    // the brackets off before testing for one, so this branch could never fire.
    assert!(audio::is_phantom("[BLANK_AUDIO]"));
    assert!(audio::is_phantom("(silence)"));
    assert!(audio::is_phantom("[Music]"));
    // The same text also arrives empty when cleaned first, which is still caught.
    assert_eq!(text::clean_transcript("[BLANK_AUDIO]"), "");
    assert!(audio::is_phantom(&text::clean_transcript("[BLANK_AUDIO]")));
    // The same words inside a real sentence must survive.
    assert!(!audio::is_phantom("thank you for the file"));
}

#[test]
fn a_tail_is_not_judged_silent_until_there_is_enough_of_it() {
    // An only-just-opened microphone must never read as silent.
    let barely = vec![0.0f32; 100];
    assert!(!audio::tail_is_silent(&barely, 16000, 0.9, audio::TAIL_THRESHOLD));
    let quiet = vec![0.0f32; 16000];
    assert!(audio::tail_is_silent(&quiet, 16000, 0.9, audio::TAIL_THRESHOLD));
}

// ---------------------------------------------------------------------------
// Tap counting
// ---------------------------------------------------------------------------

#[test]
fn a_hold_is_an_ordinary_dictation() {
    let mut tap = TapMachine::new();
    assert_eq!(tap.key_down(0.0, DictationMode::Normal), TapEvent::HoldStart);
    // Held well past the tap window, so it is a hold and not a tap.
    assert_eq!(tap.key_up(1.5), TapEvent::HoldEnd);
    assert_eq!(tap.tick(2.0), TapEvent::None);
}

#[test]
fn two_quick_taps_commit_as_a_double_after_the_window() {
    let mut tap = TapMachine::new();
    assert_eq!(tap.key_down(0.0, DictationMode::Normal), TapEvent::HoldStart);
    assert_eq!(tap.key_up(0.05), TapEvent::HoldEnd);
    // The second press cancels the dictation the first tap started.
    assert_eq!(tap.key_down(0.15, DictationMode::Normal), TapEvent::Cancel);
    // The release after a multi-tap is suppressed, so nothing stray is typed.
    assert_eq!(tap.key_up(0.20), TapEvent::None);
    // Nothing commits until the window has passed.
    assert_eq!(tap.tick(0.30), TapEvent::None);
    assert_eq!(tap.tick(0.20 + TAP_WINDOW), TapEvent::DoubleTap);
}

#[test]
fn a_third_tap_claims_a_sequence_that_looked_like_a_double() {
    let mut tap = TapMachine::new();
    tap.key_down(0.0, DictationMode::Normal);
    tap.key_up(0.05);
    tap.key_down(0.15, DictationMode::Normal);
    tap.key_up(0.20);
    // Arrives inside the window, so the pending double is cancelled.
    assert_eq!(tap.key_down(0.30, DictationMode::Normal), TapEvent::None);
    assert_eq!(tap.key_up(0.35), TapEvent::None);
    assert_eq!(tap.tick(0.40), TapEvent::None);
    assert_eq!(tap.tick(0.35 + TAP_WINDOW), TapEvent::TripleTap);
}

#[test]
fn the_window_is_measured_from_the_release() {
    // Measuring from the press left almost no time to lift the key and press
    // it again, which is why a triple tap used to be unreachable.
    let mut tap = TapMachine::new();
    tap.key_down(0.0, DictationMode::Normal);
    tap.key_up(0.30);
    // 0.35 is more than TAP_WINDOW after the PRESS, but well inside it after
    // the release, so this still continues the sequence.
    assert_eq!(tap.key_down(0.35, DictationMode::Normal), TapEvent::Cancel);
}

#[test]
fn a_slow_second_press_starts_a_fresh_dictation() {
    let mut tap = TapMachine::new();
    tap.key_down(0.0, DictationMode::Normal);
    tap.key_up(0.05);
    // Well outside the window, so this is a new hold, not a second tap.
    assert_eq!(tap.key_down(1.0, DictationMode::Normal), TapEvent::HoldStart);
}

#[test]
fn escape_abandons_a_held_dictation() {
    let mut tap = TapMachine::new();
    tap.key_down(0.0, DictationMode::Normal);
    assert_eq!(tap.cancel(), TapEvent::Cancel);
    // Nothing left to cancel.
    assert_eq!(tap.cancel(), TapEvent::None);
}

#[test]
fn the_mode_of_the_hold_is_remembered() {
    let mut tap = TapMachine::new();
    tap.key_down(0.0, DictationMode::Cleanup);
    assert_eq!(tap.mode, DictationMode::Cleanup);
}

// ---------------------------------------------------------------------------
// Conversation session
// ---------------------------------------------------------------------------

#[test]
fn starting_the_loop_opens_the_mic_and_polls_for_the_turn() {
    let mut session = Session::new();
    let actions = session.start(Mode::Loop);
    assert_eq!(session.state(), State::Listening);
    assert!(actions.contains(&Action::OpenMic));
    assert!(actions.contains(&Action::ShowIndicator));
    assert!(actions.contains(&Action::StartTurnPolling));
}

#[test]
fn latched_mode_does_not_poll_for_the_turn() {
    let mut session = Session::new();
    let actions = session.start(Mode::Latched);
    assert!(!actions.contains(&Action::StartTurnPolling));
}

#[test]
fn starting_twice_does_nothing() {
    let mut session = Session::new();
    session.start(Mode::Loop);
    assert!(session.start(Mode::Loop).is_empty());
}

#[test]
fn leaving_the_mode_closes_everything() {
    let mut session = Session::new();
    session.start(Mode::Loop);
    let actions = session.command_heard(Command::Exit);
    assert_eq!(session.state(), State::Off);
    assert!(actions.contains(&Action::CloseMic));
    assert!(actions.contains(&Action::HideIndicator));
}

#[test]
fn discarding_reopens_the_mic_without_transcribing() {
    let mut session = Session::new();
    session.start(Mode::Loop);
    let actions = session.command_heard(Command::Discard);
    assert_eq!(session.state(), State::Listening);
    assert!(actions.contains(&Action::OpenMic));
    assert!(!actions.contains(&Action::TranscribeAll));
}

#[test]
fn sending_transcribes_the_whole_recording() {
    let mut session = Session::new();
    session.start(Mode::Loop);
    let actions = session.command_heard(Command::Send);
    assert_eq!(session.state(), State::Thinking);
    assert!(actions.contains(&Action::CloseMic));
    assert!(actions.contains(&Action::TranscribeAll));
}

#[test]
fn the_loop_presses_return_but_latched_mode_does_not() {
    let mut loop_session = Session::new();
    loop_session.start(Mode::Loop);
    loop_session.command_heard(Command::Send);
    let actions = loop_session.transcript_ready(false);
    assert!(actions.contains(&Action::InsertText));
    assert!(actions.contains(&Action::PressReturn));
    assert_eq!(loop_session.state(), State::Waiting);

    let mut latched = Session::new();
    latched.start(Mode::Latched);
    latched.command_heard(Command::Send);
    let actions = latched.transcript_ready(false);
    assert!(actions.contains(&Action::InsertText));
    // Latched hands the text over to be read and sent by hand.
    assert!(!actions.contains(&Action::PressReturn));
    assert_eq!(latched.state(), State::Off);
}

#[test]
fn a_review_puts_the_words_on_screen_and_keeps_listening() {
    let mut session = Session::new();
    session.start(Mode::Loop);
    session.command_heard(Command::Review);
    let actions = session.transcript_ready(true);
    assert_eq!(session.state(), State::Review);
    assert!(actions.contains(&Action::InsertText));
    assert!(actions.contains(&Action::OpenMicReviewing));
    // Nothing is submitted yet.
    assert!(!actions.contains(&Action::PressReturn));
}

#[test]
fn resuming_a_review_appends_rather_than_replacing() {
    let mut session = Session::new();
    session.start(Mode::Loop);
    session.command_heard(Command::Review);
    session.transcript_ready(true);

    session.command_heard(Command::Resume);
    assert_eq!(session.state(), State::Listening);

    session.command_heard(Command::Send);
    let actions = session.transcript_ready(true);
    // The cursor sits at the end of the words already there, so the addition
    // needs the space between them.
    assert!(actions.contains(&Action::InsertAppended));
}

#[test]
fn sending_from_a_review_is_only_the_return() {
    let mut session = Session::new();
    session.start(Mode::Loop);
    session.command_heard(Command::Review);
    session.transcript_ready(true);

    let actions = session.command_heard(Command::Send);
    // The words were inserted when the review started.
    assert!(!actions.contains(&Action::InsertText));
    assert!(actions.contains(&Action::PressReturn));
    assert_eq!(session.state(), State::Waiting);
}

#[test]
fn an_empty_recording_stops_latched_mode_but_not_the_loop() {
    let mut latched = Session::new();
    latched.start(Mode::Latched);
    latched.command_heard(Command::Send);
    let actions = latched.nothing_was_said();
    // Reopening on an empty result would leave the mic open with nothing to
    // end it.
    assert_eq!(latched.state(), State::Off);
    assert!(actions.contains(&Action::FlashNothingSaid));

    let mut looping = Session::new();
    looping.start(Mode::Loop);
    looping.command_heard(Command::Send);
    looping.nothing_was_said();
    assert_eq!(looping.state(), State::Listening);
}

#[test]
fn the_turn_only_comes_back_while_waiting() {
    let mut session = Session::new();
    session.start(Mode::Loop);
    // Still listening, so a handover is stale and must not reopen anything.
    assert!(session.turn_handed_back().is_empty());

    session.command_heard(Command::Send);
    session.transcript_ready(false);
    assert_eq!(session.state(), State::Waiting);
    let actions = session.turn_handed_back();
    assert!(actions.contains(&Action::OpenMic));
    assert_eq!(session.state(), State::Listening);
}

#[test]
fn only_a_self_opened_mic_closes_itself() {
    let mut auto = Session::new();
    auto.start(Mode::AutoQuestion);
    assert_eq!(auto.idle_close_seconds(), Some(voiceos_core::session::AUTO_CLOSE_SECONDS));

    let mut looping = Session::new();
    looping.start(Mode::Loop);
    assert_eq!(looping.idle_close_seconds(), None);
}

#[test]
fn reviewing_gets_a_longer_idle_timeout_and_a_faster_watch() {
    let mut session = Session::new();
    session.start(Mode::AutoQuestion);
    session.command_heard(Command::Review);
    session.transcript_ready(true);
    assert_eq!(session.idle_close_seconds(), Some(voiceos_core::session::REVIEW_CLOSE_SECONDS));
    assert_eq!(session.watch_interval(), voiceos_core::session::WATCH_INTERVAL_REVIEWING);
}

#[test]
fn a_double_tap_while_listening_sends() {
    let mut session = Session::new();
    session.start(Mode::Latched);
    let actions = session.toggle_latched();
    assert!(actions.contains(&Action::TranscribeAll));
    assert_eq!(session.state(), State::Thinking);
}

// ---------------------------------------------------------------------------
// Snippets spoken on their own
// ---------------------------------------------------------------------------

#[test]
fn a_snippet_spoken_alone_loses_whispers_full_stop() {
    // Whisper ends every utterance with a stop. On a cue spoken by itself that
    // stop is whisper's, not the user's, and it must not land on an address.
    let config = Config {
        snippets: vec![rule("AI email", "ai.blocksberg@gmail.com")],
        ..english()
    };
    assert_eq!(run("AI email.", &config), "ai.blocksberg@gmail.com");
}

#[test]
fn a_snippet_inside_a_sentence_keeps_the_sentences_stop() {
    let config = Config {
        snippets: vec![rule("AI email", "ai.blocksberg@gmail.com")],
        ..english()
    };
    assert_eq!(
        run("Write to my AI email.", &config),
        "Write to my ai.blocksberg@gmail.com."
    );
}

#[test]
fn a_fired_snippet_is_not_treated_as_a_short_fragment() {
    // Two spoken words would normally be lowercased and have their stop
    // stripped. An expanded snippet is literal text and must survive intact.
    let config = Config {
        snippets: vec![rule("Business email", "Businessblocksberg@gmail.com")],
        plain_short_fragments: true,
        ..english()
    };
    assert_eq!(run("Business email.", &config), "Businessblocksberg@gmail.com");
}

#[test]
fn snippet_matching_ignores_case() {
    let config = Config {
        snippets: vec![rule("VFX email", "vfxjohannes.business@gmail.com")],
        ..english()
    };
    assert_eq!(run("vfx EMAIL.", &config), "vfxjohannes.business@gmail.com");
}

// ---------------------------------------------------------------------------
// Language clamp
// ---------------------------------------------------------------------------

use voiceos_core::lang;

#[test]
fn only_english_and_german_are_dictation_languages() {
    assert!(lang::is_dictation_language("en"));
    assert!(lang::is_dictation_language("de"));
    assert!(!lang::is_dictation_language("nl"));
    assert!(!lang::is_dictation_language("fr"));
}

#[test]
fn a_language_no_longer_offered_reads_back_as_auto() {
    assert_eq!(lang::normalize("fr"), "auto");
    assert_eq!(lang::normalize("pt"), "auto");
    assert_eq!(lang::normalize("de"), "de");
    assert_eq!(lang::normalize("auto"), "auto");
}

#[test]
fn germanic_misdetections_fall_back_to_german() {
    for code in ["nl", "da", "sv", "no", "is", "af", "lb", "fy", "yi"] {
        assert_eq!(lang::fallback_language(code), "de", "{code} should fall back to German");
    }
}

#[test]
fn every_other_misdetection_falls_back_to_english() {
    for code in ["fr", "es", "it", "pt", "cy", "pl", "ru"] {
        assert_eq!(lang::fallback_language(code), "en", "{code} should fall back to English");
    }
}

#[test]
fn whispers_detection_line_is_read_back() {
    let log = "whisper_init: loading\nwhisper_full_with_state: auto-detected language: de (p = 0.901515)\n";
    assert_eq!(lang::detected_language(log).as_deref(), Some("de"));
}

#[test]
fn a_log_without_a_detection_line_reports_nothing() {
    assert_eq!(lang::detected_language("whisper_init: loading model"), None);
}

// ---------------------------------------------------------------------------
// Snippet seeding
// ---------------------------------------------------------------------------

#[test]
#[cfg(feature = "personal-snippets")]
fn built_in_snippets_are_seeded_once() {
    let mut config = Config::default();
    assert!(config.seed_default_snippets());
    let seeded = config.snippets.len();
    assert!(seeded > 0);

    // A second pass adds nothing, so launching twice does not duplicate rules.
    assert!(!config.seed_default_snippets());
    assert_eq!(config.snippets.len(), seeded);
}

#[test]
#[cfg(feature = "personal-snippets")]
fn a_deleted_built_in_snippet_stays_deleted() {
    let mut config = Config::default();
    config.seed_default_snippets();
    config.snippets.retain(|rule| rule.from != "AI email");

    assert!(!config.seed_default_snippets());
    assert!(!config.snippets.iter().any(|rule| rule.from == "AI email"));
}

#[test]
#[cfg(feature = "personal-snippets")]
fn a_snippet_added_in_a_later_version_still_arrives() {
    // An installation that was seeded before a cue existed must still receive
    // it, which is what remembering cues by name rather than by a flag buys.
    let mut config = Config::default();
    config.seeded_snippet_cues = vec!["ai email".to_string()];
    assert!(config.seed_default_snippets());
    assert!(!config.snippets.iter().any(|rule| rule.from == "AI email"));
    assert!(config.snippets.iter().any(|rule| rule.from == "VFX email"));
}

#[test]
#[cfg(not(feature = "personal-snippets"))]
fn a_published_build_carries_no_personal_addresses() {
    // The guard that keeps real email addresses out of a binary other people
    // download. If this ever fails, the published build is leaking them.
    let mut config = Config::default();
    assert!(voiceos_core::config::default_snippets().is_empty());
    assert!(!config.seed_default_snippets());
    assert!(config.snippets.is_empty());
}

// ---------------------------------------------------------------------------
// Ending a hands-free dictation by key
// ---------------------------------------------------------------------------

fn tone(seconds: f64, amplitude: f32) -> Vec<f32> {
    let n = (16_000.0 * seconds) as usize;
    (0..n).map(|i| amplitude * ((i as f32) * 0.05).sin()).collect()
}

#[test]
fn silence_is_not_speech() {
    assert!(!audio::has_speech(&vec![0.0; 32_000], 16_000));
}

#[test]
fn a_single_click_is_not_speech() {
    // One loud frame in two seconds of quiet: a key struck, not a sentence.
    let mut samples = vec![0.0; 32_000];
    samples.splice(0..1_360, tone(0.085, 0.5));
    assert!(!audio::has_speech(&samples, 16_000));
}

#[test]
fn half_a_second_of_talking_is_speech() {
    assert!(audio::has_speech(&tone(0.5, 0.2), 16_000));
}

#[test]
fn a_hands_free_dictation_can_be_ended_by_key() {
    let mut session = Session::new();
    session.start(Mode::Latched);
    assert!(session.can_finish_by_key());
}

#[test]
fn the_loop_is_never_ended_by_key() {
    // The loop sends by itself; taking Return away from it would break the
    // one mode that is meant to need no keyboard.
    let mut session = Session::new();
    session.start(Mode::Loop);
    assert!(!session.can_finish_by_key());
    assert!(!session.is_reviewing());
}

#[test]
fn nothing_is_ended_by_key_while_idle() {
    let session = Session::new();
    assert!(!session.can_finish_by_key());
    assert!(!session.is_reviewing());
}

#[test]
fn review_is_recognised_for_a_manual_send() {
    let mut session = Session::new();
    session.start(Mode::Latched);
    session.finish(true, true);
    session.transcript_ready(true);
    assert!(session.is_reviewing());
    assert!(!session.can_finish_by_key());
}
