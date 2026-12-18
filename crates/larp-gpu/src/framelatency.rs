//! Opt-in cap on the frames the swap chain queues (`LARP_MAX_FRAME_LATENCY=1..3`).
//!
//! The flip-model swap chain is made without a waitable object, so DXGI keeps
//! its default of 3 queued frames: with the title ahead of the screen, up to
//! three presents stand between the title's input and the picture. With the
//! variable set the swap chain is made with
//! `DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT`, its latency is set to
//! the value, and each present first waits (at most [`WAIT_MS`]) on the
//! swap chain's object, so no more than that many frames are queued.
//! Off unless set; not used where Streamline's or Intel's swap chain stands in
//! for ours (they own the present).

use std::sync::OnceLock;
use std::sync::atomic::{AtomicBool, Ordering};

/// The longest a present waits for the swap chain's object, milliseconds: a
/// stuck wait costs a frame, never the run.
pub(crate) const WAIT_MS: u32 = 100;

/// Whether the swap chain in use was made with the waitable flag.
static MADE: AtomicBool = AtomicBool::new(false);

/// `1..=3` as asked; anything else (unset, `0`, junk, more than DXGI's 3): off.
pub(crate) fn parse(value: Option<&str>) -> Option<u32> {
    match value?.trim().parse::<u32>().ok()? {
        n @ 1..=3 => Some(n),
        _ => None,
    }
}

/// The frame latency asked for (`LARP_MAX_FRAME_LATENCY`).
pub(crate) fn wanted() -> Option<u32> {
    static ASKED: OnceLock<Option<u32>> = OnceLock::new();
    *ASKED.get_or_init(|| {
        let raw = std::env::var("LARP_MAX_FRAME_LATENCY").ok();
        let asked = parse(raw.as_deref());
        if raw.as_deref().is_some_and(|v| !v.trim().is_empty() && v.trim() != "0") && asked.is_none() {
            tracing::warn!("LARP_MAX_FRAME_LATENCY: not 1 to 3; off");
        }
        asked
    })
}

/// Whether the swap chain to be made takes the waitable flag, `owned` being
/// whether the layer's own swap chain is the one presenting.
pub(crate) fn applies(owned: bool) -> bool {
    owned && wanted().is_some()
}

pub(crate) fn set_made(on: bool) {
    MADE.store(on, Ordering::Relaxed);
}

/// The flag bit for the swap chain's flags while one was made waitable.
pub(crate) fn flag_bits() -> u32 {
    if MADE.load(Ordering::Relaxed) { 0x40 } else { 0 } // DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_accepts_one_to_three_only() {
        assert_eq!(parse(None), None);
        assert_eq!(parse(Some("")), None);
        assert_eq!(parse(Some("0")), None);
        assert_eq!(parse(Some("1")), Some(1));
        assert_eq!(parse(Some(" 2 ")), Some(2));
        assert_eq!(parse(Some("3")), Some(3));
        assert_eq!(parse(Some("4")), None);
        assert_eq!(parse(Some("-1")), None);
        assert_eq!(parse(Some("abc")), None);
    }

    #[test]
    fn flag_matches_dxgi() {
        use windows::Win32::Graphics::Dxgi::DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT;
        assert_eq!(DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT.0, 0x40);
    }

    #[test]
    fn not_applied_when_another_swap_chain_presents() {
        assert!(!applies(false));
    }
}
