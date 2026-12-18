//! The corner panel's fade while Alt is held: it drops to a lower opacity so the picture behind it
//! shows, and comes back when Alt is let go. The fade is driven by the time between two presents.
//! `LARP_PANEL_ALT_ALPHA` (0.1 to 1.0; 1.0 turns the effect off) sets the opacity while held.

use std::sync::Mutex;
use std::time::Instant;

/// Opacity while Alt is held, when the environment does not say.
pub const DEFAULT_LOW: f32 = 0.35;
/// The least opacity the environment may ask for: the text must stay readable.
pub const MIN_LOW: f32 = 0.1;
/// The time a full fade takes, either way.
pub const FADE_SECONDS: f32 = 0.1;

/// Where the fade stands: `t` is 0 with the panel as it is, 1 at the opacity `low`.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct State {
    pub t: f32,
    pub low: f32,
}

impl State {
    pub const fn new(low: f32) -> State {
        State { t: 0.0, low }
    }
}

/// Moves the fade `dt` seconds toward its target (1 with Alt down, 0 without), never past it, and
/// returns the opacity multiplier: exactly 1.0 when the fade is at rest at 0.
pub fn step(state: &mut State, alt_down: bool, dt: f32) -> f32 {
    let target = if alt_down { 1.0 } else { 0.0 };
    let dt = if dt.is_finite() { dt.max(0.0) } else { 0.0 };
    let by = (dt / FADE_SECONDS).min(1.0);
    state.t = if state.t < target { (state.t + by).min(target) } else { (state.t - by).max(target) };
    if state.t <= 0.0 { 1.0 } else { 1.0 - state.t * (1.0 - state.low) }
}

/// The opacity while held from the text of `LARP_PANEL_ALT_ALPHA`; anything out of range is ignored.
pub fn parse_low(text: Option<&str>) -> f32 {
    text.and_then(|s| s.trim().parse::<f32>().ok())
        .filter(|v| v.is_finite() && (MIN_LOW..=1.0).contains(v))
        .unwrap_or(DEFAULT_LOW)
}

struct Live {
    state: State,
    last: Option<Instant>,
}

static LIVE: Mutex<Option<Live>> = Mutex::new(None);

/// Whether either Alt is down and the game's window is the foreground one.
fn alt_down() -> bool {
    use windows::Win32::UI::Input::KeyboardAndMouse::GetAsyncKeyState;
    use windows::Win32::UI::WindowsAndMessaging::{GetForegroundWindow, GetWindowThreadProcessId};
    let mut pid = 0u32;
    // SAFETY: plain queries of the foreground window and the key's state.
    unsafe {
        let window = GetForegroundWindow();
        let ours = !window.is_invalid()
            && GetWindowThreadProcessId(window, Some(&mut pid)) != 0
            && pid == std::process::id();
        // VK_MENU is either Alt.
        ours && GetAsyncKeyState(0x12) as u16 & 0x8000 != 0
    }
}

/// The corner panel's opacity multiplier for this present: read the key once, advance the fade by
/// the time since the last call. Allocates nothing; with the effect off (1.0) makes no system call.
pub fn multiplier() -> f32 {
    let mut live = LIVE.lock().unwrap_or_else(|e| e.into_inner());
    let live = live.get_or_insert_with(|| Live {
        state: State::new(parse_low(std::env::var("LARP_PANEL_ALT_ALPHA").ok().as_deref())),
        last: None,
    });
    if live.state.low >= 1.0 {
        return 1.0;
    }
    let now = Instant::now();
    let dt = live.last.replace(now).map_or(0.0, |t| now.duration_since(t).as_secs_f32());
    let down = alt_down();
    step(&mut live.state, down, dt)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rest_is_exactly_one() {
        let mut s = State::new(0.35);
        assert_eq!(step(&mut s, false, 0.016), 1.0);
        assert_eq!(step(&mut s, false, 5.0), 1.0);
    }

    #[test]
    fn target_is_reached_after_the_fade_time_and_not_passed() {
        let mut s = State::new(0.35);
        let mut m = 1.0;
        for _ in 0..7 {
            m = step(&mut s, true, 0.016);
        }
        assert!((m - 0.35).abs() < 1e-6, "{m}");
        assert_eq!(s.t, 1.0);
        assert!((step(&mut s, true, 1.0) - 0.35).abs() < 1e-6);
        let mut up = 0.0;
        for _ in 0..7 {
            up = step(&mut s, false, 0.016);
        }
        assert_eq!(up, 1.0);
    }

    #[test]
    fn dt_zero_changes_nothing() {
        let mut s = State::new(0.35);
        step(&mut s, true, 0.05);
        let before = s;
        step(&mut s, true, 0.0);
        step(&mut s, false, 0.0);
        assert_eq!(s, before);
    }

    #[test]
    fn huge_or_bad_dt_snaps_without_overshoot() {
        let mut s = State::new(0.2);
        assert!((step(&mut s, true, 1.0e9) - 0.2).abs() < 1e-6);
        // A non-finite dt counts as no time at all.
        assert!((step(&mut s, false, f32::INFINITY) - 0.2).abs() < 1e-6);
        assert_eq!(step(&mut s, false, 1.0e9), 1.0);
        assert_eq!(step(&mut s, true, f32::NAN), 1.0);
        assert_eq!(step(&mut s, true, -3.0), 1.0);
    }

    #[test]
    fn monotonic_both_ways_and_in_range() {
        let mut s = State::new(0.35);
        let mut prev = 1.0;
        for _ in 0..20 {
            let m = step(&mut s, true, 0.013);
            assert!(m <= prev && (0.35..=1.0).contains(&m));
            prev = m;
        }
        for _ in 0..20 {
            let m = step(&mut s, false, 0.013);
            assert!(m >= prev && (0.35..=1.0).contains(&m));
            prev = m;
        }
    }

    #[test]
    fn environment_value_is_checked() {
        assert_eq!(parse_low(None), DEFAULT_LOW);
        assert_eq!(parse_low(Some("0.5")), 0.5);
        assert_eq!(parse_low(Some("1.0")), 1.0);
        assert_eq!(parse_low(Some("0.1")), 0.1);
        for bad in ["0.05", "0", "1.5", "-1", "abc", "", "NaN", "inf"] {
            assert_eq!(parse_low(Some(bad)), DEFAULT_LOW, "{bad}");
        }
    }
}
