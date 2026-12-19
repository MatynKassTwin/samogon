//! Even frame pacing of the title's presents (`LARP_PACE_FPS=<fps>`, e.g. `15`).
//!
//! Frame generation (XeSS FG, MVFG) places its generated picture halfway
//! between two of the title's frames, so it looks even only when those frames
//! come at an even rate. A GPU-bound title on a slow card presents at 58 to
//! 80 ms one frame to the next (a GTX 1660 at about 14 fps): the generated
//! pictures land early or late and the motion judders. Each present here waits
//! for its slot on a fixed grid (`1 / fps` apart), sleeping to about 2 ms
//! before it (the process runs at a 1 ms timer, `timeBeginPeriod`) and
//! spinning the rest, so the title's frames leave at the same interval. A
//! frame later than its slot by more than half an interval starts the grid
//! again from now instead of hurrying the next ones.
//!
//! Even pacing (`LARP_EVEN_PACING`, on unless `0`): a late frame never makes
//! the next one shorter to catch up. Catching up gave, at 56 ms frames on a
//! 50 ms grid, presents 56 and 44 ms apart in turn (judder); now each late
//! present starts the grid again from itself, so presents are never closer
//! than one interval. As `shadder6/SHADDER` and `MrEikka/jaxe` (`frame.rs`,
//! `LARP_EVEN_PACING`/`JAXE_EVEN_PACING`, GPL-3.0) do for the title's frame
//! clock; here at the present.

use std::sync::Mutex;
use std::sync::OnceLock;
use std::sync::atomic::{AtomicU8, AtomicU64, Ordering};
use std::time::{Duration, Instant};

/// Sleep up to this long before a slot, then spin.
const SPIN: Duration = Duration::from_millis(2);

// Optional desktop mode. Estimate the GPU work of a title frame using the
// queue clocks the meter already samples. A soft target for our queues,
// never a hardware utilization guarantee or a limit on other programs.
const FAST_US: u64 = 33_334;
const SLOW_US: u64 = 100_000;
static DESKTOP_US: AtomicU64 = AtomicU64::new(FAST_US);

// No environment writes from the in-game menu. Keep the CLI's decimal
// frame rates, including nonstandard ones, until a manual choice is made.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Cap {
    Off,
    Fixed(Duration),
    Desktop,
}

const SELECTABLE: [&str; 7] = ["off", "15", "18", "20", "24", "25", "desktop"];
static MANUAL: AtomicU8 = AtomicU8::new(u8::MAX);

fn parse_cap(value: &str) -> Cap {
    if value.trim().eq_ignore_ascii_case("desktop") {
        return Cap::Desktop;
    }
    match value.trim().parse::<f64>() {
        Ok(fps) if (5.0..=120.0).contains(&fps) => Cap::Fixed(Duration::from_secs_f64(1.0 / fps)),
        _ => Cap::Off,
    }
}

fn slots() -> &'static [Cap; SELECTABLE.len()] {
    static SLOTS: OnceLock<[Cap; SELECTABLE.len()]> = OnceLock::new();
    SLOTS.get_or_init(|| SELECTABLE.map(parse_cap))
}

fn mode() -> Cap {
    let choice = MANUAL.load(Ordering::Acquire);
    if choice != u8::MAX {
        return slots()[choice as usize];
    }
    static INITIAL: OnceLock<Cap> = OnceLock::new();
    *INITIAL.get_or_init(|| {
        let value = std::env::var("LARP_PACE_FPS").unwrap_or_default();
        let initial = parse_cap(&value);
        match initial {
            Cap::Desktop => tracing::info!("frame pacing: desktop, 10 to 30 base fps, aiming at 82% queue occupancy"),
            Cap::Fixed(d) => {
                let fps = 1.0 / d.as_secs_f64();
                tracing::info!(fps, "frame pacing: the title's presents leave on an even grid (LARP_PACE_FPS)");
            }
            Cap::Off if value.trim().parse::<f64>().is_ok() => tracing::warn!("LARP_PACE_FPS: out of 5 to 120; off"),
            _ => {}
        }
        initial
    })
}

pub fn pace_mode() -> &'static str {
    let current = mode();
    slots().iter().position(|&s| s == current).map_or("custom", |i| SELECTABLE[i])
}

pub fn set_pace_mode(value: &str) {
    if cfg!(windows) && std::env::var("SAMOGON_MENU").as_deref() == Ok("1") && !crate::host::on_wine()
        && let Some(i) = SELECTABLE.iter().position(|&s| s == value)
    {
        let mut next = NEXT.lock().unwrap_or_else(|e| e.into_inner());
        *next = None;
        DESKTOP_US.store(FAST_US, Ordering::Relaxed);
        MANUAL.store(i as u8, Ordering::Release);
    }
}

#[test]
fn desktop_choices_keep_cli_rates_and_reset_cleanly() {
    assert_eq!(parse_cap(" DESKTOP "), Cap::Desktop);
    for value in ["off", "", "-18", "NaN", "inf", "4", "121"] {
        assert_eq!(parse_cap(value), Cap::Off);
    }
    for fps in [5.0, 15.0, 18.0, 19.5, 20.0, 24.0, 25.0, 120.0] {
        assert_eq!(parse_cap(&fps.to_string()), Cap::Fixed(Duration::from_secs_f64(1.0 / fps)));
    }
    assert_eq!(slots()[0], Cap::Off);
    assert_eq!(slots()[4], Cap::Fixed(Duration::from_nanos(41_666_667)));
    assert_eq!(slots()[6], Cap::Desktop);
}

fn next_us(current: u64, busy: Option<f64>, fps: f64) -> u64 {
    let Some(busy) = busy else { return current };
    // Ignore stalls and missing/invalid clocks. Keep a dead band and
    // recover gradually to avoid bouncing between two frame rates.
    if !(0.0..=100.0).contains(&busy) || !(6.0..=240.0).contains(&fps) || (78.0..=86.0).contains(&busy) {
        return current;
    }
    let target = (1_000_000.0 * busy / (82.0 * fps)).round() as u64;
    if busy > 86.0 {
        target.clamp(current, SLOW_US)
    } else {
        target.clamp((current * 9 / 10).max(FAST_US), current)
    }
}

pub(crate) fn sample(busy: Option<f64>, fps: f64) {
    if mode() == Cap::Desktop {
        let current = DESKTOP_US.load(Ordering::Relaxed);
        DESKTOP_US.store(next_us(current, busy, fps), Ordering::Relaxed);
    }
}

// Called once per title frame, before the generator can take over. Its
// own presents must remain free to land between two title frames.
pub(crate) fn before_generation() {
    if mode() == Cap::Desktop {
        wait_for_slot(Duration::from_micros(DESKTOP_US.load(Ordering::Relaxed)), Duration::ZERO);
    } else if let Some(duration) = fixed_slot(true) {
        // A sleeping wait avoids occupying a logical CPU for the last
        // 2 ms of every frame on the low-end desktop profiles.
        wait_for_slot(duration, Duration::ZERO);
    }
}

// A built-in generator can own the entire present and return without
// reaching before_present(). Put the launcher cap on its input instead.
// The SAMOGON_MENU flag also exists when users lock the menu (value 0).
// Preserve the regular command-line wait site for non-launcher sessions.
fn fixed_slot(before: bool) -> Option<Duration> {
    static LAUNCHER: OnceLock<bool> = OnceLock::new();
    let active = *LAUNCHER.get_or_init(|| std::env::var_os("SAMOGON_MENU").is_some());
    fixed_slot_for(interval(), active, before)
}

fn fixed_slot_for(grid: Option<Duration>, launcher: bool, before: bool) -> Option<Duration> {
    grid.filter(|_| launcher == before)
}

#[test]
fn a_fixed_launcher_limit_waits_once_even_when_the_generator_owns_present() {
    for launcher in [false, true] {
        for ms in [40, 50, 67] {
            let slot = Some(Duration::from_millis(ms));
            let early = fixed_slot_for(slot, launcher, true);
            let late = fixed_slot_for(slot, launcher, false);
            assert_ne!(early.is_some(), late.is_some());
            assert_eq!(early.is_some(), launcher);
            assert_eq!(early.or(late), slot);
        }
        for before in [false, true] {
            assert_eq!(fixed_slot_for(None, launcher, before), None);
        }
    }
}

fn interval() -> Option<Duration> {
    match mode() {
        Cap::Fixed(d) => Some(d),
        _ => None,
    }
}

/// The next slot on the grid, once the first present set it.
static NEXT: Mutex<Option<Instant>> = Mutex::new(None);

/// Whether a late frame starts the grid again at once (`LARP_EVEN_PACING`).
fn even() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    *ON.get_or_init(|| std::env::var("LARP_EVEN_PACING").map_or(true, |v| v.trim() != "0"))
}

/// Where the next present goes given its slot `next` and the time `now`:
/// how long to wait, and the slot after it.
fn plan(next: Option<Instant>, now: Instant, interval: Duration) -> (Duration, Instant) {
    plan_with(next, now, interval, even())
}

fn plan_with(next: Option<Instant>, now: Instant, interval: Duration, even: bool) -> (Duration, Instant) {
    match next {
        Some(slot) if slot >= now => (slot - now, slot + interval),
        // Late by less than half an interval, catching up: no wait, the grid holds.
        Some(slot) if !even && now - slot < interval / 2 => (Duration::ZERO, slot + interval),
        // Late by more (a load, a hitch): the grid starts again from now.
        _ => (Duration::ZERO, now + interval),
    }
}

/// Before the title's present: waits for its slot on the grid.
pub(crate) fn before_present() {
    let Some(interval) = fixed_slot(false) else { return };
    wait_for_slot(interval, SPIN);
}

fn wait_for_slot(interval: Duration, spin: Duration) {
    let now = Instant::now();
    let wait = {
        let mut next = NEXT.lock().unwrap_or_else(|e| e.into_inner());
        let (wait, after) = plan(*next, now, interval);
        *next = Some(after);
        wait
    };
    if wait.is_zero() {
        return;
    }
    let _zone = larp_tracy::zone!("frame pacing: wait");
    let deadline = now + wait;
    if wait > spin {
        std::thread::sleep(wait - spin);
    }
    while Instant::now() < deadline {
        std::hint::spin_loop();
    }
}

#[test]
fn desktop_pacing_uses_the_measured_queue_time_and_recovers_gradually() {
    let loaded = next_us(FAST_US, Some(98.0), 14.0);
    assert_eq!(loaded, 85_366);
    assert_eq!(next_us(loaded, Some(82.0), 11.7), loaded);
    assert_eq!(next_us(loaded, Some(30.0), 11.7), loaded * 9 / 10);
    assert_eq!(next_us(FAST_US, Some(5.0), 30.0), FAST_US);
    assert_eq!(next_us(FAST_US, Some(100.0), 8.0), SLOW_US);
    for (busy, fps) in [(None, 14.0), (Some(f64::NAN), 14.0), (Some(99.0), 2.0), (Some(99.0), f64::NAN)] {
        assert_eq!(next_us(loaded, busy, fps), loaded);
    }
}

#[cfg(test)]
#[test]
fn the_grid_waits_holds_and_restarts() {
    let t = Instant::now();
    let i = Duration::from_millis(66);
    // First present: no slot yet, the grid starts.
    assert_eq!(plan(None, t, i), (Duration::ZERO, t + i));
    // Early by 10 ms: waits for the slot, the next is one interval on.
    let slot = t + i;
    assert_eq!(plan(Some(slot), slot - Duration::from_millis(10), i), (Duration::from_millis(10), slot + i));
    // Late by 20 ms (under half), catching up: no wait, grid kept.
    assert_eq!(plan_with(Some(slot), slot + Duration::from_millis(20), i, false), (Duration::ZERO, slot + i));
    // Late by 40 ms (over half): grid restarts from now.
    let late = slot + Duration::from_millis(40);
    assert_eq!(plan_with(Some(slot), late, i, false), (Duration::ZERO, late + i));
}

#[test]
fn even_pacing_never_shortens_after_a_late_frame() {
    let t = Instant::now();
    let i = Duration::from_millis(50);
    let slot = t + i;
    // Early: waits as before.
    assert_eq!(plan_with(Some(slot), slot - Duration::from_millis(5), i, true), (Duration::from_millis(5), slot + i));
    // Late by 6 ms: the next present is a whole interval after this one, not 44 ms.
    let late = slot + Duration::from_millis(6);
    assert_eq!(plan_with(Some(slot), late, i, true), (Duration::ZERO, late + i));
}
