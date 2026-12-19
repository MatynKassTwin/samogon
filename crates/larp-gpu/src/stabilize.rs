//! Optional motion-compensated anti-shimmer before spatial ChanceScale.
//! Two render-size RGBA16F surfaces per FidelityFX context. The colour
//! filter only consumes RGB, leaving alpha available for the depth test.
//! A cut, skipped dispatch, unsupported inputs or allocation failure must
//! never require history for the upscaler to produce a frame.

use crate::host::{HostList, transition};
use std::sync::atomic::{AtomicU32, Ordering::Relaxed};
use std::sync::{Mutex, Once, OnceLock};
use windows::Win32::Graphics::Direct3D12::*;
use windows::Win32::Graphics::Dxgi::Common::*;

const SOURCE: &str = concat!(
    include_str!("samogon_hdr.hlsl"),
    "\n",
    include_str!("stabilize.hlsl")
);
const READ: D3D12_RESOURCE_STATES = D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE;
const WRITE: D3D12_RESOURCE_STATES = D3D12_RESOURCE_STATE_UNORDERED_ACCESS;
const FORMAT: DXGI_FORMAT = DXGI_FORMAT_R16G16B16A16_FLOAT;
const SLOT: u32 = 5;
const SLOTS: u32 = 64;

fn chosen() -> &'static AtomicU32 {
    static LEVEL: OnceLock<AtomicU32> = OnceLock::new();
    LEVEL.get_or_init(|| {
        let level = if cfg!(windows)
            && std::env::var_os("SAMOGON_MENU").is_some()
            && !crate::host::on_wine()
        {
            match std::env::var("SAMOGON_STABILITY").as_deref() {
                Ok("gentle") => 1,
                Ok("steady") => 2,
                Ok("clean") => 3,
                _ => 0,
            }
        } else {
            0
        };
        AtomicU32::new(level)
    })
}

const LEVELS: [f32; 4] = [0.0, 0.44, 0.70, 0.44];

// Keep the eight DWORD root signature. The low bit remains the sole
// permission to sample history, even when flash reduction is on.
fn flags(level: usize, valid: bool) -> u32 {
    u32::from(valid) | (u32::from(level == 3) << 1)
}

pub fn stability_mode() -> usize {
    chosen().load(Relaxed) as usize
}

pub fn set_stability_mode(level: usize) {
    if level < LEVELS.len()
        && cfg!(windows)
        && std::env::var("SAMOGON_MENU").as_deref() == Ok("1")
        && !crate::host::on_wine()
    {
        chosen().store(level as u32, Relaxed);
    }
}

fn strength() -> f32 {
    LEVELS[stability_mode()]
}

pub(crate) fn enabled() -> bool {
    strength() > 0.0
}

struct Pass {
    root: ID3D12RootSignature,
    pso: ID3D12PipelineState,
    views: ID3D12DescriptorHeap,
    next: AtomicU32,
}

// SAFETY: immutable D3D12 objects. Each recording gets a separate slot,
// in the same 64-dispatch ring as the spatial filter.
unsafe impl Send for Pass {}
unsafe impl Sync for Pass {}

fn pass(device: &ID3D12Device) -> Option<&'static Pass> {
    static PASS: OnceLock<Option<Pass>> = OnceLock::new();
    PASS.get_or_init(|| match Pass::new(device) {
        Ok(p) => Some(p),
        Err(why) => {
            tracing::warn!(%why, "ChanceScale: temporal pass unavailable, using spatial only");
            None
        }
    })
    .as_ref()
}

pub(crate) fn warm(device: &ID3D12Device) {
    if enabled()
        || (cfg!(windows)
            && std::env::var("SAMOGON_MENU").as_deref() == Ok("1")
            && !crate::host::on_wine())
    {
        // Prepare the pipeline in the existing background warmup. The
        // actual textures are only allocated when the effect is wanted.
        let _ = pass(device);
    }
}

impl Pass {
    fn new(device: &ID3D12Device) -> Result<Self, String> {
        if !crate::sharpen::usable(device, FORMAT) {
            return Err("FP16 texture load/store not supported".into());
        }
        let range = |kind, count, offset| D3D12_DESCRIPTOR_RANGE {
            RangeType: kind,
            NumDescriptors: count,
            BaseShaderRegister: 0,
            RegisterSpace: 0,
            OffsetInDescriptorsFromTableStart: offset,
        };
        let ranges = [
            range(D3D12_DESCRIPTOR_RANGE_TYPE_SRV, 4, 0),
            range(D3D12_DESCRIPTOR_RANGE_TYPE_UAV, 1, 4),
        ];
        let params = [
            crate::host::root_param_constants(0, 8),
            D3D12_ROOT_PARAMETER {
                ParameterType: D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE,
                Anonymous: D3D12_ROOT_PARAMETER_0 {
                    DescriptorTable: D3D12_ROOT_DESCRIPTOR_TABLE {
                        NumDescriptorRanges: ranges.len() as u32,
                        pDescriptorRanges: ranges.as_ptr(),
                    },
                },
                ShaderVisibility: D3D12_SHADER_VISIBILITY_ALL,
            },
        ];
        let desc = D3D12_ROOT_SIGNATURE_DESC {
            NumParameters: params.len() as u32,
            pParameters: params.as_ptr(),
            ..Default::default()
        };
        let code = crate::host::compile(
            SOURCE,
            windows::core::s!("Stabilize"),
            windows::core::s!("cs_5_1"),
        )
        .map_err(|e| format!("shader: {e}"))?;
        // SAFETY: both arrays outlive serialization, the temporary bytecode
        // and borrowed root outlive synchronous pipeline creation.
        unsafe {
            let mut blob = None;
            D3D12SerializeRootSignature(&desc, D3D_ROOT_SIGNATURE_VERSION_1, &mut blob, None)
                .map_err(|e| format!("root: {e}"))?;
            let blob = blob.ok_or("no root signature blob")?;
            let bytes = std::slice::from_raw_parts(
                blob.GetBufferPointer().cast::<u8>(),
                blob.GetBufferSize(),
            );
            let root: ID3D12RootSignature = device
                .CreateRootSignature(0, bytes)
                .map_err(|e| format!("signature: {e}"))?;
            let views = device
                .CreateDescriptorHeap(&D3D12_DESCRIPTOR_HEAP_DESC {
                    Type: D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV,
                    NumDescriptors: SLOT * SLOTS,
                    Flags: D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE,
                    NodeMask: 0,
                })
                .map_err(|e| format!("views: {e}"))?;
            let pso = device
                .CreateComputePipelineState(&D3D12_COMPUTE_PIPELINE_STATE_DESC {
                    pRootSignature: std::mem::transmute_copy(&root),
                    CS: D3D12_SHADER_BYTECODE {
                        pShaderBytecode: code.as_ptr().cast(),
                        BytecodeLength: code.len(),
                    },
                    ..Default::default()
                })
                .map_err(|e| format!("pipeline: {e}"))?;
            Ok(Self {
                root,
                pso,
                views,
                next: AtomicU32::new(0),
            })
        }
    }

    fn dispatch(
        &self,
        device: &ID3D12Device,
        list: &HostList,
        sources: [&ID3D12Resource; 4],
        dest: &ID3D12Resource,
        constants: [u32; 8],
    ) {
        let l = &list.list;
        let slot = (self.next.fetch_add(1, Relaxed) % SLOTS) * SLOT;
        // SAFETY: the title descriptors and private history were checked
        // before entry. Both private surfaces are kept with the list. The
        // write surface returns to READ for the following upscaler dispatch.
        unsafe {
            let step =
                device.GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV);
            let start = self.views.GetCPUDescriptorHandleForHeapStart().ptr;
            let cpu = |at| D3D12_CPU_DESCRIPTOR_HANDLE {
                ptr: start + ((slot + at) * step) as usize,
            };
            for (i, resource) in sources.into_iter().enumerate() {
                let read = D3D12_SHADER_RESOURCE_VIEW_DESC {
                    Format: crate::mvfg::read_format(resource.GetDesc().Format),
                    ViewDimension: D3D12_SRV_DIMENSION_TEXTURE2D,
                    Shader4ComponentMapping: D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING,
                    Anonymous: D3D12_SHADER_RESOURCE_VIEW_DESC_0 {
                        Texture2D: D3D12_TEX2D_SRV {
                            MipLevels: 1,
                            ..Default::default()
                        },
                    },
                };
                device.CreateShaderResourceView(resource, Some(&read), cpu(i as u32));
            }
            let write = D3D12_UNORDERED_ACCESS_VIEW_DESC {
                Format: FORMAT,
                ViewDimension: D3D12_UAV_DIMENSION_TEXTURE2D,
                Anonymous: D3D12_UNORDERED_ACCESS_VIEW_DESC_0 {
                    Texture2D: D3D12_TEX2D_UAV::default(),
                },
            };
            device.CreateUnorderedAccessView(dest, None::<&ID3D12Resource>, Some(&write), cpu(4));
            l.ResourceBarrier(&[transition(dest, READ, WRITE)]);
            l.SetDescriptorHeaps(&[Some(self.views.clone())]);
            l.SetComputeRootSignature(&self.root);
            l.SetPipelineState(&self.pso);
            l.SetComputeRoot32BitConstants(0, 8, constants.as_ptr().cast(), 0);
            let ptr = self.views.GetGPUDescriptorHandleForHeapStart().ptr + u64::from(slot * step);
            l.SetComputeRootDescriptorTable(1, D3D12_GPU_DESCRIPTOR_HANDLE { ptr });
            l.Dispatch(constants[0].div_ceil(8), constants[1].div_ceil(8), 1);
            l.ResourceBarrier(&[transition(dest, WRITE, READ)]);
        }
        list.keep(sources[3]);
        list.keep(dest);
    }
}

fn surface(device: &ID3D12Device, size: [u32; 2]) -> Result<ID3D12Resource, String> {
    let heap = D3D12_HEAP_PROPERTIES {
        Type: D3D12_HEAP_TYPE_DEFAULT,
        ..Default::default()
    };
    let desc = D3D12_RESOURCE_DESC {
        Dimension: D3D12_RESOURCE_DIMENSION_TEXTURE2D,
        Width: size[0].into(),
        Height: size[1],
        DepthOrArraySize: 1,
        MipLevels: 1,
        Format: FORMAT,
        SampleDesc: DXGI_SAMPLE_DESC {
            Count: 1,
            Quality: 0,
        },
        Flags: D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS,
        ..Default::default()
    };
    let mut resource = None;
    // SAFETY: a private plain texture, no shared or placed allocation.
    unsafe {
        device.CreateCommittedResource(
            &heap,
            D3D12_HEAP_FLAG_NONE,
            &desc,
            READ,
            None,
            &mut resource,
        )
    }
    .map_err(|e| format!("FP16 history: {e}"))?;
    let resource = resource.ok_or("no history surface")?;
    crate::hostmem::committed(crate::hostmem::Pool::Sharpen, &heap, &resource);
    Ok(resource)
}

struct Pair {
    size: [u32; 2],
    queue: D3D12_COMMAND_LIST_TYPE,
    tex: [ID3D12Resource; 2],
    dispatch: u64,
    exposure: f32,
}

#[derive(Default)]
pub(crate) struct History {
    pair: Option<Pair>,
    failed: bool,
}

/// Drop old history at the next dispatch after a live switch to off,
/// or a frame whose inputs cannot be used. The recorded lists keep
/// their own references until the GPU has finished with the textures.
pub(crate) fn discard(h: &Mutex<History>) {
    h.lock().unwrap_or_else(|e| e.into_inner()).pair = None;
}

pub(crate) struct Frame {
    pub number: u64,
    pub size: [u32; 2],
    pub scale: [f32; 2],
    pub inverted: bool,
    pub cut: bool,
    pub exposure: f32,
}

fn usable(desc: &D3D12_RESOURCE_DESC, size: [u32; 2]) -> bool {
    desc.Dimension == D3D12_RESOURCE_DIMENSION_TEXTURE2D
        && desc.DepthOrArraySize == 1
        && desc.SampleDesc.Count == 1
        && desc.Width >= u64::from(size[0])
        && desc.Height >= size[1]
        && desc.Flags.0 & D3D12_RESOURCE_FLAG_DENY_SHADER_RESOURCE.0 == 0
}

fn compatible(input: &[D3D12_RESOURCE_DESC; 3], f: &Frame) -> bool {
    let [color, depth, motion] = input;
    !f.size.contains(&0)
        && u64::from(f.size[0]) * u64::from(f.size[1]) <= 1920 * 1080
        && f.scale
            .iter()
            .all(|v| v.is_finite() && *v != 0.0 && v.abs() <= 32768.0)
        && input.iter().all(|d| usable(d, f.size))
        && crate::mvfg::read_format(color.Format) == FORMAT
        && matches!(
            depth.Format,
            DXGI_FORMAT_R32_FLOAT
                | DXGI_FORMAT_R32_TYPELESS
                | DXGI_FORMAT_R16_FLOAT
                | DXGI_FORMAT_R16_UNORM
                | DXGI_FORMAT_R16_TYPELESS
                | DXGI_FORMAT_R32G8X24_TYPELESS
                | DXGI_FORMAT_R24G8_TYPELESS
        )
        && matches!(
            crate::mvfg::read_format(motion.Format),
            DXGI_FORMAT_R16G16_FLOAT
                | DXGI_FORMAT_R32G32_FLOAT
                | DXGI_FORMAT_R16G16_SNORM
                | DXGI_FORMAT_R16G16B16A16_FLOAT
        )
}

fn exposure(v: f32) -> f32 {
    if v == 0.0 { 1.0 } else { v }
}

fn previous(f: &Frame, last: u64, old: f32) -> Option<f32> {
    let ratio = exposure(f.exposure) / exposure(old);
    (last > 0
        && last.checked_add(1) == Some(f.number)
        && !f.cut
        && f.exposure >= 0.0
        && old >= 0.0
        && (0.5..=2.0).contains(&ratio))
    .then_some(ratio)
}

pub(crate) fn record(
    history: &Mutex<History>,
    list: &HostList,
    images: [&ID3D12Resource; 3],
    f: Frame,
) -> Option<ID3D12Resource> {
    let device = &crate::host::host()?.device;
    let pass = pass(device)?;
    // SAFETY: title inputs are live on this list. Keep the two surfaces
    // private to one context and one queue type, even across a resize.
    let desc = images.map(|resource| unsafe { resource.GetDesc() });
    let queue = unsafe { list.list.GetType() };
    if !compatible(&desc, &f)
        || !matches!(
            queue,
            D3D12_COMMAND_LIST_TYPE_DIRECT | D3D12_COMMAND_LIST_TYPE_COMPUTE
        )
    {
        static SAID: Once = Once::new();
        SAID.call_once(|| {
            tracing::info!(formats = ?desc.map(|d| d.Format.0), scale = ?f.scale,
            "ChanceScale: unmatched history inputs, using spatial only")
        });
        return None;
    }
    let mut state = history.lock().unwrap_or_else(|e| e.into_inner());
    if state.failed {
        return None;
    }
    if state
        .pair
        .as_ref()
        .is_none_or(|p| p.size != f.size || p.queue != queue)
    {
        state.pair = None;
        let new =
            || -> Result<_, String> { Ok([surface(device, f.size)?, surface(device, f.size)?]) };
        let tex = match new() {
            Ok(tex) => tex,
            Err(why) => {
                state.failed = true;
                tracing::warn!(%why, "ChanceScale: history disabled for this context");
                return None;
            }
        };
        tracing::info!(size = ?f.size, scale = ?f.scale, strength = strength(), formats = ?desc.map(|d| d.Format.0),
            "ChanceScale: temporal history allocated");
        state.pair = Some(Pair {
            size: f.size,
            queue,
            tex,
            dispatch: 0,
            exposure: 1.0,
        });
    }
    let pair = state.pair.as_mut()?;
    let ratio = previous(&f, pair.dispatch, pair.exposure);
    if ratio.is_some() {
        static ACTIVE: Once = Once::new();
        ACTIVE.call_once(|| tracing::info!("ChanceScale: temporal reprojection active"));
    }
    let level = stability_mode();
    let constants = [
        f.size[0],
        f.size[1],
        f.scale[0].to_bits(),
        f.scale[1].to_bits(),
        LEVELS[level].to_bits(),
        u32::from(f.inverted),
        ratio.unwrap_or(1.0).to_bits(),
        flags(level, ratio.is_some()),
    ];
    let [color, depth, motion] = images;
    pass.dispatch(
        device,
        list,
        [color, depth, motion, &pair.tex[0]],
        &pair.tex[1],
        constants,
    );
    pair.tex.swap(0, 1);
    pair.dispatch = f.number;
    pair.exposure = f.exposure;
    Some(pair.tex[0].clone())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame() -> Frame {
        Frame {
            number: 2,
            size: [960, 544],
            scale: [960., -544.],
            inverted: true,
            cut: false,
            exposure: 1.0,
        }
    }

    #[test]
    fn flash_reduction_does_not_authorize_an_invalid_history() {
        for level in 0..3 {
            assert_eq!(flags(level, false), 0);
            assert_eq!(flags(level, true), 1);
        }
        assert_eq!(flags(3, false), 2);
        assert_eq!(flags(3, true), 3);
        assert_eq!(LEVELS[1], LEVELS[3]);
    }

    #[test]
    fn history_rejects_gaps_cuts_and_invalid_exposure() {
        let mut f = frame();
        assert_eq!(previous(&f, 0, 1.), None);
        assert_eq!(previous(&f, 1, 1.), Some(1.));
        assert_eq!(previous(&f, 1, 0.), Some(1.));
        assert_eq!(previous(&f, 1, 0.75), Some(1. / 0.75));
        assert_eq!(previous(&f, 1, 4.), None);
        assert_eq!(previous(&f, 1, f32::NAN), None);
        assert_eq!(previous(&f, u64::MAX, 1.), None);
        f.number = 5;
        assert_eq!(previous(&f, 1, 1.), None);
        f.cut = true;
        assert_eq!(previous(&f, 4, 1.), None);
    }

    #[test]
    fn inspect_inputs_before_changing_a_list() {
        let mut f = frame();
        let texture = |format| D3D12_RESOURCE_DESC {
            Dimension: D3D12_RESOURCE_DIMENSION_TEXTURE2D,
            Width: 960,
            Height: 544,
            DepthOrArraySize: 1,
            MipLevels: 1,
            Format: format,
            SampleDesc: DXGI_SAMPLE_DESC {
                Count: 1,
                Quality: 0,
            },
            ..Default::default()
        };
        let mut input = [
            texture(FORMAT),
            texture(DXGI_FORMAT_R32_TYPELESS),
            texture(DXGI_FORMAT_R16G16_FLOAT),
        ];
        assert!(compatible(&input, &f));
        f.scale[0] = f32::NAN;
        assert!(!compatible(&input, &f));
        f = frame();
        input[0].Width -= 1;
        assert!(!compatible(&input, &f));
        input[0].Width += 1;
        input[1].Flags = D3D12_RESOURCE_FLAG_DENY_SHADER_RESOURCE;
        assert!(!compatible(&input, &f));
        input[1] = texture(DXGI_FORMAT_D32_FLOAT);
        assert!(!compatible(&input, &f));
        input[1] = texture(DXGI_FORMAT_R32_FLOAT);
        input[2].SampleDesc.Count = 2;
        assert!(!compatible(&input, &f));
    }

    #[test]
    fn temporal_shader_compiles_for_the_engine() {
        assert!(
            crate::host::compile(
                SOURCE,
                windows::core::s!("Stabilize"),
                windows::core::s!("cs_5_1")
            )
            .is_ok()
        );
    }
}
