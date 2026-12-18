//! Short menu presses can begin and end between two 8 ms keyboard samples.
//! Merge a focused window's initial navigation edge into one sample. Leave
//! ordinary controls, text entry, key repeat and the title's tap buffer alone.
use super::{KeyState, host};
use std::sync::LazyLock;
use std::sync::atomic::{AtomicU64, Ordering};

static ENABLED: LazyLock<bool> = LazyLock::new(|| std::env::var_os("SAMOGON_MENU").is_some());
const VK: [u8; 14] = [0x79, 0x0d, 0x1b, 0x20, 0x08, 0x70, 0x25, 0x26, 0x27, 0x28, b'Q', b'E', 0x21, 0x22];
static PENDING: [AtomicU64; VK.len()] = [const { AtomicU64::new(0) }; VK.len()];
const AGE_US: u64 = 100_000;

pub(super) fn enabled() -> bool {
    *ENABLED
}

fn index(key: usize, open: bool) -> Option<usize> {
    VK.iter().position(|&k| usize::from(k) == key).filter(|i| open || *i < 6)
}

pub(super) fn note(key: usize, open: bool, now: u64) {
    if *ENABLED && let Some(i) = index(key, open) {
        // Keep menu actions from being replayed into the title after close.
        PENDING[i].store((now.saturating_add(AGE_US) << 1) | u64::from(open), Ordering::Release);
    }
}

pub(super) fn clear() {
    for tap in &PENDING {
        if tap.load(Ordering::Relaxed) != 0 {
            tap.store(0, Ordering::Release);
        }
    }
}

fn take(tap: &AtomicU64, now: u64, open: bool) -> bool {
    let value = tap.swap(0, Ordering::AcqRel);
    value != 0 && value >> 1 > now && (value & 1 != 0) == open
}

pub(super) fn merge(keys: &mut Vec<KeyState>, now: u64) {
    if !*ENABLED {
        return;
    }
    for (i, tap) in PENDING.iter().enumerate() {
        if tap.load(Ordering::Acquire) == 0 || !take(tap, now, crate::settings::is_open()) {
            continue;
        }
        let vk = VK[i];
        if let Err(pos) = keys.binary_search_by_key(&vk, |k| k.virtual_key) {
            if let Some(key) = host::key_states(std::iter::once(vk)).pop() {
                keys.insert(pos, key);
            }
        }
    }
}

#[test]
fn navigation_edge_reaches_a_single_poll_in_the_same_menu() {
    assert_eq!(index(0x79, false), Some(0));
    assert_eq!(index(0x70, false), Some(5));
    assert_eq!(index(b'Q' as usize, false), None);
    assert!(index(b'Q' as usize, true).is_some());
    assert_eq!(index(b'W' as usize, true), None);
    assert_eq!(index(0x179, true), None);
    let tap = AtomicU64::new(201);
    assert!(take(&tap, 25, true));
    assert!(!take(&tap, 26, true));
    tap.store(201, Ordering::Relaxed);
    assert!(!take(&tap, 25, false));
    tap.store(200, Ordering::Relaxed);
    assert!(!take(&tap, 100, false));
}
