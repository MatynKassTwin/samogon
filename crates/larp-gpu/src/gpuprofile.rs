//! `LARP_GPU_PROFILE=1`: one log line every report (5 s) with the top
//! groups of GPU work by average time a frame, and their share of the
//! frame's GPU time. Set the value to `deep` for 64 groups with the same
//! marks, without enabling per-draw instrumentation.
//!
//! The timing itself is the card-time machinery of [`crate::cardzones`]
//! (timestamp queries written into the host lists, resolved into a mapped
//! read-back buffer at the list's close and read when the list's flight
//! lands, never waited for). This mode takes only the coarse marks, the
//! ones the profiler's zones use, and sums them by name:
//!
//! * `draws WxH, N targets[ and depth]`: draws into one set of targets, so
//!   one render pass of the title (its size is the render target's);
//! * `draws no target`, and dispatches by their program's stage and hash;
//! * `list start, before a draw or dispatch`: what the title records
//!   before its first draw or dispatch of a list.
//!
//! The title's own PIX event names are NOT available here: the decoded
//! markers go to the host's debug layer, and nothing hands them to the
//! timestamps. Labels are therefore target sets and program hashes. To map
//! a label to a pass later, use the target size (the same size in the
//! frame is the same pass family), and `LARP_SHADER_NAMES` (a file of
//! `hash<TAB>name` lines) to name the programs.
//!
//! The layer's own lists (upscaler, uploads, copies) take no timestamps in
//! this mode; their time is in none of the groups (`LARP_CARD_TIMES` has it).
//!
//! Cost with the variable unset: one cached boolean per mark site. Set: one
//! timestamp per group change in a list (at most 255 a list, all in one
//! query heap made once per list), one resolve per list.

use std::sync::OnceLock;
use std::sync::atomic::{AtomicBool, Ordering};

/// Groups in the line.
pub(crate) const TOP: usize = 8;

/// Choose the output length at report time. This never changes the number
/// or granularity of GPU timestamps, so profiles remain comparable.
pub(crate) fn report_size(value: Option<&str>) -> usize {
    match value {
        Some("deep") => 64,
        _ => TOP,
    }
}

#[test]
fn more_groups_are_opt_in() {
    assert_eq!(report_size(None), 8);
    assert_eq!(report_size(Some("1")), 8);
    assert_eq!(report_size(Some("deep")), 64);
}

static DISABLED: AtomicBool = AtomicBool::new(false);

/// Whether `LARP_GPU_PROFILE` is set (not empty, not 0) and has not been
/// given up on ([`give_up`]).
#[inline(always)]
pub(crate) fn enabled() -> bool {
    static ENV: OnceLock<bool> = OnceLock::new();
    *ENV.get_or_init(|| std::env::var("LARP_GPU_PROFILE").is_ok_and(|v| !v.is_empty() && v != "0"))
        && !DISABLED.load(Ordering::Relaxed)
}

/// The card gave no timestamps: says so once and turns the mode off.
pub(crate) fn give_up(why: &str) {
    if !DISABLED.swap(true, Ordering::Relaxed) {
        tracing::warn!("LARP_GPU_PROFILE: GPU timestamps are not available ({why}); the GPU profile is off");
    }
}

/// One group of work: its name, ms a frame, stretches a frame.
#[derive(Debug, Clone, PartialEq)]
pub(crate) struct Group {
    pub name: String,
    pub ms: f64,
    pub stretches: f64,
}

/// Adds `more` into `groups` by name.
pub(crate) fn merge(groups: &mut Vec<Group>, more: impl IntoIterator<Item = Group>) {
    for g in more {
        match groups.iter_mut().find(|x| x.name == g.name) {
            Some(x) => {
                x.ms += g.ms;
                x.stretches += g.stretches;
            }
            None => groups.push(g),
        }
    }
}

/// The `n` heaviest groups (heavier first, equal by name), the total ms of
/// all groups, and the ms of those left out.
pub(crate) fn top(mut groups: Vec<Group>, n: usize) -> (Vec<Group>, f64, f64) {
    let total: f64 = groups.iter().map(|g| g.ms).sum();
    groups.sort_by(|a, b| b.ms.total_cmp(&a.ms).then_with(|| a.name.cmp(&b.name)));
    groups.truncate(n);
    let rest = (total - groups.iter().map(|g| g.ms).sum::<f64>()).max(0.0);
    (groups, total, rest)
}

/// The log line: the groups with ms and percent of `total`, then the total.
pub(crate) fn line(frames: f64, groups: &[Group], total: f64, rest: f64) -> String {
    let pct = |ms: f64| if total > 0.0 { ms * 100.0 / total } else { 0.0 };
    let items: Vec<String> = groups
        .iter()
        .map(|g| format!("{} {:.2} ms {:.0}% ({:.1}x)", g.name, g.ms, pct(g.ms), g.stretches))
        .collect();
    format!(
        "GPU profile (LARP_GPU_PROFILE), per frame over {frames:.0} frames: {}; {:.2} ms in other groups; total {total:.2} ms",
        items.join("; "),
        rest
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn g(name: &str, ms: f64, n: f64) -> Group {
        Group { name: name.into(), ms, stretches: n }
    }

    #[test]
    fn merge_adds_by_name() {
        let mut a = vec![g("a", 1.0, 2.0)];
        merge(&mut a, [g("a", 0.5, 1.0), g("b", 2.0, 1.0)]);
        assert_eq!(a, vec![g("a", 1.5, 3.0), g("b", 2.0, 1.0)]);
    }

    #[test]
    fn top_sorts_cuts_and_totals() {
        let all: Vec<Group> = (0..12).map(|i| g(&format!("g{i}"), f64::from(i), 1.0)).collect();
        let (t, total, rest) = top(all, TOP);
        assert_eq!(t.len(), 8);
        assert_eq!(t[0].name, "g11");
        assert!((total - 66.0).abs() < 1e-9);
        assert!((rest - (0.0 + 1.0 + 2.0 + 3.0)).abs() < 1e-9);
    }

    #[test]
    fn top_of_nothing_and_ties() {
        let (t, total, rest) = top(vec![], 8);
        assert!(t.is_empty() && total == 0.0 && rest == 0.0);
        let (t, ..) = top(vec![g("b", 1.0, 1.0), g("a", 1.0, 1.0)], 8);
        assert_eq!(t[0].name, "a");
    }

    #[test]
    fn line_has_percent_and_total() {
        let s = line(300.0, &[g("draws 853x480, 1 target", 6.0, 40.0)], 8.0, 2.0);
        assert!(s.contains("draws 853x480, 1 target 6.00 ms 75% (40.0x)"), "{s}");
        assert!(s.contains("2.00 ms in other groups; total 8.00 ms"), "{s}");
        assert!(line(1.0, &[], 0.0, 0.0).contains("total 0.00 ms"));
    }
}
