//! ChanceScale: a counted spatial upscaler (no neural network) as a fourth answer to the title's FidelityFX upscaler
//! ([`crate::dlss::CHANCE`]). The shader is `shaders/chancescale/chancescale_ratio.hlsl` (three compute passes; see its
//! README), the model a flat file ([`Model`]) made by `tools/chancescale/export_model.py` from a ChanceLM model trained
//! on mixed ratios.
//!
//! The model's file: where it is looked for ([`locate`]), and its reading ([`parse`]), which trusts nothing in the
//! file: the header is checked against what the shader can index before any count is used to size anything.
//!
//! The pass ([`record`]) is recorded where the title's upscaler dispatch stands, into the title's output, with a root
//! signature, pipelines and a heap of our own (as [`crate::sharpen`] and [`crate::mvfg`] do); the shader is compiled by
//! `D3DCompile` at the first pass (`crate::host::compile`, cs_5_1). It is spatial: no jitter, no history, one phase.

use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

/// The model file's name, in the `chancescale` folder beside `larp.exe` or in the folder `LARP_CHANCESCALE_PATH` names.
pub const FILE_NAME: &str = "chancescale.csm";

/// The file's first four bytes.
const MAGIC: [u8; 4] = *b"CHSC";
/// Version 1: header, filters, pattern table. Version 2: the same, then the BLAKE3 hash (32 bytes) of everything before.
const VERSION_PLAIN: u32 = 1;
const VERSION_HASHED: u32 = 2;
/// Magic, version, eight counts, two edge lists of four, two float counts.
const HEADER: usize = 4 + 4 + 8 * 4 + 2 * 4 * 4 + 2 * 4;
const HASH: usize = 32;

/// The largest file read: the shipped model is about 6.4 MB, the largest the limits below allow about 20.
const MAX_FILE: u64 = 32 << 20;
/// What the shader supports: scale 2, a 7x7 patch (`Filters[b * 49 + ..]`), the pattern table's key of eight neighbours
/// in five classes each, four phases a key.
const SCALE: u32 = 2;
const PATCH: u32 = 7;
const PHASES: u32 = SCALE * SCALE;
const LUT_KEYS: u64 = 5u64.pow(8);
const MOST_ANGLES: u32 = 64;
const MOST_BUCKETS: u32 = 16;
/// The shader's `StrEdges` and `CohEdges` are `float4`.
const MOST_EDGES: u32 = 4;

/// A model, as the shader takes it: the constants (`Params`) and the two buffers (`Filters`, `Lut`).
#[derive(Debug, Clone, PartialEq)]
pub struct Model {
    pub angles: u32,
    pub strengths: u32,
    pub coherences: u32,
    pub strength_edges: [f32; 4],
    pub coherence_edges: [f32; 4],
    pub strength_edge_count: u32,
    pub coherence_edge_count: u32,
    /// `angles * strengths * coherences * 4` filters of 49 floats.
    pub filters: Vec<f32>,
    /// The pattern table's correction, `LUT_KEYS * 4` floats; empty without one.
    pub lut: Vec<f32>,
    /// The file had a BLAKE3 hash and it matched.
    pub verified: bool,
}

/// Why a file is not a model the shader can run.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ModelError {
    TooLarge(u64),
    TooShort(usize),
    BadMagic,
    BadVersion(u32),
    /// A header field the shader cannot run: its name and value.
    Unsupported(&'static str, u32),
    /// A header field out of its range: its name and value.
    BadCount(&'static str, u32),
    /// The counts need `expected` bytes, the file has `actual`.
    SizeMismatch { expected: u64, actual: u64 },
    BadHash,
    NotFinite(&'static str),
    Io(String),
}

impl std::fmt::Display for ModelError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ModelError::TooLarge(n) => write!(f, "larger than {MAX_FILE} bytes ({n})"),
            ModelError::TooShort(n) => write!(f, "{n} bytes are no header"),
            ModelError::BadMagic => f.write_str("not a ChanceScale model (the first four bytes are not CHSC)"),
            ModelError::BadVersion(v) => write!(f, "version {v} is not one of 1, 2"),
            ModelError::Unsupported(what, v) => write!(f, "{what} {v} is not one the shader runs"),
            ModelError::BadCount(what, v) => write!(f, "{what} {v} is out of range"),
            ModelError::SizeMismatch { expected, actual } => {
                write!(f, "its counts need {expected} bytes, the file has {actual}")
            }
            ModelError::BadHash => f.write_str("the BLAKE3 hash at its end does not match"),
            ModelError::NotFinite(what) => write!(f, "the {what} hold a value that is not finite"),
            ModelError::Io(e) => f.write_str(e),
        }
    }
}

impl std::error::Error for ModelError {}

fn u32_at(bytes: &[u8], at: usize) -> u32 {
    u32::from_le_bytes([bytes[at], bytes[at + 1], bytes[at + 2], bytes[at + 3]])
}

fn f32_at(bytes: &[u8], at: usize) -> f32 {
    f32::from_bits(u32_at(bytes, at))
}

fn floats(bytes: &[u8]) -> Vec<f32> {
    bytes.chunks_exact(4).map(|c| f32::from_le_bytes([c[0], c[1], c[2], c[3]])).collect()
}

/// A model from a file's bytes (`tools/chancescale/export_model.py` says the layout). Everything in the header is
/// checked, and the file's length against what it says, before the floats are copied out.
pub fn parse(bytes: &[u8]) -> Result<Model, ModelError> {
    if bytes.len() < HEADER {
        return Err(ModelError::TooShort(bytes.len()));
    }
    if bytes[..4] != MAGIC {
        return Err(ModelError::BadMagic);
    }
    let version = u32_at(bytes, 4);
    if version != VERSION_PLAIN && version != VERSION_HASHED {
        return Err(ModelError::BadVersion(version));
    }
    let field = |i: usize| u32_at(bytes, 8 + 4 * i);
    let (scale, patch, angles, strengths, coherences) = (field(0), field(1), field(2), field(3), field(4));
    let (strength_edge_count, coherence_edge_count, has_lut) = (field(5), field(6), field(7));
    if scale != SCALE {
        return Err(ModelError::Unsupported("scale", scale));
    }
    if patch != PATCH {
        return Err(ModelError::Unsupported("patch", patch));
    }
    if !(1..=MOST_ANGLES).contains(&angles) {
        return Err(ModelError::BadCount("angles", angles));
    }
    if !(1..=MOST_BUCKETS).contains(&strengths) {
        return Err(ModelError::BadCount("strengths", strengths));
    }
    if !(1..=MOST_BUCKETS).contains(&coherences) {
        return Err(ModelError::BadCount("coherences", coherences));
    }
    // The shader's bucket is the number of edges below the value: it needs a bucket for each count up to the last.
    if strength_edge_count > MOST_EDGES || strength_edge_count >= strengths {
        return Err(ModelError::BadCount("strength edges", strength_edge_count));
    }
    if coherence_edge_count > MOST_EDGES || coherence_edge_count >= coherences {
        return Err(ModelError::BadCount("coherence edges", coherence_edge_count));
    }
    if has_lut > 1 {
        return Err(ModelError::BadCount("has_lut", has_lut));
    }
    let edges = |at: usize| [f32_at(bytes, at), f32_at(bytes, at + 4), f32_at(bytes, at + 8), f32_at(bytes, at + 12)];
    let (strength_edges, coherence_edges) = (edges(40), edges(56));
    if strength_edges.iter().chain(&coherence_edges).any(|e| !e.is_finite()) {
        return Err(ModelError::NotFinite("edges"));
    }
    let (filter_floats, lut_floats) = (u64::from(u32_at(bytes, 72)), u64::from(u32_at(bytes, 76)));
    // At most 64 * 16 * 16 * 4 * 49 floats: no overflow in u64.
    let want_filters = u64::from(angles) * u64::from(strengths) * u64::from(coherences) * u64::from(PHASES) * u64::from(PATCH * PATCH);
    if filter_floats != want_filters {
        return Err(ModelError::BadCount("filter floats", filter_floats as u32));
    }
    let want_lut = if has_lut == 1 { LUT_KEYS * u64::from(PHASES) } else { 0 };
    if lut_floats != want_lut {
        return Err(ModelError::BadCount("lut floats", lut_floats as u32));
    }
    let tail = if version == VERSION_HASHED { HASH as u64 } else { 0 };
    let expected = HEADER as u64 + 4 * (filter_floats + lut_floats) + tail;
    if bytes.len() as u64 != expected {
        return Err(ModelError::SizeMismatch { expected, actual: bytes.len() as u64 });
    }
    let verified = version == VERSION_HASHED;
    if verified {
        let (body, hash) = bytes.split_at(bytes.len() - HASH);
        let mut want = [0u8; HASH];
        want.copy_from_slice(hash);
        if blake3::hash(body) != blake3::Hash::from_bytes(want) {
            return Err(ModelError::BadHash);
        }
    }
    let filters_end = HEADER + 4 * filter_floats as usize;
    let filters = floats(&bytes[HEADER..filters_end]);
    let lut = floats(&bytes[filters_end..filters_end + 4 * lut_floats as usize]);
    if filters.iter().any(|v| !v.is_finite()) {
        return Err(ModelError::NotFinite("filters"));
    }
    if lut.iter().any(|v| !v.is_finite()) {
        return Err(ModelError::NotFinite("pattern table"));
    }
    Ok(Model {
        angles,
        strengths,
        coherences,
        strength_edges,
        coherence_edges,
        strength_edge_count,
        coherence_edge_count,
        filters,
        lut,
        verified,
    })
}

/// All of `reader`, up to `max` bytes; more is an error, not a truncation.
fn read_capped(reader: impl Read, max: u64) -> Result<Vec<u8>, ModelError> {
    let mut bytes = Vec::new();
    reader.take(max + 1).read_to_end(&mut bytes).map_err(|e| ModelError::Io(e.to_string()))?;
    if bytes.len() as u64 > max {
        return Err(ModelError::TooLarge(bytes.len() as u64));
    }
    Ok(bytes)
}

/// Where the model is: `LARP_CHANCESCALE_PATH` (the file, or the folder it is in), else `chancescale\` beside
/// `larp.exe`.
pub fn locate(variable: Option<&str>, exe_dir: Option<&Path>) -> Result<PathBuf, String> {
    match variable.map(str::trim).filter(|p| !p.is_empty()) {
        Some(path) => {
            let path = PathBuf::from(path);
            Ok(if path.is_dir() { path.join(FILE_NAME) } else { path })
        }
        None => exe_dir.map(|d| d.join("chancescale").join(FILE_NAME)).ok_or_else(|| "the executable's folder is not known".to_owned()),
    }
}

/// Reads the model at `path`.
pub fn load(path: &Path) -> Result<Model, ModelError> {
    let file = std::fs::File::open(path).map_err(|e| ModelError::Io(format!("{} ({e})", path.display())))?;
    let size = file.metadata().map_err(|e| ModelError::Io(e.to_string()))?.len();
    if size > MAX_FILE {
        return Err(ModelError::TooLarge(size));
    }
    parse(&read_capped(file, MAX_FILE)?)
}

/// The model of this run and where it came from, or why there is none; read once.
static MODEL: OnceLock<Result<(Model, PathBuf), String>> = OnceLock::new();

fn read_model() -> Result<(Model, PathBuf), String> {
    let exe_dir = std::env::current_exe().ok().and_then(|e| e.parent().map(Path::to_path_buf));
    let path = locate(std::env::var("LARP_CHANCESCALE_PATH").ok().as_deref(), exe_dir.as_deref())?;
    if !path.is_file() {
        return Err(format!(
            "no model at {} (LARP_CHANCESCALE_PATH names it or its folder; else {FILE_NAME} in a chancescale folder beside larp.exe)",
            path.display()
        ));
    }
    match load(&path) {
        Ok(model) => Ok((model, path)),
        Err(e) => Err(format!("{}: {e}", path.display())),
    }
}

/// The model of this run (read at the first call), or why there is none.
pub(crate) fn model() -> Result<&'static Model, &'static str> {
    MODEL.get_or_init(read_model).as_ref().map(|(m, _)| m).map_err(String::as_str)
}

// The pass. `shaders/chancescale/chancescale_ratio.hlsl`: CSBase (cubic upscale of the input in YCbCr), CSGrad (gradient
// products of its luma), CSApply (structure-tensor hash, the 7x7 filter, the pattern table's correction), each over the
// whole output with 16x16 groups. The working buffers are as large as the output (3 floats a pixel each); the model's
// two tables are uploaded once, on the first list that records the pass.

use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering::Relaxed};
use std::sync::{Arc, Mutex};

use windows::Win32::Graphics::Direct3D12::*;
use windows::Win32::Graphics::Dxgi::Common::*;

use crate::host::{HostList, transition};

const SOURCE: &str = include_str!("../../../shaders/chancescale/chancescale_ratio.hlsl");
/// The three passes of the model, then the plain stretch ([`BLIT`]) that stands in for them where they cannot run.
const ENTRIES: [windows::core::PCSTR; 4] = [
    windows::core::s!("CSBase"),
    windows::core::s!("CSGrad"),
    windows::core::s!("CSApply"),
    windows::core::s!("CSBlit"),
];
/// The index of the plain stretch in [`ENTRIES`] (and in `Shared::pipelines`).
const BLIT: usize = 3;
/// `numthreads` of all the entries.
const GROUP: u32 = 16;

/// What the card's time in the pass goes under (`crate::cardzones`).
pub(crate) const CARD_UPSCALING: &str = "layer: ChanceScale upscaling";

/// The ratios (output over input, each axis) ChanceScale runs at: 1.25 to 2.7. The model was trained on mixed ratios
/// of 1.3 to 2.7 only (`tools/chancescale/ratio/NOTES.md`); the lower bound is 1.25 so that the ultra-quality preset
/// (render scale 0.77, ratio 1.2987) is covered. RISK: from 1.25 to 1.3 the filters are used just outside what they
/// were trained on (the notes expect the picture there to stay near plain Lanczos, but it was not measured below 1.3;
/// under about 1.25 the filter should be skipped, and is: [`crate::dlss`] answers with another upscaler there).
/// Outside the range the x2-trained structure of the filters does not hold and the picture is worse than plain
/// Lanczos.
pub const MIN_RATIO: f64 = 1.25;
pub const MAX_RATIO: f64 = 2.7;
/// What a dispatch's ratio may be off the range at either end: the render size is rounded to the title's 16-pixel grid,
/// so a ratio at the edge of the range is a little off it (16 pixels of 640 is 2.5 per cent).
const RATIO_MARGIN: f64 = 0.05;

fn ratio_in_range(ratio: f64, margin: f64) -> bool {
    ratio.is_finite() && (MIN_RATIO - margin..=MAX_RATIO + margin).contains(&ratio)
}

/// Why a render scale (a part of the output's size, as [`crate::dlss::ask_scale`] says) is not one ChanceScale runs at.
pub(crate) fn scale_refused(scale: f64) -> Option<String> {
    let ratio = 1.0 / scale;
    (!ratio_in_range(ratio, 0.0))
        .then(|| format!("render scale {scale:.3} is a ratio of {ratio:.2}, outside {MIN_RATIO} to {MAX_RATIO}"))
}

/// The ratios of a dispatch: output over input, each axis.
fn ratios(render: [u32; 2], upscale: [u32; 2]) -> [f32; 2] {
    [upscale[0] as f32 / render[0] as f32, upscale[1] as f32 / render[1] as f32]
}

/// Whether a dispatch's ratios are the range's, to [`RATIO_MARGIN`] (what [`scale_refused`] asks of the preset, with
/// the grid's rounding allowed). Where they are not, [`record`] copies the input over instead.
fn ratio_fits(ratios: [f32; 2]) -> bool {
    ratios.iter().all(|&r| ratio_in_range(f64::from(r), RATIO_MARGIN))
}

/// The shader's `InMode`: 0 the input is display-referred (what the model was trained on), 1 linear (the shader
/// sRGB-encodes before the filter and decodes after). `LARP_CHANCESCALE_INPUT` (`linear`/`1`, or `display`/`0`) wins.
fn input_mode_for(value: Option<&str>) -> Option<u32> {
    match value.map(str::trim) {
        Some(v) if v.eq_ignore_ascii_case("linear") || v == "1" => Some(1),
        Some(v) if v.eq_ignore_ascii_case("display") || v == "0" => Some(0),
        _ => None,
    }
}

/// The `InMode` for a picture read through a view of `read` (what [`crate::mvfg::read_format`] makes of the input's
/// format): what the shader gets from the view is linear for an sRGB-typed view (the view decodes) and for floats
/// (and for the title's HDR contexts, scene-referred), so it is encoded (1); a UNORM view hands over the stored
/// bytes, which are display-referred, the model's own space (0). A typeless texture is read through its UNORM view
/// ([`crate::mvfg::read_format`]), so it is display-referred as well. Returns the mode and why.
fn input_mode_by_format(read: DXGI_FORMAT, hdr: bool) -> (u32, &'static str) {
    if hdr {
        return (1, "the title's HDR context");
    }
    match read {
        DXGI_FORMAT_R8G8B8A8_UNORM_SRGB | DXGI_FORMAT_B8G8R8A8_UNORM_SRGB | DXGI_FORMAT_BC7_UNORM_SRGB => {
            (1, "an sRGB-typed view, linear until encoded")
        }
        DXGI_FORMAT_R16G16B16A16_FLOAT
        | DXGI_FORMAT_R32G32B32A32_FLOAT
        | DXGI_FORMAT_R11G11B10_FLOAT
        | DXGI_FORMAT_R16G16_FLOAT
        | DXGI_FORMAT_R32G32_FLOAT
        | DXGI_FORMAT_R16_FLOAT
        | DXGI_FORMAT_R32_FLOAT => (1, "a float format, linear"),
        _ => (0, "a UNORM format, display-referred"),
    }
}

/// The mode for a pass: the environment's word, else the format's.
fn input_mode_choice(env: Option<&str>, read: DXGI_FORMAT, hdr: bool) -> (u32, &'static str) {
    match input_mode_for(env) {
        Some(mode) => (mode, "LARP_CHANCESCALE_INPUT"),
        None => input_mode_by_format(read, hdr),
    }
}

fn input_mode(read: DXGI_FORMAT, hdr: bool) -> u32 {
    let (mode, why) = input_mode_choice(std::env::var("LARP_CHANCESCALE_INPUT").ok().as_deref(), read, hdr);
    static SAID: AtomicBool = AtomicBool::new(false);
    if !SAID.swap(true, Relaxed) {
        tracing::info!(
            mode = if mode == 1 { "linear (sRGB-encoded for the filter)" } else { "display-referred" },
            format = read.0,
            "ChanceScale: input mode chosen by {why} (said once)"
        );
    }
    mode
}

/// The shader's `Params` (a `cbuffer`, 96 bytes), as root constants.
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq)]
struct Params {
    out_size: [u32; 2],
    in_size: [u32; 2],
    angles: u32,
    strengths: u32,
    coherences: u32,
    use_lut: u32,
    strength_edges: [f32; 4],
    coherence_edges: [f32; 4],
    strength_edge_count: u32,
    coherence_edge_count: u32,
    in_scale: f32,
    out_scale: f32,
    ratio: [f32; 2],
    in_mode: u32,
    pad: u32,
}

const CONSTANTS: u32 = (size_of::<Params>() / 4) as u32;
const _: () = assert!(size_of::<Params>() == 96);

fn params(model: &Model, render: [u32; 2], upscale: [u32; 2], in_mode: u32) -> Params {
    Params {
        out_size: upscale,
        in_size: render,
        angles: model.angles,
        strengths: model.strengths,
        coherences: model.coherences,
        use_lut: u32::from(!model.lut.is_empty()),
        strength_edges: model.strength_edges,
        coherence_edges: model.coherence_edges,
        strength_edge_count: model.strength_edge_count,
        coherence_edge_count: model.coherence_edge_count,
        // The model works on 0..255 pictures; the input is 0..1.
        in_scale: 255.0,
        out_scale: 1.0 / 255.0,
        ratio: ratios(render, upscale),
        in_mode,
        pad: 0,
    }
}

/// Why the pass was given up for the run (the compiler, the host's objects, the tables): [`crate::dlss`] then answers
/// with another upscaler from the next frame reset.
static GIVEN_UP: OnceLock<String> = OnceLock::new();

fn give_up(why: String) {
    if GIVEN_UP.set(why.clone()).is_ok() {
        tracing::warn!("ChanceScale: given up for the run, another upscaler answers from the next frame reset: {why}");
    }
}

/// Why the pass was given up, if it was.
pub(crate) fn given_up() -> Option<&'static str> {
    GIVEN_UP.get().map(String::as_str)
}

/// The model is read and the pass is not given up: the upscaler can answer in this run (its ratio apart,
/// [`scale_refused`]).
pub(crate) fn ready() -> bool {
    MODEL.get().is_some_and(Result::is_ok) && GIVEN_UP.get().is_none()
}

/// Reads the model (the line to print: what and where) or says why there is none.
pub fn prepare() -> Result<String, String> {
    let (m, path) = MODEL.get_or_init(read_model).as_ref().map_err(Clone::clone)?;
    Ok(format!(
        "ChanceScale: {} ({}x{}x{} buckets, {} filter floats, {} table floats, {}); runs at ratios {MIN_RATIO} to {MAX_RATIO}",
        path.display(),
        m.angles,
        m.strengths,
        m.coherences,
        m.filters.len(),
        m.lut.len(),
        if m.verified { "BLAKE3 verified" } else { "no hash in the file" },
    ))
}

/// Views of one pass in our heap, in the root signature's table: t0 the input, t1 the filters, t2 the pattern table,
/// u0 the base, u1 the gradient products, u2 the output.
const SRVS: u32 = 3;
const SLOT: u32 = 6;
/// Passes' tables in the heap, used as a ring; one pass a frame, a few frames in flight.
const SLOTS: u32 = 64;

/// The root signature, pipelines and heap, made once for the run.
struct Shared {
    root: ID3D12RootSignature,
    pipelines: Vec<ID3D12PipelineState>,
    views: ID3D12DescriptorHeap,
    cpu: usize,
    gpu: u64,
    step: u32,
    next: AtomicU32,
}

/// The model's two tables on the card: StructuredBuffer<float>.
struct Tables {
    filters: ID3D12Resource,
    lut: Option<ID3D12Resource>,
    upload: Mutex<Staging>,
}

/// Where the one-time copy of the tables to the card stands. The copy is made on a list of ours, sent on its own
/// ([`crate::host::Host::run_own`]) and fenced, not recorded on a list of the title's: the title may discard such a
/// list, and a flag set at recording would then say "uploaded" for tables that never were. The passes run only from
/// `Done`, which is set when the fence has been seen to pass; until then the frames get the plain stretch.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Upload {
    /// Not sent yet.
    Idle,
    /// Sent behind this fence value.
    Sent(u64),
    /// The fence passed it: the tables are on the card, in the state the shaders read.
    Done,
}

/// The next state of an upload, given the fence's completed value.
fn upload_step(state: Upload, completed: u64) -> Upload {
    match state {
        Upload::Sent(value) if completed >= value => Upload::Done,
        other => other,
    }
}

/// What the upload holds until it is done with: the list and its allocator, the staging buffers, the fence.
struct Staging {
    state: Upload,
    sent: Option<Sent>,
}

struct Sent {
    fence: ID3D12Fence,
    _allocator: ID3D12CommandAllocator,
    _list: ID3D12GraphicsCommandList,
    _staging: Vec<ID3D12Resource>,
}

/// The base and the gradient products: `3 * width * height` floats each, for the output's size.
struct Work {
    base: ID3D12Resource,
    products: ID3D12Resource,
    size: [u32; 2],
}

struct Gpu {
    shared: Shared,
    tables: Tables,
    work: Mutex<Option<Arc<Work>>>,
}

// SAFETY: D3D12 objects are free-threaded.
unsafe impl Send for Gpu {}
// SAFETY: as above.
unsafe impl Sync for Gpu {}

fn buffer(bytes: u64, state: D3D12_RESOURCE_STATES, flags: D3D12_RESOURCE_FLAGS, what: &str) -> Result<ID3D12Resource, String> {
    let host = crate::host::host().ok_or("no host device")?;
    let heap = D3D12_HEAP_PROPERTIES { Type: D3D12_HEAP_TYPE_DEFAULT, ..Default::default() };
    let desc = D3D12_RESOURCE_DESC {
        Dimension: D3D12_RESOURCE_DIMENSION_BUFFER,
        Width: bytes.max(4),
        Height: 1,
        DepthOrArraySize: 1,
        MipLevels: 1,
        Format: DXGI_FORMAT_UNKNOWN,
        SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
        Layout: D3D12_TEXTURE_LAYOUT_ROW_MAJOR,
        Flags: flags,
        ..Default::default()
    };
    let mut made: Option<ID3D12Resource> = None;
    // SAFETY: plain creation of a buffer.
    unsafe { host.device.CreateCommittedResource(&heap, D3D12_HEAP_FLAG_NONE, &desc, state, None, &mut made) }
        .map_err(|e| format!("{what} ({bytes} bytes) could not be made ({e})"))?;
    let made = made.ok_or_else(|| format!("{what} could not be made"))?;
    // (The sharpening pass's pool: the passes after an upscaler's output, counted together.)
    crate::hostmem::committed(crate::hostmem::Pool::Sharpen, &heap, &made);
    crate::residency::set_resource(&host.device, &made, crate::residency::Priority::Critical);
    Ok(made)
}

impl Shared {
    /// The root signature, the heap and the pipelines of the three passes on `device`.
    fn new(device: &ID3D12Device) -> Result<Shared, String> {
        let range = |kind, at| D3D12_DESCRIPTOR_RANGE {
            RangeType: kind,
            NumDescriptors: 3,
            BaseShaderRegister: 0,
            RegisterSpace: 0,
            OffsetInDescriptorsFromTableStart: at,
        };
        let ranges = [range(D3D12_DESCRIPTOR_RANGE_TYPE_SRV, 0), range(D3D12_DESCRIPTOR_RANGE_TYPE_UAV, SRVS)];
        let params = [
            crate::host::root_param_constants(0, CONSTANTS),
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
            NumStaticSamplers: 0,
            pStaticSamplers: std::ptr::null(),
            Flags: D3D12_ROOT_SIGNATURE_FLAG_NONE,
        };
        let kind = D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV;
        // SAFETY: the description points at the live parameters and ranges; the blob's bytes are used before it is
        // dropped; plain heap creation.
        let (root, views) = unsafe {
            let mut blob: Option<windows::Win32::Graphics::Direct3D::ID3DBlob> = None;
            D3D12SerializeRootSignature(&desc, D3D_ROOT_SIGNATURE_VERSION_1, &mut blob, None)
                .map_err(|e| format!("its root signature ({e})"))?;
            let blob = blob.ok_or("its root signature (no blob)")?;
            let bytes = std::slice::from_raw_parts(blob.GetBufferPointer().cast::<u8>(), blob.GetBufferSize());
            let root: ID3D12RootSignature =
                device.CreateRootSignature(0, bytes).map_err(|e| format!("its root signature ({e})"))?;
            let views: ID3D12DescriptorHeap = device
                .CreateDescriptorHeap(&D3D12_DESCRIPTOR_HEAP_DESC {
                    Type: kind,
                    NumDescriptors: SLOT * SLOTS,
                    Flags: D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE,
                    NodeMask: 0,
                })
                .map_err(|e| format!("its heap ({e})"))?;
            (root, views)
        };
        let started = std::time::Instant::now();
        let mut pipelines = Vec::with_capacity(ENTRIES.len());
        for entry in ENTRIES {
            let name = unsafe { entry.to_string() }.unwrap_or_default();
            let code = crate::host::compile(SOURCE, entry, windows::core::s!("cs_5_1"))
                .map_err(|e| format!("its pass {name} did not compile ({e})"))?;
            // SAFETY: the description points at the live code and root signature through the call.
            let pso = unsafe {
                device.CreateComputePipelineState(&D3D12_COMPUTE_PIPELINE_STATE_DESC {
                    pRootSignature: std::mem::transmute_copy(&root),
                    CS: D3D12_SHADER_BYTECODE { pShaderBytecode: code.as_ptr().cast(), BytecodeLength: code.len() },
                    ..Default::default()
                })
            }
            .map_err(|e| format!("its pass {name}'s pipeline ({e})"))?;
            pipelines.push(pso);
        }
        tracing::info!(ms = started.elapsed().as_millis() as u64, "ChanceScale: {} passes compiled (cs_5_1)", ENTRIES.len());
        // SAFETY: plain queries of a live heap and device.
        Ok(unsafe {
            Shared {
                cpu: views.GetCPUDescriptorHandleForHeapStart().ptr,
                gpu: views.GetGPUDescriptorHandleForHeapStart().ptr,
                step: device.GetDescriptorHandleIncrementSize(kind),
                views,
                root,
                pipelines,
                next: AtomicU32::new(0),
            }
        })
    }
}

impl Gpu {
    fn new(device: &ID3D12Device, model: &Model) -> Result<Gpu, String> {
        let shared = Shared::new(device)?;
        let copy_dest = D3D12_RESOURCE_STATE_COPY_DEST;
        let none = D3D12_RESOURCE_FLAG_NONE;
        let filters = buffer(model.filters.len() as u64 * 4, copy_dest, none, "the filters")?;
        let lut = if model.lut.is_empty() { None } else { Some(buffer(model.lut.len() as u64 * 4, copy_dest, none, "the pattern table")?) };
        Ok(Gpu { shared, tables: Tables { filters, lut, upload: Mutex::new(Staging { state: Upload::Idle, sent: None }) }, work: Mutex::new(None) })
    }

    /// Whether the tables are on the card. The first call sends their copy on a list of ours and returns false; the
    /// calls after it look at the fence, and return true once it has passed (so nothing is lost if the title discards
    /// the list its dispatch was recorded on: the copy does not depend on any list of the title's).
    fn tables_ready(&self, model: &Model) -> Result<bool, String> {
        let mut up = self.tables.upload.lock().unwrap_or_else(|e| e.into_inner());
        match up.state {
            Upload::Done => return Ok(true),
            Upload::Sent(_) => {
                let completed = match &up.sent {
                    // SAFETY: our fence.
                    Some(sent) => unsafe { sent.fence.GetCompletedValue() },
                    None => 0,
                };
                up.state = upload_step(up.state, completed);
                if up.state == Upload::Done {
                    up.sent = None;
                    tracing::info!("ChanceScale: the model's tables are on the card");
                }
                return Ok(up.state == Upload::Done);
            }
            Upload::Idle => {}
        }
        let host = crate::host::host().ok_or("no host device")?;
        let device = &host.device;
        // SAFETY: plain object creation; the list is closed before it is sent and kept until its fence has passed.
        let (allocator, list, fence) = unsafe {
            let allocator: ID3D12CommandAllocator = device
                .CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT)
                .map_err(|e| format!("the tables' copy: its allocator ({e})"))?;
            let list: ID3D12GraphicsCommandList = device
                .CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT, &allocator, None)
                .map_err(|e| format!("the tables' copy: its list ({e})"))?;
            let fence: ID3D12Fence = device
                .CreateFence(0, D3D12_FENCE_FLAG_NONE)
                .map_err(|e| format!("the tables' copy: its fence ({e})"))?;
            (allocator, list, fence)
        };
        let mut moved = Vec::new();
        let mut staging = Vec::new();
        let tables = [(Some(&self.tables.filters), &model.filters), (self.tables.lut.as_ref(), &model.lut)];
        for (to, data) in tables {
            let Some(to) = to else { continue };
            let bytes = data.len() * 4;
            let (from, at) = host
                .upload_buffer(crate::hostmem::Pool::Sharpen, bytes as u64)
                .ok_or("no upload memory for the tables")?;
            // SAFETY: an upload buffer of `bytes` bytes, mapped; the floats are plain data.
            unsafe { std::ptr::copy_nonoverlapping(data.as_ptr().cast::<u8>(), at, bytes) };
            // SAFETY: an open list, our buffer and the staging buffer, which `Sent` holds until the fence passes.
            unsafe { list.CopyBufferRegion(to, 0, &from, 0, bytes as u64) };
            moved.push(transition(to, D3D12_RESOURCE_STATE_COPY_DEST, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE));
            staging.push(from);
        }
        // SAFETY: an open list; the barriers name our buffers; closed before it is sent.
        unsafe {
            list.ResourceBarrier(&moved);
            list.Close().map_err(|e| format!("the tables' copy: closing ({e})"))?;
        }
        host.run_own(&list, &fence, 1).map_err(|e| format!("the tables' copy was not sent ({e})"))?;
        tracing::info!(
            filters = model.filters.len(),
            table = model.lut.len(),
            "ChanceScale: the model's tables sent to the card on a list of our own; the plain stretch answers until it has run"
        );
        up.state = Upload::Sent(1);
        up.sent = Some(Sent { fence, _allocator: allocator, _list: list, _staging: staging });
        Ok(false)
    }

    /// The working buffers for an output of `size`: the ones there are, else new (the old go when the lists that use
    /// them have run).
    fn work(&self, size: [u32; 2]) -> Result<Arc<Work>, String> {
        let mut slot = self.work.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(w) = slot.as_ref().filter(|w| w.size == size) {
            return Ok(w.clone());
        }
        let bytes = u64::from(size[0]) * u64::from(size[1]) * 3 * 4;
        let state = D3D12_RESOURCE_STATE_UNORDERED_ACCESS;
        let uav = D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
        let made = Arc::new(Work {
            base: buffer(bytes, state, uav, "the base picture")?,
            products: buffer(bytes, state, uav, "the gradient products")?,
            size,
        });
        tracing::info!(
            output = format_args!("{}x{}", size[0], size[1]),
            mib = (2 * bytes) >> 20,
            "ChanceScale: working buffers made for the output's size"
        );
        *slot = Some(made.clone());
        Ok(made)
    }
}

fn gpu(device: &ID3D12Device, model: &Model) -> Result<&'static Gpu, String> {
    static GPU: OnceLock<Result<Gpu, String>> = OnceLock::new();
    GPU.get_or_init(|| Gpu::new(device, model).inspect_err(|why| give_up(why.clone()))).as_ref().map_err(Clone::clone)
}

/// Passes recorded since the last report; the sizes and format of the last (for the log line at a change).
static PASSES: AtomicU64 = AtomicU64::new(0);
static LAST: Mutex<Option<([u32; 2], [u32; 2], i32)>> = Mutex::new(None);

/// A pass recorded nothing: said when the reason is not the last said (the title asks every frame).
pub(crate) fn failed(why: &str) {
    static SAID: Mutex<Option<String>> = Mutex::new(None);
    let mut said = SAID.lock().unwrap_or_else(|e| e.into_inner());
    if said.as_deref() != Some(why) {
        tracing::warn!("ChanceScale: a dispatch recorded nothing, the output keeps what it had: {why}");
        *said = Some(why.to_owned());
    }
}

/// A dispatch got the plain stretch of the input, not the model's passes: said when the reason is not the last said.
fn stretched(why: &str) {
    static SAID: Mutex<Option<String>> = Mutex::new(None);
    STRETCHED.fetch_add(1, Relaxed);
    let mut said = SAID.lock().unwrap_or_else(|e| e.into_inner());
    if said.as_deref() != Some(why) {
        tracing::warn!("ChanceScale: a dispatch got a plain stretch of the input instead of the model's passes: {why}");
        *said = Some(why.to_owned());
    }
}

/// Dispatches that got the plain stretch ([`stretched`]).
static STRETCHED: AtomicU64 = AtomicU64::new(0);

/// Records the three passes into `list`: `color` (the title's input, `render` of it in use) upscaled to the `upscale`-sized
/// `output`, which stands in the layout of unordered access ([`crate::dlss::output_resource`]). Err: why nothing was
/// recorded (the output keeps what it had); what cannot mend itself has given the pass up ([`give_up`]) as well.
pub(crate) fn record(
    list: &HostList,
    color: &ID3D12Resource,
    output: &ID3D12Resource,
    render: [u32; 2],
    upscale: [u32; 2],
    hdr: bool,
) -> Result<(), String> {
    let _zone = larp_tracy::zone!("upscaler: ChanceScale");
    if let Some(why) = given_up() {
        return Err(why.to_owned());
    }
    let model = model().map_err(str::to_owned)?;
    if render.contains(&0) || upscale.contains(&0) {
        return Err(format!("a size of 0 (render {}x{}, output {}x{})", render[0], render[1], upscale[0], upscale[1]));
    }
    let ratios = ratios(render, upscale);
    // SAFETY: live resources.
    let (cdesc, odesc) = unsafe { (color.GetDesc(), output.GetDesc()) };
    if cdesc.Dimension != D3D12_RESOURCE_DIMENSION_TEXTURE2D
        || odesc.Dimension != D3D12_RESOURCE_DIMENSION_TEXTURE2D
        || cdesc.Width < u64::from(render[0])
        || cdesc.Height < render[1]
        || odesc.Width < u64::from(upscale[0])
        || odesc.Height < upscale[1]
    {
        return Err(format!(
            "the textures do not hold the sizes asked (input {}x{} for {}x{}, output {}x{} for {}x{})",
            cdesc.Width, cdesc.Height, render[0], render[1], odesc.Width, odesc.Height, upscale[0], upscale[1]
        ));
    }
    if odesc.Flags.0 & D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS.0 == 0 {
        return Err("the output allows no unordered access".to_owned());
    }
    let host = crate::host::host().ok_or("no host device")?;
    let device = &host.device;
    let write = crate::mvfg::write_format(odesc.Format);
    if !crate::sharpen::usable(device, write) {
        let why = format!("the output's format {} cannot be stored by shaders on this host", odesc.Format.0);
        give_up(why.clone());
        return Err(why);
    }
    let gpu = gpu(device, model)?;
    // Where the model cannot run (the ratio is out of its range, or its tables are not on the card yet) the output is
    // given a plain stretch of the input, not left with what an earlier frame put there.
    let stretch = if !ratio_fits(ratios) {
        Some(format!(
            "ratio {:.3} x {:.3} (render {}x{} to {}x{}) is outside {MIN_RATIO} to {MAX_RATIO}",
            ratios[0], ratios[1], render[0], render[1], upscale[0], upscale[1]
        ))
    } else if !gpu.tables_ready(model).inspect_err(|why| give_up(why.clone()))? {
        Some("the model's tables are not on the card yet".to_owned())
    } else {
        None
    };
    let work = match stretch {
        Some(_) => None,
        None => Some(gpu.work(upscale).inspect_err(|why| give_up(why.clone()))?),
    };
    if let Some(why) = &stretch {
        stretched(why);
    }
    let mode = if stretch.is_some() { 0 } else { input_mode(crate::mvfg::read_format(cdesc.Format), hdr) };

    let first = LAST.lock().unwrap_or_else(|e| e.into_inner()).replace((render, upscale, odesc.Format.0));
    if first != Some((render, upscale, odesc.Format.0)) {
        tracing::info!(
            render = format_args!("{}x{}", render[0], render[1]),
            output = format_args!("{}x{}", upscale[0], upscale[1]),
            ratio = format_args!("{:.3} x {:.3}", ratios[0], ratios[1]),
            input_format = cdesc.Format.0,
            output_format = odesc.Format.0,
            input_mode = if mode == 1 { "linear" } else { "display-referred" },
            stretch_only = stretch.is_some(),
            "ChanceScale: pass recorded for these sizes"
        );
        if hdr {
            static SAID: AtomicBool = AtomicBool::new(false);
            if !SAID.swap(true, Relaxed) {
                tracing::warn!(
                    "ChanceScale: the title's context is HDR (scene-referred linear input); the model was trained on \
                     display-referred pictures, so highlights above 1.0 are clipped and the quality is not verified"
                );
            }
        }
    }

    let constants = params(model, render, upscale, mode);
    let shared = &gpu.shared;
    let slot = shared.next.fetch_add(1, Relaxed) % SLOTS * SLOT;
    let cpu = |at: u32| D3D12_CPU_DESCRIPTOR_HANDLE { ptr: shared.cpu + ((slot + at) * shared.step) as usize };
    let structured = |n: usize| D3D12_SHADER_RESOURCE_VIEW_DESC {
        Format: DXGI_FORMAT_UNKNOWN,
        ViewDimension: D3D12_SRV_DIMENSION_BUFFER,
        Shader4ComponentMapping: D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING,
        Anonymous: D3D12_SHADER_RESOURCE_VIEW_DESC_0 {
            Buffer: D3D12_BUFFER_SRV {
                FirstElement: 0,
                NumElements: n as u32,
                StructureByteStride: 4,
                Flags: D3D12_BUFFER_SRV_FLAG_NONE,
            },
        },
    };
    let floats = |n: u32| D3D12_UNORDERED_ACCESS_VIEW_DESC {
        Format: DXGI_FORMAT_UNKNOWN,
        ViewDimension: D3D12_UAV_DIMENSION_BUFFER,
        Anonymous: D3D12_UNORDERED_ACCESS_VIEW_DESC_0 {
            Buffer: D3D12_BUFFER_UAV {
                FirstElement: 0,
                NumElements: n,
                StructureByteStride: 4,
                CounterOffsetInBytes: 0,
                Flags: D3D12_BUFFER_UAV_FLAG_NONE,
            },
        },
    };
    let read = D3D12_SHADER_RESOURCE_VIEW_DESC {
        Format: crate::mvfg::read_format(cdesc.Format),
        ViewDimension: D3D12_SRV_DIMENSION_TEXTURE2D,
        Shader4ComponentMapping: D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING,
        Anonymous: D3D12_SHADER_RESOURCE_VIEW_DESC_0 {
            Texture2D: D3D12_TEX2D_SRV { MostDetailedMip: 0, MipLevels: 1, ..Default::default() },
        },
    };
    let store = D3D12_UNORDERED_ACCESS_VIEW_DESC {
        Format: write,
        ViewDimension: D3D12_UAV_DIMENSION_TEXTURE2D,
        Anonymous: D3D12_UNORDERED_ACCESS_VIEW_DESC_0 { Texture2D: D3D12_TEX2D_UAV { MipSlice: 0, PlaneSlice: 0 } },
    };
    let elements = upscale[0] * upscale[1] * 3;
    // Without a pattern table the shader reads none; the slot still holds a valid view.
    let lut = gpu.tables.lut.as_ref().unwrap_or(&gpu.tables.filters);
    let lut_len = if model.lut.is_empty() { model.filters.len() } else { model.lut.len() };
    let all_uav = D3D12_RESOURCE_BARRIER {
        Type: D3D12_RESOURCE_BARRIER_TYPE_UAV,
        Flags: D3D12_RESOURCE_BARRIER_FLAG_NONE,
        Anonymous: D3D12_RESOURCE_BARRIER_0 {
            UAV: std::mem::ManuallyDrop::new(D3D12_RESOURCE_UAV_BARRIER { pResource: std::mem::ManuallyDrop::new(None) }),
        },
    };
    let l = &list.list;
    // SAFETY: an open list; slots of our heap; our buffers, kept by the list until it has run; the title's input and
    // output, live through the call and in the layouts the title hands its upscaler (`crate::dlss` `input`, `output`);
    // our heap, root signature and pipelines, live as long as the process; constants of the root signature's count.
    unsafe {
        device.CreateShaderResourceView(color, Some(&read), cpu(0));
        if let Some(work) = &work {
            device.CreateShaderResourceView(&gpu.tables.filters, Some(&structured(model.filters.len())), cpu(1));
            device.CreateShaderResourceView(lut, Some(&structured(lut_len)), cpu(2));
            device.CreateUnorderedAccessView(&work.base, None::<&ID3D12Resource>, Some(&floats(elements)), cpu(3));
            device.CreateUnorderedAccessView(&work.products, None::<&ID3D12Resource>, Some(&floats(elements)), cpu(4));
        } else {
            // The stretch reads only the input and writes only the output: null views for the rest.
            device.CreateShaderResourceView(None::<&ID3D12Resource>, Some(&structured(1)), cpu(1));
            device.CreateShaderResourceView(None::<&ID3D12Resource>, Some(&structured(1)), cpu(2));
            device.CreateUnorderedAccessView(None::<&ID3D12Resource>, None::<&ID3D12Resource>, Some(&floats(1)), cpu(3));
            device.CreateUnorderedAccessView(None::<&ID3D12Resource>, None::<&ID3D12Resource>, Some(&floats(1)), cpu(4));
        }
        device.CreateUnorderedAccessView(output, None::<&ID3D12Resource>, Some(&store), cpu(5));
        l.SetDescriptorHeaps(&[Some(shared.views.clone())]);
        l.SetComputeRootSignature(&shared.root);
        l.SetComputeRoot32BitConstants(0, CONSTANTS, (&raw const constants).cast(), 0);
        l.SetComputeRootDescriptorTable(1, D3D12_GPU_DESCRIPTOR_HANDLE { ptr: shared.gpu + u64::from(slot * shared.step) });
        // (The last frame's reads of the working buffers are done before this frame writes them.)
        l.ResourceBarrier(std::slice::from_ref(&all_uav));
        let passes = if work.is_some() { &shared.pipelines[..BLIT] } else { &shared.pipelines[BLIT..] };
        for pipeline in passes {
            l.SetPipelineState(pipeline);
            l.Dispatch(upscale[0].div_ceil(GROUP), upscale[1].div_ceil(GROUP), 1);
            l.ResourceBarrier(std::slice::from_ref(&all_uav));
        }
    }
    if let Some(work) = &work {
        list.keep(&work.base);
        list.keep(&work.products);
        list.keep(&gpu.tables.filters);
        if let Some(lut) = &gpu.tables.lut {
            list.keep(lut);
        }
    }
    PASSES.fetch_add(1, Relaxed);
    Ok(())
}

/// The report's line (diagnostics builds).
#[cfg(feature = "diagnostics")]
pub(crate) fn report(frames: f64) {
    if !ready() && given_up().is_none() {
        return;
    }
    tracing::debug!(
        "  ChanceScale per frame: {:.2} passes (GPU time: the card zone \"{CARD_UPSCALING}\"){}",
        PASSES.swap(0, Relaxed) as f64 / frames,
        given_up().map_or(String::new(), |why| format!("; given up: {why}")),
    );
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A model's bytes with `angles` x `strengths` x `coherences` buckets, the pattern table or not, as version
    /// `version` (hashed at the end for 2).
    fn bytes(version: u32, [angles, strengths, coherences]: [u32; 3], lut: bool) -> Vec<u8> {
        let filters = angles * strengths * coherences * PHASES * PATCH * PATCH;
        let lut_floats = if lut { LUT_KEYS as u32 * PHASES } else { 0 };
        let mut out = Vec::new();
        out.extend_from_slice(&MAGIC);
        for v in [version, SCALE, PATCH, angles, strengths, coherences, 2, 2, u32::from(lut)] {
            out.extend_from_slice(&v.to_le_bytes());
        }
        for e in [1.25f32, 4.5, 0.0, 0.0, 0.25, 0.5, 0.0, 0.0] {
            out.extend_from_slice(&e.to_le_bytes());
        }
        out.extend_from_slice(&filters.to_le_bytes());
        out.extend_from_slice(&lut_floats.to_le_bytes());
        for i in 0..filters + lut_floats {
            out.extend_from_slice(&(i as f32 * 0.001).to_le_bytes());
        }
        if version == VERSION_HASHED {
            let hash = blake3::hash(&out);
            out.extend_from_slice(hash.as_bytes());
        }
        out
    }

    fn set(bytes: &mut [u8], at: usize, value: u32) {
        bytes[at..at + 4].copy_from_slice(&value.to_le_bytes());
    }

    #[test]
    fn a_plain_model_parses() {
        let m = parse(&bytes(1, [1, 3, 3], false)).unwrap();
        assert_eq!((m.angles, m.strengths, m.coherences), (1, 3, 3));
        assert_eq!(m.filters.len(), 9 * 4 * 49);
        assert!(m.lut.is_empty());
        assert!(!m.verified);
        assert_eq!(m.strength_edges, [1.25, 4.5, 0.0, 0.0]);
        assert_eq!((m.strength_edge_count, m.coherence_edge_count), (2, 2));
        assert_eq!(m.filters[3], 0.003);
    }

    #[test]
    fn a_hashed_model_with_a_pattern_table_parses_and_is_verified() {
        let m = parse(&bytes(2, [1, 3, 3], true)).unwrap();
        assert_eq!(m.lut.len(), 1_562_500);
        assert!(m.verified);
        assert_eq!(m.lut[1], (9 * 4 * 49 + 1) as f32 * 0.001);
    }

    #[test]
    fn a_hash_that_does_not_match_is_refused() {
        let mut b = bytes(2, [1, 3, 3], false);
        let at = HEADER + 10;
        b[at] ^= 1;
        assert_eq!(parse(&b), Err(ModelError::BadHash));
        let mut b = bytes(2, [1, 3, 3], false);
        let last = b.len() - 1;
        b[last] ^= 1;
        assert_eq!(parse(&b), Err(ModelError::BadHash));
    }

    #[test]
    fn every_truncation_is_refused() {
        for version in [1, 2] {
            let b = bytes(version, [1, 3, 3], false);
            for len in 0..b.len() {
                assert!(parse(&b[..len]).is_err(), "version {version}, {len} of {} bytes", b.len());
            }
        }
        assert!(parse(&[]).is_err());
    }

    #[test]
    fn trailing_bytes_are_refused() {
        let mut b = bytes(1, [1, 3, 3], false);
        b.push(0);
        assert!(matches!(parse(&b), Err(ModelError::SizeMismatch { .. })));
    }

    #[test]
    fn a_wrong_magic_or_version_is_refused() {
        let mut b = bytes(1, [1, 3, 3], false);
        b[0] = b'X';
        assert_eq!(parse(&b), Err(ModelError::BadMagic));
        for v in [0, 3, u32::MAX] {
            let mut b = bytes(1, [1, 3, 3], false);
            set(&mut b, 4, v);
            assert_eq!(parse(&b), Err(ModelError::BadVersion(v)));
        }
    }

    #[test]
    fn counts_the_shader_cannot_index_are_refused() {
        // Field offsets: scale 8, patch 12, angles 16, strengths 20, coherences 24, edge counts 28 and 32, has_lut 36.
        let cases: [(usize, u32); 14] = [
            (8, 3),
            (8, 1),
            (12, 5),
            (12, 9),
            (16, 0),
            (16, 65),
            (20, 0),
            (20, 17),
            (24, 0),
            (28, 5),
            (28, 3), // as many edges as buckets: the shader's bucket would be one past
            (32, 3),
            (36, 2),
            (16, u32::MAX),
        ];
        for (at, value) in cases {
            let mut b = bytes(1, [1, 3, 3], false);
            set(&mut b, at, value);
            assert!(parse(&b).is_err(), "field at {at} = {value}");
        }
    }

    #[test]
    fn float_counts_that_do_not_match_the_header_are_refused_without_allocating() {
        for (at, value) in [(72, 0), (72, 1), (72, u32::MAX), (76, 4), (76, u32::MAX)] {
            let mut b = bytes(1, [1, 3, 3], false);
            set(&mut b, at, value);
            assert!(matches!(parse(&b), Err(ModelError::BadCount(..))), "field at {at} = {value}");
        }
        // A pattern table claimed and not there, and one there and not claimed.
        let mut b = bytes(1, [1, 3, 3], false);
        set(&mut b, 36, 1);
        assert!(parse(&b).is_err());
        // Counts at their limits, a file of the header only: a size error, not an allocation.
        let mut huge = bytes(1, [1, 3, 3], false);
        huge.truncate(HEADER);
        for (i, v) in [(2, 64u32), (3, 16), (4, 16)] {
            set(&mut huge, 8 + 4 * i, v);
        }
        set(&mut huge, 72, 64 * 16 * 16 * 4 * 49);
        assert!(matches!(parse(&huge), Err(ModelError::SizeMismatch { .. })));
    }

    #[test]
    fn values_that_are_not_finite_are_refused() {
        let mut b = bytes(1, [1, 3, 3], false);
        b[HEADER..HEADER + 4].copy_from_slice(&f32::NAN.to_le_bytes());
        assert_eq!(parse(&b), Err(ModelError::NotFinite("filters")));
        let mut b = bytes(1, [1, 3, 3], false);
        b[40..44].copy_from_slice(&f32::INFINITY.to_le_bytes());
        assert_eq!(parse(&b), Err(ModelError::NotFinite("edges")));
        let mut b = bytes(1, [1, 3, 3], true);
        let last = b.len() - 4;
        b[last..].copy_from_slice(&f32::NEG_INFINITY.to_le_bytes());
        assert_eq!(parse(&b), Err(ModelError::NotFinite("pattern table")));
    }

    #[test]
    fn a_file_past_the_limit_is_refused_not_truncated() {
        assert_eq!(read_capped(&[1u8, 2, 3][..], 3).unwrap(), [1, 2, 3]);
        assert_eq!(read_capped(&[1u8, 2, 3, 4][..], 3), Err(ModelError::TooLarge(4)));
        assert_eq!(read_capped(std::io::repeat(7).take(1 << 20), 100), Err(ModelError::TooLarge(101)));
    }

    #[test]
    fn the_model_is_found_by_the_variable_or_beside_the_executable() {
        let exe = Path::new("C:/game");
        assert_eq!(locate(None, Some(exe)).unwrap(), exe.join("chancescale").join(FILE_NAME));
        assert_eq!(locate(Some("  "), Some(exe)).unwrap(), exe.join("chancescale").join(FILE_NAME));
        assert_eq!(locate(Some("X:/no/such/model.csm"), Some(exe)).unwrap(), PathBuf::from("X:/no/such/model.csm"));
        // An existing folder gets the file's name.
        let dir = std::env::temp_dir();
        assert_eq!(locate(Some(dir.to_str().unwrap()), None).unwrap(), dir.join(FILE_NAME));
        assert!(locate(None, None).is_err());
    }

    #[test]
    fn a_file_on_disk_loads() {
        let path = std::env::temp_dir().join(format!("larp-chancescale-test-{}.csm", std::process::id()));
        std::fs::write(&path, bytes(2, [2, 3, 3], false)).unwrap();
        let loaded = load(&path);
        std::fs::remove_file(&path).unwrap();
        let m = loaded.unwrap();
        assert_eq!((m.angles, m.filters.len(), m.verified), (2, 2 * 9 * 4 * 49, true));
        assert!(matches!(load(&path), Err(ModelError::Io(_))));
    }

    fn model() -> Model {
        parse(&bytes(2, [1, 3, 3], true)).unwrap()
    }

    #[test]
    fn the_constants_are_the_shaders_cbuffer_in_size_and_order() {
        use std::mem::offset_of;
        assert_eq!(size_of::<Params>(), 96);
        assert_eq!(CONSTANTS, 24);
        // The offsets the cbuffer's packing gives these fields (`Params` in the shader).
        let at = [
            (offset_of!(Params, out_size), 0, "OutW"),
            (offset_of!(Params, in_size), 8, "InW"),
            (offset_of!(Params, angles), 16, "NA"),
            (offset_of!(Params, use_lut), 28, "UseLut"),
            (offset_of!(Params, strength_edges), 32, "StrEdges"),
            (offset_of!(Params, coherence_edges), 48, "CohEdges"),
            (offset_of!(Params, strength_edge_count), 64, "NSE"),
            (offset_of!(Params, coherence_edge_count), 68, "NCE"),
            (offset_of!(Params, in_scale), 72, "InScale"),
            (offset_of!(Params, out_scale), 76, "OutScale"),
            (offset_of!(Params, ratio), 80, "RatioX"),
            (offset_of!(Params, in_mode), 88, "InMode"),
            (offset_of!(Params, pad), 92, "Pad0"),
        ];
        let block = &SOURCE[SOURCE.find("cbuffer Params").unwrap()..];
        let block = &block[..block.find("};").unwrap()];
        let mut last = 0;
        for (offset, want, name) in at {
            assert_eq!(offset, want, "{name}");
            let found = block.find(&format!("{name};")).unwrap_or_else(|| panic!("{name} is not in the shader's cbuffer"));
            assert!(found >= last, "{name} is out of order in the shader's cbuffer");
            last = found;
        }
        for entry in ["CSBase", "CSGrad", "CSApply"] {
            assert!(SOURCE.contains(&format!("void {entry}(")), "{entry}");
        }
    }

    /// The compiler the pass uses at run time (`crate::host::compile`, `D3DCompile`), on the shader as embedded.
    #[test]
    fn the_shader_compiles_for_all_entries_at_cs_5_1() {
        for entry in ENTRIES {
            let code = crate::host::compile(SOURCE, entry, windows::core::s!("cs_5_1"));
            let name = unsafe { entry.to_string() }.unwrap();
            let code = code.unwrap_or_else(|e| panic!("{name}: {e}"));
            assert!(code.len() > 1000 && &code[..4] == b"DXBC", "{name}: {} bytes", code.len());
        }
    }

    /// The root signature and the three pipelines on a real device (the machine's adapter; skipped with none): the
    /// shader's registers fit the root signature's table.
    #[test]
    fn the_root_signature_and_the_pipelines_are_made_on_a_device() {
        let mut device: Option<ID3D12Device> = None;
        // SAFETY: plain device creation on the default adapter.
        if unsafe { D3D12CreateDevice(None::<&windows::core::IUnknown>, windows::Win32::Graphics::Direct3D::D3D_FEATURE_LEVEL_11_0, &mut device) }.is_err() {
            eprintln!("no D3D12 device: skipped");
            return;
        }
        let shared = Shared::new(&device.unwrap()).unwrap_or_else(|e| panic!("{e}"));
        assert_eq!(shared.pipelines.len(), ENTRIES.len());
        assert_eq!(BLIT, ENTRIES.len() - 1);
    }

    #[test]
    fn the_constants_hold_the_ratios_the_model_and_the_scale_of_the_pictures() {
        let p = params(&model(), [640, 368], [1280, 720], 0);
        assert_eq!((p.out_size, p.in_size), ([1280, 720], [640, 368]));
        assert_eq!(p.ratio, [2.0, 720.0 / 368.0]);
        assert_eq!((p.angles, p.strengths, p.coherences, p.use_lut), (1, 3, 3, 1));
        assert_eq!((p.strength_edge_count, p.coherence_edge_count), (2, 2));
        assert_eq!((p.in_scale, p.out_scale, p.in_mode), (255.0, 1.0 / 255.0, 0));
        let plain = parse(&bytes(1, [1, 3, 3], false)).unwrap();
        assert_eq!(params(&plain, [848, 480], [1280, 720], 1).use_lut, 0);
        assert_eq!(params(&plain, [848, 480], [1280, 720], 1).in_mode, 1);
    }

    #[test]
    fn the_ratios_chancescale_runs_at_are_1_25_to_2_7() {
        // The render scales of the F10 menu (`upscaler_mode`): ultra quality (0.77, ratio 1.2987) is in since the
        // lower bound is 1.25.
        for (scale, ok) in [(1.0, false), (0.77, true), (2.0 / 3.0, true), (0.58, true), (0.5, true), (1.0 / 3.0, false)] {
            assert_eq!(scale_refused(scale).is_none(), ok, "scale {scale}");
        }
        assert!(scale_refused(0.0).is_some() && scale_refused(f64::NAN).is_some() && scale_refused(-1.0).is_some());
        assert!(scale_refused(1.0 / 1.25).is_none() && scale_refused(1.0 / 2.7).is_none());
        assert!(scale_refused(1.0 / 1.2).is_some() && scale_refused(1.0 / 2.8).is_some());
        // A dispatch may be a little off, to the title's grid (16 pixels of 640 is 2.5 per cent).
        assert!(ratio_fits(ratios([640, 368], [1280, 720])));
        assert!(ratio_fits(ratios([1152, 640], [1920, 1080])));
        assert!(ratio_fits(ratios([1472, 832], [1920, 1080]))); // ultra quality, rounded to the grid: 1.304 x 1.298
        assert!(ratio_fits([1.21, 2.74]));
        assert!(
            !ratio_fits([1.0, 1.0])
                && !ratio_fits([2.0, 3.0])
                && !ratio_fits([1.19, 2.0])
                && !ratio_fits([2.0, 2.76])
                && !ratio_fits([f32::NAN, 2.0])
                && !ratio_fits([f32::INFINITY, 2.0])
        );
        // The margin is the same at both ends, and what the preset check refuses a dispatch may be a little off.
        assert!(ratio_in_range(MIN_RATIO - RATIO_MARGIN, RATIO_MARGIN) && !ratio_in_range(MIN_RATIO - RATIO_MARGIN - 0.01, RATIO_MARGIN));
        assert!(ratio_in_range(MAX_RATIO + RATIO_MARGIN, RATIO_MARGIN) && !ratio_in_range(MAX_RATIO + RATIO_MARGIN + 0.01, RATIO_MARGIN));
        assert!(!ratio_in_range(MIN_RATIO - 0.01, 0.0) && ratio_in_range(MIN_RATIO, 0.0));
    }

    #[test]
    fn the_environment_decides_the_input_mode_only_when_it_says_a_mode() {
        assert_eq!(input_mode_for(None), None);
        assert_eq!(input_mode_for(Some("")), None);
        assert_eq!(input_mode_for(Some("srgb")), None);
        for v in ["linear", " LINEAR ", "1"] {
            assert_eq!(input_mode_for(Some(v)), Some(1), "{v:?}");
        }
        for v in ["display", "Display", "0"] {
            assert_eq!(input_mode_for(Some(v)), Some(0), "{v:?}");
        }
    }

    #[test]
    fn the_input_mode_follows_the_format_of_the_view() {
        use crate::mvfg::read_format;
        // UNORM and typeless (read as UNORM) are display-referred.
        for f in [
            DXGI_FORMAT_R8G8B8A8_UNORM,
            DXGI_FORMAT_B8G8R8A8_UNORM,
            DXGI_FORMAT_R10G10B10A2_UNORM,
            DXGI_FORMAT_R8G8B8A8_TYPELESS,
            DXGI_FORMAT_B8G8R8A8_TYPELESS,
            DXGI_FORMAT_R10G10B10A2_TYPELESS,
        ] {
            assert_eq!(input_mode_choice(None, read_format(f), false).0, 0, "{f:?}");
        }
        // sRGB-typed views and floats are linear to the shader: encoded.
        for f in [
            DXGI_FORMAT_R8G8B8A8_UNORM_SRGB,
            DXGI_FORMAT_B8G8R8A8_UNORM_SRGB,
            DXGI_FORMAT_R16G16B16A16_FLOAT,
            DXGI_FORMAT_R16G16B16A16_TYPELESS,
            DXGI_FORMAT_R11G11B10_FLOAT,
            DXGI_FORMAT_R32G32B32A32_FLOAT,
        ] {
            assert_eq!(input_mode_choice(None, read_format(f), false).0, 1, "{f:?}");
        }
        // The title's HDR flag makes any input linear; the environment wins over both.
        assert_eq!(input_mode_choice(None, DXGI_FORMAT_R8G8B8A8_UNORM, true).0, 1);
        assert_eq!(input_mode_choice(Some("display"), DXGI_FORMAT_R16G16B16A16_FLOAT, true), (0, "LARP_CHANCESCALE_INPUT"));
        assert_eq!(input_mode_choice(Some("linear"), DXGI_FORMAT_R8G8B8A8_UNORM, false), (1, "LARP_CHANCESCALE_INPUT"));
        // A word that is no mode is the format's choice.
        assert_eq!(input_mode_choice(Some("srgb"), DXGI_FORMAT_R8G8B8A8_UNORM, false).0, 0);
    }

    #[test]
    fn an_upload_is_done_only_when_the_fence_has_passed_its_value() {
        assert_eq!(upload_step(Upload::Idle, 5), Upload::Idle);
        assert_eq!(upload_step(Upload::Sent(1), 0), Upload::Sent(1));
        assert_eq!(upload_step(Upload::Sent(1), 1), Upload::Done);
        assert_eq!(upload_step(Upload::Sent(3), 2), Upload::Sent(3));
        assert_eq!(upload_step(Upload::Sent(3), 9), Upload::Done);
        assert_eq!(upload_step(Upload::Done, 0), Upload::Done);
    }

    /// With `LARP_CHANCESCALE_PATH` at a model made by the exporter: `cargo test -p larp-gpu chancescale -- --ignored`.
    #[test]
    #[ignore = "needs a model file"]
    fn the_real_model_loads() {
        let path = locate(std::env::var("LARP_CHANCESCALE_PATH").ok().as_deref(), None).unwrap();
        let m = load(&path).unwrap();
        println!("{}: {}x{}x{} buckets, {} filter floats, {} table floats, verified {}", path.display(), m.angles, m.strengths, m.coherences, m.filters.len(), m.lut.len(), m.verified);
    }
}
