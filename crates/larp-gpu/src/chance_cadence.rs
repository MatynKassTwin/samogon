//! Pick a multiplier for ChanceFrame without pacing or discarding a real
//! frame. The setting is a target, not a limiter: 20 FPS at a 30 target
//! uses 2x, not a 3:2 pattern with alternating short and long intervals.
use std::time::Duration;

#[derive(Default)]
pub(super) struct Cadence {
    target: u32,
    limit: u32,
    extra: u32,
    frame_ms: f64,
    candidate: u32,
    held_ms: f64,
}

impl Cadence {
    /// The caller supplies measured intervals of original frames, never
    /// generated ones. The selected 2x or 3x mode is a hard upper bound.
    pub(super) fn choose(&mut self, target: u32, limit: u32, step: Duration, discontinuity: bool) -> u32 {
        if target == 0 || !(1..=2).contains(&limit) {
            if self.target != 0 {
                *self = Self::default();
            }
            return limit;
        }
        let elapsed = step.as_secs_f64() * 1000.0;
        if target != self.target || limit != self.limit {
            *self = Self { target, limit, extra: 1, ..Self::default() };
        }
        if discontinuity || !(1.0..200.0).contains(&elapsed) {
            self.held_ms = 0.0;
            return self.extra;
        }
        // Filter with a time constant, so a noisy 15 FPS input and a
        // quiet 30 FPS input take roughly as long to change modes.
        // A single missed deadline (for instance 120 ms at 30 FPS)
        // must not bias the filter for the entire dwell interval.
        let upper = if self.frame_ms > 0.0 { (1.6 * self.frame_ms).min(100.0) } else { 100.0 };
        let ms = elapsed.clamp(6.0, upper);
        if self.frame_ms == 0.0 {
            self.frame_ms = ms;
        } else {
            self.frame_ms += (ms - self.frame_ms) * (ms / 500.0).clamp(0.01, 0.20);
        }
        let needed = self.frame_ms * f64::from(target) / 1000.0;
        let next = if self.extra < self.limit && needed > f64::from(self.extra + 1) * 1.08 {
            self.extra + 1
        } else if self.extra > 0 && needed <= f64::from(self.extra) * 1.02 {
            self.extra - 1
        } else {
            self.held_ms = 0.0;
            return self.extra;
        };
        if self.candidate != next {
            self.candidate = next;
            self.held_ms = 0.0;
        }
        self.held_ms += ms;
        let dwell = if next > self.extra { 450.0 } else { 900.0 };
        if self.held_ms >= dwell {
            self.extra = next;
            self.held_ms = 0.0;
        }
        self.extra
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hold(rate: &mut Cadence, floor: u32, limit: u32, fps: f64, seconds: f64) -> u32 {
        for _ in 0..(seconds * fps).ceil() as usize {
            let count = rate.choose(floor, limit, Duration::from_secs_f64(1.0 / fps), false);
            assert!(count <= limit);
        }
        rate.extra
    }

    #[test]
    fn use_fewer_generated_pictures_with_enough_real_frames() {
        let c = &mut Cadence::default();
        for (rate, expected) in [(12., 2), (20., 1), (30., 0), (60., 0), (18., 1), (11., 2)] {
            assert_eq!(hold(c, 30, 2, rate, 4.), expected);
        }
        assert_eq!(hold(c, 30, 1, 10., 4.), 1);
        assert_eq!(hold(c, 60, 2, 22., 4.), 2);
        assert_eq!(hold(c, 48, 2, 30., 4.), 1);
        assert_eq!(hold(c, 40, 2, 45., 4.), 0);
    }

    #[test]
    fn one_hitch_and_threshold_jitter_do_not_toggle_generation() {
        let c = &mut Cadence::default();
        assert_eq!(hold(c, 30, 2, 30., 4.), 0);
        assert_eq!(c.choose(30, 2, Duration::from_secs(3), true), 0);
        assert_eq!(c.choose(30, 2, Duration::from_millis(120), false), 0);
        assert_eq!(hold(c, 30, 2, 30., 2.), 0);
        for ms in [34, 36, 34, 35, 33, 35].into_iter().cycle().take(500) {
            assert_eq!(c.choose(30, 2, Duration::from_millis(ms), false), 0);
        }
        assert_eq!(hold(c, 30, 2, 24., 3.), 1);
        assert_eq!(hold(c, 30, 2, 28.5, 3.), 1);
        assert_eq!(hold(c, 30, 2, 30., 4.), 0);
    }

    #[test]
    fn fixed_modes_are_immediate_and_reconfiguration_discards_dwell() {
        let c = &mut Cadence::default();
        for limit in 0..=4 {
            assert_eq!(c.choose(0, limit, Duration::ZERO, false), limit);
        }
        assert_eq!(hold(c, 30, 2, 30., 0.8), 1);
        assert_eq!(hold(c, 40, 2, 40., 0.2), 1);
        assert_eq!(hold(c, 40, 2, 40., 0.9), 0);
        assert_eq!(c.choose(0, 2, Duration::ZERO, false), 2);
        assert_eq!(c.choose(30, 0, Duration::ZERO, false), 0);
    }
}
