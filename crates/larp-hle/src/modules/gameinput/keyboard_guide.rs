//! F1 in Samogon. Read the mapping the keyboard actually drives, including
//! rebinds and secondary keys. Never look up the vehicle a second time.
use super::{Bindings, KeyState, load_config, vk_name};
use larp_core::i18n;
use larp_gpu::overlay::{self, Band, Panel, Row, Span, Tone};
use std::sync::atomic::{AtomicBool, AtomicU8, AtomicU64, Ordering};
use std::sync::{LazyLock, Mutex};

const F1: u8 = 0x70;
const AUTO_US: u64 = 20_000_000;
const UPDATE_US: u64 = 80_000;
const WELCOME_US: u64 = 15_000_000;
const SETTLE_US: u64 = 2_000_000;
const NO_RENDER_TIMEOUT_US: u64 = 120_000_000;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Mode {
    Disabled,
    Manual,
    Pilot,
}

fn select(launcher: bool, value: Option<&str>) -> Mode {
    match (launcher, value) {
        (false, _) | (_, Some("off")) => Mode::Disabled,
        (_, Some("manual")) => Mode::Manual,
        _ => Mode::Pilot,
    }
}

static MODE: LazyLock<Mode> = LazyLock::new(|| {
    select(
        std::env::var_os("SAMOGON_MENU").is_some(),
        std::env::var("SAMOGON_HINTS").ok().as_deref(),
    )
});

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
enum Context {
    #[default]
    Foot,
    Wheel,
    Pilot,
}

static CONTEXT: AtomicU8 = AtomicU8::new(Context::Foot as u8);

pub(super) fn note(driving: bool, flying: bool) {
    if *MODE != Mode::Disabled {
        let c = if flying {
            Context::Pilot
        } else if driving {
            Context::Wheel
        } else {
            Context::Foot
        };
        CONTEXT.store(c as u8, Ordering::Relaxed);
    }
}

fn context() -> Context {
    match CONTEXT.load(Ordering::Relaxed) {
        n if n == Context::Pilot as u8 => Context::Pilot,
        n if n == Context::Wheel as u8 => Context::Wheel,
        _ => Context::Foot,
    }
}

fn assigned(b: &Bindings) -> bool {
    b.buttons.iter().any(|&(vk, _)| vk == F1)
        || [
            b.left_trigger_vk,
            b.right_trigger_vk,
            b.handbrake_vk,
            b.right_stick_mouse_vk,
        ]
        .contains(&F1)
        || b.flight.claims(F1)
        || [
            &b.move_up,
            &b.move_down,
            &b.move_left,
            &b.move_right,
            &b.walk_vks,
            &b.focus_vks,
            &b.horn_vks,
            &b.radio_vks,
            &b.headlights_vks,
            &b.left_drag_vks,
            &b.right_drag_vks,
        ]
        .iter()
        .any(|v| v.contains(&F1))
}

/// Let a custom F1 bind, the controls editor, and the settings menu take
/// precedence. Holding F1 through a menu transition cannot toggle twice.
pub(in crate::modules::gameinput) fn key(keys: &mut Vec<KeyState>, blocked: bool) -> bool {
    static HELD: AtomicBool = AtomicBool::new(false);
    if *MODE == Mode::Disabled {
        return false;
    }
    let down = keys.iter().any(|k| k.virtual_key == F1);
    let was = HELD.swap(down, Ordering::Relaxed);
    if !down || blocked || !super::mnk_enabled() || assigned(&load_config()) {
        return false;
    }
    keys.retain(|k| k.virtual_key != F1);
    !was
}

#[derive(Default)]
struct State {
    pinned: bool,
    until: u64,
    previous: Context,
    shown: Option<(Context, u64, &'static str)>,
    unblocked_at: Option<u64>,
    welcome: Option<u64>,
    greeting: bool,
}

impl State {
    /// Input can resume long before the world appears. On the desktop
    /// upscaler path, wait for the first 3D dispatch and let the scene
    /// settle before spending any of the reminder's visible time. A title
    /// that never dispatches an upscaler still gets one fallback reminder.
    fn welcome(&mut self, now: u64, interrupt: bool, expect_render: bool, rendered: bool) -> bool {
        if interrupt {
            self.welcome = Some(0);
        }
        if let Some(end) = self.welcome {
            return now >= end.saturating_sub(WELCOME_US) && now < end;
        }
        if now < 10_000_000 {
            return false;
        }
        let since = *self.unblocked_at.get_or_insert(now);
        if expect_render && !rendered && now.saturating_sub(since) < NO_RENDER_TIMEOUT_US {
            return false;
        }
        let delay = if expect_render && rendered { SETTLE_US } else { 0 };
        self.welcome = Some(now.saturating_add(delay).saturating_add(WELCOME_US));
        delay == 0
    }

    fn visible(&mut self, now: u64, seat: Context, pressed: bool, auto: bool) -> bool {
        if seat != self.previous {
            self.previous = seat;
            self.until = if auto && seat == Context::Pilot && !self.pinned {
                now.saturating_add(AUTO_US)
            } else {
                0
            };
        }
        if pressed {
            self.pinned = !(self.pinned || now < self.until);
            self.until = 0;
        }
        self.pinned || now < self.until
    }
}

/// One cheap poll after the input state lock has been released. Only
/// rebuild the panel on changes. In particular, mouse motion does no work.
pub(in crate::modules::gameinput) fn refresh(pressed: bool, mapped: bool, blocked: bool) {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    static STATE: LazyLock<Mutex<State>> = LazyLock::new(Default::default);
    if *MODE == Mode::Disabled || blocked {
        return;
    }
    let now = super::super::now();
    if !pressed && now < NEXT.load(Ordering::Relaxed) {
        return;
    }
    NEXT.store(now.saturating_add(UPDATE_US), Ordering::Relaxed);
    let mut state = STATE.lock().unwrap_or_else(|e| e.into_inner());
    let c = context();
    let enabled = super::mnk_enabled();
    let visible = state.visible(now, c, pressed, *MODE == Mode::Pilot && mapped);
    let welcome = *MODE == Mode::Pilot
        && state.welcome(
            now,
            pressed || visible,
            larp_gpu::dlss::wanted(),
            larp_gpu::dlss::rendering_started(),
        );
    if welcome {
        if !state.greeting {
            let keyboard = enabled && !assigned(&load_config());
            overlay::keyboard_guide(Some(reminder(keyboard)));
            tracing::info!(keyboard, "Samogon: showing F10 menu reminder");
            state.greeting = true;
        }
        return;
    }
    if state.greeting {
        state.greeting = false;
        overlay::keyboard_guide(None);
    }
    let key = (
        c,
        super::CONFIG_REV.load(Ordering::Acquire),
        i18n::language(),
    );
    if visible && enabled && state.shown != Some(key) {
        let cfg = load_config();
        if !assigned(&cfg) {
            overlay::keyboard_guide(Some(panel(c, &cfg)));
            state.shown = Some(key);
            return;
        }
        state.pinned = false;
        state.until = 0;
    } else if visible && enabled {
        return;
    }
    if state.shown.take().is_some() {
        overlay::keyboard_guide(None);
    }
}

// Prefer a regular key when a profile gives the numpad first. Do not
// substitute defaults for an empty custom binding.
fn best(keys: &[u8]) -> String {
    keys.iter()
        .copied()
        .find(|k| !(0x60..=0x6f).contains(k))
        .or_else(|| keys.first().copied())
        .filter(|&k| k != 0)
        .map_or_else(|| "-".into(), vk_name)
}

fn pair(a: &[u8], b: &[u8]) -> String {
    format!("{} / {}", best(a), best(b))
}

fn reminder(keyboard: bool) -> Panel {
    let mut p = Panel {
        columns: 30,
        rows: Vec::new(),
    };
    for (name, shortcut) in [
        ("guide.settings", "F10"),
        ("guide.stats", "F9"),
        if keyboard {
            ("guide.keys", "F1")
        } else {
            ("guide.pad", "View + Menu")
        },
    ] {
        p.rows.push(Row {
            band: if shortcut == "F10" { Band::Title } else { Band::Plain },
            spans: vec![
                Span {
                    column: 0,
                    text: i18n::text(name).into(),
                    tone: Tone::Text,
                },
                Span {
                    column: p.columns - shortcut.len() as u16,
                    text: shortcut.into(),
                    tone: Tone::Rgb([255, 151, 94]),
                },
            ],
        });
    }
    p.fit(30)
}

fn panel(c: Context, b: &Bindings) -> Panel {
    use super::{A, B, LEFT_SHOULDER, LEFT_STICK, Y};
    let mut p = Panel {
        columns: 36,
        rows: Vec::new(),
    };
    let mut line = |key: &'static str, value: String, band: Band| {
        let col = 36_u16.saturating_sub(value.chars().count() as u16);
        let tone = if band == Band::Title {
            Tone::Heading
        } else {
            Tone::Text
        };
        p.rows.push(Row {
            band,
            spans: vec![
                Span {
                    column: 0,
                    text: i18n::text(key).to_owned(),
                    tone,
                },
                Span {
                    column: col,
                    text: value,
                    tone: Tone::Rgb([255, 151, 94]),
                },
            ],
        });
    };
    let button = |bit| {
        b.buttons
            .iter()
            .find(|(_, mask)| *mask == bit)
            .map_or_else(|| "-".into(), |(v, _)| vk_name(*v))
    };
    let f = &b.flight;
    match c {
        Context::Pilot => {
            line("guide.aircraft", "F1".into(), Band::Title);
            line("guide.accelerate", best(&f.throttle_up), Band::Plain);
            line("guide.rotate", best(&f.pitch_up), Band::Plain);
            line("guide.gear", best(&f.gear), Band::Plain);
            line("guide.brake", best(&f.throttle_down), Band::Plain);
            line("guide.pitch", pair(&f.pitch_up, &f.pitch_down), Band::Plain);
            line("guide.roll", pair(&f.roll_left, &f.roll_right), Band::Plain);
            line("guide.rudder", pair(&f.yaw_left, &f.yaw_right), Band::Plain);
            line("guide.fire", best(&f.fire), Band::Plain);
            if super::FLIGHT_MOUSE.load(Ordering::Relaxed) {
                line("guide.mouse", i18n::text("guide.stick").into(), Band::Plain);
            }
        }
        Context::Wheel => {
            line("guide.drive", "F1".into(), Band::Title);
            line("guide.pedals", pair(&b.move_up, &b.move_down), Band::Plain);
            line(
                "guide.steer",
                pair(&b.move_left, &b.move_right),
                Band::Plain,
            );
            line("guide.handbrake", best(&[b.handbrake_vk]), Band::Plain);
            line("guide.horn", best(&b.horn_vks), Band::Plain);
            line("guide.lights", best(&b.headlights_vks), Band::Plain);
            line("guide.vehicle", button(Y), Band::Plain);
        }
        Context::Foot => {
            line("guide.foot", "F1".into(), Band::Title);
            line(
                "guide.run_jump",
                format!("{} / {}", button(LEFT_STICK), button(A)),
                Band::Plain,
            );
            line("guide.crouch", button(B), Band::Plain);
            line("guide.vehicle", button(Y), Band::Plain);
            line("guide.wheel", button(LEFT_SHOULDER), Band::Plain);
            line("guide.drag", best(&b.right_drag_vks), Band::Plain);
            if f.any() {
                line("guide.aircraft", "".into(), Band::Title);
                line("guide.accelerate", best(&f.throttle_up), Band::Plain);
                line("guide.rotate", best(&f.pitch_up), Band::Plain);
                line("guide.gear", best(&f.gear), Band::Plain);
            }
        }
    }
    line("guide.options", "F10".into(), Band::Plain);
    p.fit(36)
}

#[cfg(test)]
mod tests {
    use super::super::{Profile, build_bindings, preset_entries};
    use super::*;

    #[test]
    fn menu_reminder_waits_for_input_and_yields_permanently_to_f1() {
        let mut state = State::default();
        assert!(!state.welcome(100, false, false, false));
        // No unblocked polls for two minutes during warm-up.
        let now = 120_000_000;
        assert!(state.welcome(now, false, false, false));
        assert!(state.welcome(now + WELCOME_US - 1, false, false, false));
        assert!(!state.welcome(now + WELCOME_US, false, false, false));
        assert!(!state.welcome(now * 3, false, false, false));
        let mut state = State::default();
        assert!(state.welcome(now, false, false, false));
        assert!(!state.welcome(now + 1, true, false, false));
        assert!(!state.welcome(now + 2, false, false, false));
    }

    #[test]
    fn reminder_appears_after_the_scene_and_waits_out_the_first_hitch() {
        let start = 35_000_000;
        let scene = start + 31_000_000;
        let mut s = State::default();
        for t in [start, start + WELCOME_US, scene - 1] {
            assert!(!s.welcome(t, false, true, false));
        }
        assert!(!s.welcome(scene, false, true, true));
        let shown = scene + SETTLE_US;
        assert!(!s.welcome(shown - 1, false, true, true));
        assert!(s.welcome(shown, false, true, true));
        assert!(s.welcome(shown + WELCOME_US - 1, false, true, true));
        assert!(!s.welcome(shown + WELCOME_US, false, true, true));
        assert!(!s.welcome(shown * 5, false, true, false));
    }

    #[test]
    fn a_missing_dispatch_has_a_fallback_but_help_cancels_even_before_the_scene() {
        let start = 60_000_000;
        let mut s = State::default();
        assert!(!s.welcome(start, false, true, false));
        assert!(s.welcome(start + NO_RENDER_TIMEOUT_US, false, true, false));
        assert!(!s.welcome(start + NO_RENDER_TIMEOUT_US + WELCOME_US, false, true, true));
        let mut s = State::default();
        assert!(!s.welcome(start, true, true, false));
        assert!(!s.welcome(start + SETTLE_US, false, true, true));
        assert!(!s.welcome(start + NO_RENDER_TIMEOUT_US, false, true, true));
    }

    #[test]
    fn launcher_only_and_manual_mode_leave_custom_keys_alone() {
        assert!(select(false, Some("pilot")) == Mode::Disabled);
        assert!(select(true, Some("off")) == Mode::Disabled);
        assert!(select(true, Some("manual")) == Mode::Manual);
        assert!(select(true, None) == Mode::Pilot);
        let mut b = build_bindings(&preset_entries(Profile::Classic));
        assert!(!assigned(&b));
        b.flight.gear = vec![F1];
        assert!(assigned(&b));
    }

    #[test]
    fn pilot_entry_times_out_can_be_dismissed_and_only_reopens_on_reentry() {
        let mut s = State::default();
        assert!(!s.visible(0, Context::Foot, false, true));
        assert!(s.visible(10, Context::Pilot, false, true));
        assert!(s.visible(10 + AUTO_US - 1, Context::Pilot, false, true));
        assert!(!s.visible(10 + AUTO_US, Context::Pilot, false, true));
        assert!(!s.visible(20 + AUTO_US, Context::Foot, false, true));
        assert!(s.visible(25 + AUTO_US, Context::Pilot, false, true));
        assert!(!s.visible(27 + AUTO_US, Context::Pilot, true, true));
        assert!(!s.visible(29 + AUTO_US, Context::Pilot, false, true));
    }

    #[test]
    fn pinned_help_follows_the_seat_and_survives_timeout_until_toggled() {
        let mut s = State::default();
        assert!(!s.visible(1, Context::Pilot, false, false));
        assert!(s.visible(2, Context::Pilot, true, false));
        assert!(s.visible(AUTO_US + 5, Context::Wheel, false, false));
        assert!(!s.visible(AUTO_US + 6, Context::Foot, true, true));
    }

    #[test]
    fn pilot_uses_real_rebinds_and_prefers_regular_keys() {
        let mut b = build_bindings(&preset_entries(Profile::Classic));
        let labels = |b: &Bindings| {
            panel(Context::Pilot, b)
                .rows
                .iter()
                .map(|r| r.spans[1].text.clone())
                .collect::<Vec<_>>()
        };
        let keys = labels(&b);
        assert_eq!(&keys[1..8], ["W", "K", "G", "S", "K / I", "J / L", "A / D"]);
        b.flight.throttle_up = vec![b'R'];
        b.flight.pitch_up.clear();
        let keys = labels(&b);
        assert_eq!(&keys[1..3], ["R", "-"]);
        assert_eq!(best(&[0x65]), "Num5");
    }
}
