//! Optional per-draw coarse shading for opaque surfaces. This never changes the
//! render-target size, the graphics PSO or the pipeline cache identity. Only
//! the base rate is used, so tier 1 devices need no shading-rate image.
use crate::host::HostList;
use std::sync::atomic::{AtomicU8, AtomicU64, Ordering::Relaxed};
use std::sync::{Once, OnceLock};
use windows::Win32::Graphics::Direct3D12::*;

fn choose(
    desktop: bool,
    tier: D3D12_VARIABLE_SHADING_RATE_TIER,
    setting: &str,
) -> D3D12_SHADING_RATE {
    if !desktop || tier.0 < D3D12_VARIABLE_SHADING_RATE_TIER_1.0 {
        return D3D12_SHADING_RATE_1X1;
    }
    match setting {
        "2x1" => D3D12_SHADING_RATE_2X1,
        "2x2" | "wide" => D3D12_SHADING_RATE_2X2,
        _ => D3D12_SHADING_RATE_1X1,
    }
}

const NAMES: [&str; 4] = ["off", "2x1", "2x2", "wide"];

fn selected() -> &'static AtomicU8 {
    static INITIAL: OnceLock<AtomicU8> = OnceLock::new();
    INITIAL.get_or_init(|| {
        let v = std::env::var("SAMOGON_VRS").unwrap_or_default();
        let initial = if cfg!(windows)
            && std::env::var_os("SAMOGON_MENU").is_some()
            && !crate::host::on_wine()
        {
            NAMES.iter().position(|&n| n == v).unwrap_or(0)
        } else {
            0
        };
        AtomicU8::new(initial as u8)
    })
}

pub fn surface_mode() -> usize {
    selected().load(Relaxed) as usize
}

/// Only the live desktop menu changes this. Do not write to the shell
/// environment or rebuild a PSO. Always retain the hardware gate.
pub fn set_surface_mode(level: usize) {
    if level < NAMES.len()
        && cfg!(windows)
        && std::env::var("SAMOGON_MENU").as_deref() == Ok("1")
        && !crate::host::on_wine()
    {
        selected().store(level as u8, Relaxed);
    }
}

pub(crate) fn extended() -> bool {
    static WIDE: OnceLock<bool> = OnceLock::new();
    // A user can select the wider scope after these PSOs were built.
    // Mark eligible ones now; the actual rate is chosen on every draw.
    *WIDE.get_or_init(|| {
        cfg!(windows)
            && std::env::var_os("SAMOGON_MENU").is_some()
            && (std::env::var("SAMOGON_MENU").as_deref() == Ok("1")
                || std::env::var("SAMOGON_VRS").as_deref() == Ok("wide"))
    })
}

fn configured(level: usize, targets: u8) -> D3D12_SHADING_RATE {
    if level == 0 || (targets != 6 && level != 3) {
        return D3D12_SHADING_RATE_1X1;
    }
    static TIER: OnceLock<D3D12_VARIABLE_SHADING_RATE_TIER> = OnceLock::new();
    let tier = TIER.get_or_init(|| {
        let Some(host) = crate::host::host_if_initialized() else {
            return D3D12_VARIABLE_SHADING_RATE_TIER_NOT_SUPPORTED;
        };
        let mut info = D3D12_FEATURE_DATA_D3D12_OPTIONS6::default();
        // SAFETY: the feature, buffer and its size describe OPTIONS6.
        let result = unsafe {
            host.device.CheckFeatureSupport(
                D3D12_FEATURE_D3D12_OPTIONS6,
                (&raw mut info).cast(),
                size_of_val(&info) as u32,
            )
        };
        if result.is_err() {
            tracing::info!("Samogon VRS: query failed, using 1x1");
            return D3D12_VARIABLE_SHADING_RATE_TIER_NOT_SUPPORTED;
        }
        let name = NAMES[level];
        let rate = choose(true, info.VariableShadingRateTier, name);
        tracing::info!(
            "Samogon VRS: requested={} tier={} base_rate={}",
            name,
            info.VariableShadingRateTier.0,
            rate.0
        );
        info.VariableShadingRateTier
    });
    choose(true, *tier, NAMES[level])
}

fn main_view(viewports: &[D3D12_VIEWPORT]) -> bool {
    let [vp] = viewports else {
        return false;
    };
    vp.TopLeftX == 0.0
        && vp.TopLeftY == 0.0
        && vp.Width >= 640.
        && vp.Height >= 360.
        && (1.3..=2.5).contains(&(vp.Width / vp.Height))
}

/// The current base rate belongs to an open direct list. A list has one
/// recorder at a time; the flag is atomic because HostList is also shared
/// with code that retires completed lists. A new list starts at 1x1.
#[derive(Default)]
pub(crate) struct Recorded(AtomicU8);

impl Recorded {
    #[inline]
    fn change(&self, rate: D3D12_SHADING_RATE) -> bool {
        let coarse = rate.0 as u8;
        if self.0.load(Relaxed) == coarse {
            return false;
        }
        self.0.store(coarse, Relaxed);
        true
    }

    pub(crate) fn reset(&self) {
        self.0.store(D3D12_SHADING_RATE_1X1.0 as u8, Relaxed);
    }
}

static COARSE: AtomicU64 = AtomicU64::new(0);
static CHANGES: AtomicU64 = AtomicU64::new(0);

#[inline]
fn detailed() -> bool {
    static DETAIL: OnceLock<bool> = OnceLock::new();
    *DETAIL.get_or_init(|| std::env::var("LARP_GPU_PROFILE").as_deref() == Ok("deep"))
}

pub(crate) fn report() {
    if detailed() {
        let coarse = COARSE.swap(0, Relaxed);
        let changes = CHANGES.swap(0, Relaxed);
        if coarse != 0 {
            tracing::info!("Samogon VRS: coarse_draws={coarse} rate_changes={changes}");
        }
    }
}

/// Restore full shading before unclassified draws, private graphics
/// passes or lending the list to another implementation.
#[inline]
pub(crate) fn full(list: &HostList) {
    if list.surface_rate.change(D3D12_SHADING_RATE_1X1) {
        // SAFETY: this open list has accepted a coarse rate, hence
        // is a direct list on a tier 1+ device.
        unsafe { list.list7.RSSetShadingRate(D3D12_SHADING_RATE_1X1, None) };
        if detailed() {
            CHANGES.fetch_add(1, Relaxed);
        }
    }
}

/// Called right before *every* title draw, including indirect and mesh.
/// Reuse an identical rate only on this list. Dispatches carry no
/// shading rate; private passes and list resets restore the default.
#[inline]
pub(crate) fn apply(list: &HostList, targets: u8, viewports: &[D3D12_VIEWPORT]) {
    if targets == 0 {
        return full(list);
    }
    let rate = configured(surface_mode(), targets);
    if rate == D3D12_SHADING_RATE_1X1 || !main_view(viewports) {
        return full(list);
    }
    // Auxiliary passes are opt-in and must be at the actual render size.
    // Avoid reflection atlases and layers rendered at the output resolution.
    if targets != 6 {
        let [w, h] = crate::dlss::last_render_extent();
        if viewports[0].Width != w as f32 || viewports[0].Height != h as f32 {
            return full(list);
        }
    }
    static FIRST: [Once; 3] = [const { Once::new() }; 3];
    let index = match targets {
        6 => 0,
        3 => 1,
        2 => 2,
        _ => return full(list),
    };
    FIRST[index].call_once(|| {
        tracing::info!(
            "Samogon VRS: shading opaque surfaces at {}x{} viewport targets={}",
            viewports[0].Width,
            viewports[0].Height,
            targets
        )
    });
    // SAFETY: an open graphics list on a tier 1+ device. No per-primitive
    // combiner or shading-rate image, only the tier 1 base rates.
    let changed = list.surface_rate.change(rate);
    if changed {
        unsafe { list.list7.RSSetShadingRate(rate, None) };
    }
    if detailed() {
        COARSE.fetch_add(1, Relaxed);
        if changed {
            CHANGES.fetch_add(1, Relaxed);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn coarse_requires_support_and_an_explicit_desktop_choice() {
        for tier in [
            D3D12_VARIABLE_SHADING_RATE_TIER_1,
            D3D12_VARIABLE_SHADING_RATE_TIER_2,
        ] {
            assert_eq!(choose(true, tier, "2x1"), D3D12_SHADING_RATE_2X1);
            assert_eq!(choose(true, tier, "2x2"), D3D12_SHADING_RATE_2X2);
            assert_eq!(choose(true, tier, "wide"), D3D12_SHADING_RATE_2X2);
            assert_eq!(choose(false, tier, "wide"), D3D12_SHADING_RATE_1X1);
            for name in ["", "4x4", "off", "automatic"] {
                assert_eq!(choose(true, tier, name), D3D12_SHADING_RATE_1X1);
            }
            assert_eq!(choose(false, tier, "2x2"), D3D12_SHADING_RATE_1X1);
        }
        assert_eq!(
            choose(true, D3D12_VARIABLE_SHADING_RATE_TIER_NOT_SUPPORTED, "2x1"),
            D3D12_SHADING_RATE_1X1
        );
    }
    #[test]
    fn adjacent_draws_reuse_only_their_own_lists_rate() {
        let first = Recorded::default();
        let other = Recorded::default();
        assert!(!first.change(D3D12_SHADING_RATE_1X1));
        assert!(first.change(D3D12_SHADING_RATE_2X2));
        for _ in 0..100 {
            assert!(!first.change(D3D12_SHADING_RATE_2X2));
            assert!(!other.change(D3D12_SHADING_RATE_1X1));
        }
        assert!(other.change(D3D12_SHADING_RATE_2X2));
        assert!(first.change(D3D12_SHADING_RATE_2X1));
        assert!(!first.change(D3D12_SHADING_RATE_2X1));
        assert_eq!(configured(2, 3), D3D12_SHADING_RATE_1X1);
        assert_eq!(configured(1, 2), D3D12_SHADING_RATE_1X1);
        assert_eq!(configured(0, 6), D3D12_SHADING_RATE_1X1);
        assert!(first.change(D3D12_SHADING_RATE_1X1)); // private depth pass
        assert!(!first.change(D3D12_SHADING_RATE_1X1));
        assert!(first.change(D3D12_SHADING_RATE_2X2));
        first.reset(); // list split or reuse
        assert!(!first.change(D3D12_SHADING_RATE_1X1));
        assert!(first.change(D3D12_SHADING_RATE_2X2));
        assert!(other.change(D3D12_SHADING_RATE_1X1));
    }
    #[test]
    fn single_main_view_only() {
        let vp = D3D12_VIEWPORT {
            Width: 1120.,
            Height: 624.,
            ..Default::default()
        };
        assert!(main_view(&[vp]));
        assert!(!main_view(&[vp, vp]));
        assert!(!main_view(&[D3D12_VIEWPORT { TopLeftX: 3., ..vp }]));
        assert!(!main_view(&[D3D12_VIEWPORT {
            Height: 1120.,
            ..vp
        }]));
        assert!(!main_view(&[D3D12_VIEWPORT {
            Width: 384.,
            Height: 216.,
            ..vp
        }]));
        assert!(!main_view(&[]));
    }
}
