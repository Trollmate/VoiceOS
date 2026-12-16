//! The floating pill.
//!
//! Push-to-talk needs feedback where your eyes already are, not in a window
//! behind whatever you are typing into. So while you hold the key, a small pill
//! sits near the bottom of the screen showing that it is listening and how loud
//! you are, and it disappears the moment it has nothing to say.
//!
//! It is a second window rather than anything drawn over the desktop: it does
//! not take focus, it does not appear in the taskbar, and clicks pass straight
//! through it to whatever is underneath. You cannot interact with it, which is
//! the point — it is a light, not a control.
//!
//! ## Changing how it looks
//!
//! `paint` below is the whole appearance: one rounded rectangle, a dot, a
//! caption and a level bar. It is ordinary immediate-mode drawing, so anything
//! you can compute you can draw. `SIZE` and `BOTTOM_MARGIN` place it.

use crate::dictation::Status;
use eframe::egui;

/// The pill's size in points. Small enough to ignore, large enough to read.
const SIZE: [f32; 2] = [230.0, 54.0];
/// How far above the bottom edge of the screen it floats.
const BOTTOM_MARGIN: f32 = 96.0;

/// Shows or hides the pill, according to what the dictation cycle is doing.
///
/// Called on every frame of the main window. When there is nothing to show it
/// simply does not create the viewport, and the window disappears by itself.
pub fn show(ctx: &egui::Context, status: &Status, level: f32) {
    let Some((caption, colour)) = caption_for(status) else {
        return;
    };

    // Centred horizontally, near the bottom — the same place the macOS version
    // puts it, and out of the way of almost everything.
    let monitor = ctx.input(|i| i.viewport().monitor_size).unwrap_or(egui::vec2(1920.0, 1080.0));
    let position = egui::pos2(
        (monitor.x - SIZE[0]) * 0.5,
        monitor.y - SIZE[1] - BOTTOM_MARGIN,
    );

    let builder = egui::ViewportBuilder::default()
        .with_title("VoiceOS")
        .with_inner_size(SIZE)
        .with_position(position)
        .with_decorations(false)
        .with_resizable(false)
        .with_always_on_top()
        .with_transparent(true)
        // Never takes focus and never appears in the taskbar: it must not
        // interrupt whatever you are typing into.
        .with_taskbar(false)
        .with_active(false)
        // Clicks go through to the window underneath.
        .with_mouse_passthrough(true);

    let caption = caption.to_string();
    ctx.show_viewport_deferred(
        egui::ViewportId::from_hash_of("voiceos-pill"),
        builder,
        move |ctx, _class| {
            egui::CentralPanel::default()
                .frame(egui::Frame::NONE)
                .show(ctx, |ui| paint(ui, &caption, colour, level));
        },
    );
}

/// What the pill says, or nothing at all when it should not be on screen.
fn caption_for(status: &Status) -> Option<(&'static str, egui::Color32)> {
    let green = egui::Color32::from_rgb(120, 200, 140);
    let amber = egui::Color32::from_rgb(210, 190, 120);
    match status {
        Status::Listening => Some(("Listening", green)),
        // Hands free says so, because the difference matters: there is no key
        // held, and it will not stop until you tell it to.
        Status::ListeningHandsFree => Some(("Say \"send\" to finish", green)),
        Status::Reviewing => Some(("Read it, then say \"send\"", amber)),
        Status::Transcribing => Some(("Transcribing", amber)),
        Status::Waiting => Some(("Sent", egui::Color32::from_rgb(150, 150, 155))),
        // Idle and the two finished states say nothing: the words themselves
        // have already appeared where you were typing, which is better feedback
        // than any pill.
        Status::Idle | Status::Inserted(_) | Status::Failed(_) => None,
    }
}

fn paint(ui: &mut egui::Ui, caption: &str, colour: egui::Color32, level: f32) {
    let rect = ui.max_rect();
    let painter = ui.painter();

    // A dark rounded slab. Drawn rather than themed, so it looks the same
    // whatever the user's Windows colours are.
    painter.rect_filled(
        rect,
        egui::CornerRadius::same(14),
        egui::Color32::from_rgba_unmultiplied(18, 18, 20, 235),
    );
    painter.rect_stroke(
        rect,
        egui::CornerRadius::same(14),
        egui::Stroke::new(1.0, egui::Color32::from_rgba_unmultiplied(255, 255, 255, 28)),
        egui::StrokeKind::Inside,
    );

    // The dot breathes with the input level, so it is obvious at a glance
    // whether the microphone is hearing anything at all.
    let breathing = 5.0 + level.clamp(0.0, 1.0) * 4.0;
    painter.circle_filled(
        egui::pos2(rect.left() + 22.0, rect.center().y),
        breathing,
        colour,
    );

    painter.text(
        egui::pos2(rect.left() + 42.0, rect.center().y - 9.0),
        egui::Align2::LEFT_CENTER,
        caption,
        egui::FontId::proportional(13.0),
        egui::Color32::from_rgb(235, 235, 238),
    );

    // A plain level bar under the caption. Not a waveform: at this size the
    // two read the same, and this one cannot stutter.
    let bar = egui::Rect::from_min_size(
        egui::pos2(rect.left() + 42.0, rect.center().y + 6.0),
        egui::vec2(rect.width() - 64.0, 4.0),
    );
    painter.rect_filled(
        bar,
        egui::CornerRadius::same(2),
        egui::Color32::from_rgba_unmultiplied(255, 255, 255, 30),
    );
    let filled = egui::Rect::from_min_size(
        bar.min,
        egui::vec2(bar.width() * level.clamp(0.0, 1.0), bar.height()),
    );
    painter.rect_filled(filled, egui::CornerRadius::same(2), colour);
}
