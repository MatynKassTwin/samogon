//! ChanceScale: a counted spatial upscaler (no neural network) as a fourth answer to the title's FidelityFX upscaler
//! ([`crate::dlss::CHANCE`]). Two paths, two model kinds, told apart by the file's first four bytes:
//!
//! * FAST, the default: `shaders/chancescale/chancescale_fast_ratio.hlsl`, ONE compute dispatch (3x3 patch, 72 buckets,
//!   no working buffers), the model a CSFR file ([`FastModel`], `tools/chancescale/export_fast_ratio.py`, default name
//!   `chancescale_fast.csfr`). About 0.4 ms at 1280x720 output on a GTX 1660.
//! * HIGH, the quality option (`LARP_CHANCESCALE_QUALITY=high`): `shaders/chancescale/chancescale_ratio.hlsl`, three
//!   compute passes (7x7 patch, see its README), the model a CHSC file ([`Model`], `tools/chancescale/export_model.py`,
//!   default name `chancescale.csm`). About 1.5 ms there.
//! * An explicit FAST render scale of 0.9 selects a built-in Catmull-Rom pass instead of loading either model.
//!   This keeps the same dispatch and frame-generation inputs at ratios too small for the trained filters.
//!
//! The model's file: where it is looked for ([`locate`]), and its reading ([`parse`], [`parse_fast`], [`load`]), which
//! trusts nothing in the file: the header is checked against what the shader can index before any count is used to
//! size anything.
//!
//! The pass ([`record`]) is recorded where the title's upscaler dispatch stands, into the title's output, with a root
//! signature, pipelines and a heap of our own (as [`crate::sharpen`] and [`crate::mvfg`] do); the shader is compiled by
//! `D3DCompile` at the first pass (`crate::host::compile`, cs_5_1). It is spatial: no jitter, no history, one phase.

use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

/// The HIGH (three passes, CHSC) model file's name, in the `chancescale` folder beside `larp.exe` or in the folder
/// `LARP_CHANCESCALE_PATH` names.
pub const FILE_NAME: &str = "chancescale.csm";
/// The FAST (one pass, CSFR) model file's name, in the same places; looked for first unless the quality is high.
pub const FAST_FILE_NAME: &str = "chancescale_fast.csfr";

/// The file's first four bytes.
const MAGIC: [u8; 4] = *b"CHSC";
/// Version 1: header, filters, pattern table. Version 2: the same, then the BLAKE3 hash (32 bytes) of everything before.
const VERSION_PLAIN: u32 = 1;
const VERSION_HASHED: u32 = 2;
/// Magic, version, eight counts, two edge lists of four, two float counts.
const HEADER: usize = 4 + 4 + 8 * 4 + 2 * 4 * 4 + 2 * 4;
const HASH: usize = 32;

/// The FAST file's first four bytes. Its layout: as the CHSC one up to the edge lists, then the trained ratio range
/// (two f32), the table's word count and the pattern table's float count; versions as above.
const FAST_MAGIC: [u8; 4] = *b"CSFR";
const FAST_HEADER: usize = 4 + 4 + 8 * 4 + 2 * 4 * 4 + 2 * 4 + 2 * 4;
/// The FAST shader's 3x3 patch, and the most buckets its constant buffer `Tab` holds (`NB_MAX` in the shader):
/// 72 buckets * 4 phases * 2 uint4 = 576 uint4 = 9216 bytes, in a constant buffer view's 64 KiB.
const FAST_PATCH: u32 = 3;
const FAST_BUCKETS: u32 = 72;
/// The constant buffer's words and bytes.
const TAB_WORDS: usize = (FAST_BUCKETS * PHASES * 8) as usize;
const TAB_BYTES: u64 = TAB_WORDS as u64 * 4;
const _: () = assert!(TAB_BYTES == 9216 && TAB_BYTES.is_multiple_of(256) && TAB_BYTES <= 65536);

/// The largest file read: the models are about 6.3 to 6.4 MB, the largest the limits below allow about 20.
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

/// A HIGH model, as the shader takes it: the constants (`Params`) and the two buffers (`Filters`, `Lut`).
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

/// A FAST model (CSFR file), as the shader takes it: the constants (`Params`), the half filter table (the constant
/// buffer `Tab`) and the pattern table (`Lut`).
#[derive(Debug, Clone, PartialEq)]
pub struct FastModel {
    pub angles: u32,
    pub strengths: u32,
    pub coherences: u32,
    pub strength_edges: [f32; 4],
    pub coherence_edges: [f32; 4],
    pub strength_edge_count: u32,
    pub coherence_edge_count: u32,
    /// The ratios the model was trained on (low, high); informational, the engine's own range is [`MIN_RATIO`] to
    /// [`MAX_RATIO`].
    pub ratio_range: [f32; 2],
    /// `buckets * 4 * 8` words: for each bucket and phase eight words, nine taps as IEEE halves two to a word (low
    /// first), the rest zero. Uploaded padded to [`TAB_WORDS`].
    pub table: Vec<u32>,
    /// The pattern table's correction, `LUT_KEYS * 4` floats; empty without one.
    pub lut: Vec<f32>,
    /// The file had a BLAKE3 hash and it matched.
    pub verified: bool,
}

/// The selected pass. File parsing only returns Fast or High.
#[derive(Debug, Clone, PartialEq)]
pub enum Loaded {
    Fast(FastModel),
    High(Model),
    Cubic,
}

/// What the constants need of a model of either kind.
#[derive(Debug, Clone, Copy, Default, PartialEq)]
struct Shape {
    angles: u32,
    strengths: u32,
    coherences: u32,
    strength_edges: [f32; 4],
    coherence_edges: [f32; 4],
    strength_edge_count: u32,
    coherence_edge_count: u32,
    has_lut: bool,
}

impl Model {
    fn shape(&self) -> Shape {
        Shape {
            angles: self.angles,
            strengths: self.strengths,
            coherences: self.coherences,
            strength_edges: self.strength_edges,
            coherence_edges: self.coherence_edges,
            strength_edge_count: self.strength_edge_count,
            coherence_edge_count: self.coherence_edge_count,
            has_lut: !self.lut.is_empty(),
        }
    }
}

impl FastModel {
    fn shape(&self) -> Shape {
        Shape {
            angles: self.angles,
            strengths: self.strengths,
            coherences: self.coherences,
            strength_edges: self.strength_edges,
            coherence_edges: self.coherence_edges,
            strength_edge_count: self.strength_edge_count,
            coherence_edge_count: self.coherence_edge_count,
            has_lut: !self.lut.is_empty(),
        }
    }
}

impl Loaded {
    fn shape(&self) -> Shape {
        match self {
            Loaded::Fast(m) => m.shape(),
            Loaded::High(m) => m.shape(),
            Loaded::Cubic => Shape::default(), // Only out_size and in_size are read.
        }
    }

    fn verified(&self) -> bool {
        match self {
            Loaded::Fast(m) => m.verified,
            Loaded::High(m) => m.verified,
            Loaded::Cubic => false,
        }
    }

    fn filters_len(&self) -> usize {
        match self {
            Loaded::Fast(_) | Loaded::Cubic => 0,
            Loaded::High(m) => m.filters.len(),
        }
    }

    fn lut_len(&self) -> usize {
        match self {
            Loaded::Fast(m) => m.lut.len(),
            Loaded::High(m) => m.lut.len(),
            Loaded::Cubic => 0,
        }
    }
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
            ModelError::BadMagic => f.write_str("not a ChanceScale model (the first four bytes are not CHSC or CSFR)"),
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

/// The part of a header the two kinds share (bytes 0 to 72: magic, version, the eight counts, the two edge lists),
/// checked against what the shader can index, with the patch size the kind runs.
struct Common {
    version: u32,
    shape: Shape,
}

fn common_header(bytes: &[u8], magic: [u8; 4], patch_wanted: u32, most_buckets: u32) -> Result<Common, ModelError> {
    if bytes.len() < 72 {
        return Err(ModelError::TooShort(bytes.len()));
    }
    if bytes[..4] != magic {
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
    if patch != patch_wanted {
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
    // At most 64 * 16 * 16: no overflow.
    if angles * strengths * coherences > most_buckets {
        return Err(ModelError::BadCount("buckets", angles * strengths * coherences));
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
    Ok(Common {
        version,
        shape: Shape {
            angles,
            strengths,
            coherences,
            strength_edges,
            coherence_edges,
            strength_edge_count,
            coherence_edge_count,
            has_lut: has_lut == 1,
        },
    })
}

/// The file's length against what its counts need (`payload` bytes after the header, `header` long), and its BLAKE3
/// trailer if it has one. Returns whether a hash was there and matched.
fn check_length_and_hash(bytes: &[u8], version: u32, header: usize, payload: u64) -> Result<bool, ModelError> {
    let tail = if version == VERSION_HASHED { HASH as u64 } else { 0 };
    let expected = header as u64 + payload + tail;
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
    Ok(verified)
}

/// A HIGH model from a file's bytes (`tools/chancescale/export_model.py` says the layout). Everything in the header is
/// checked, and the file's length against what it says, before the floats are copied out.
pub fn parse(bytes: &[u8]) -> Result<Model, ModelError> {
    if bytes.len() < HEADER {
        return Err(ModelError::TooShort(bytes.len()));
    }
    let Common { version, shape } = common_header(bytes, MAGIC, PATCH, u32::MAX)?;
    let (filter_floats, lut_floats) = (u64::from(u32_at(bytes, 72)), u64::from(u32_at(bytes, 76)));
    // At most 64 * 16 * 16 * 4 * 49 floats: no overflow in u64.
    let want_filters =
        u64::from(shape.angles) * u64::from(shape.strengths) * u64::from(shape.coherences) * u64::from(PHASES) * u64::from(PATCH * PATCH);
    if filter_floats != want_filters {
        return Err(ModelError::BadCount("filter floats", filter_floats as u32));
    }
    let want_lut = if shape.has_lut { LUT_KEYS * u64::from(PHASES) } else { 0 };
    if lut_floats != want_lut {
        return Err(ModelError::BadCount("lut floats", lut_floats as u32));
    }
    let verified = check_length_and_hash(bytes, version, HEADER, 4 * (filter_floats + lut_floats))?;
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
        angles: shape.angles,
        strengths: shape.strengths,
        coherences: shape.coherences,
        strength_edges: shape.strength_edges,
        coherence_edges: shape.coherence_edges,
        strength_edge_count: shape.strength_edge_count,
        coherence_edge_count: shape.coherence_edge_count,
        filters,
        lut,
        verified,
    })
}

/// Whether an IEEE half (its bits) is finite.
fn half_is_finite(h: u16) -> bool {
    h & 0x7c00 != 0x7c00
}

/// A FAST model from a CSFR file's bytes (`tools/chancescale/export_fast_ratio.py` says the layout), checked as
/// [`parse`] checks a CHSC one: the header against what the shader indexes (at most [`FAST_BUCKETS`] buckets: the
/// constant buffer holds no more), the length exactly, the hash if there is one, every value finite.
pub fn parse_fast(bytes: &[u8]) -> Result<FastModel, ModelError> {
    if bytes.len() < FAST_HEADER {
        return Err(ModelError::TooShort(bytes.len()));
    }
    let Common { version, shape } = common_header(bytes, FAST_MAGIC, FAST_PATCH, FAST_BUCKETS)?;
    let range = [f32_at(bytes, 72), f32_at(bytes, 76)];
    if !range[0].is_finite() || !range[1].is_finite() {
        return Err(ModelError::NotFinite("ratio range"));
    }
    if !(range[0] > 0.0 && range[0] < range[1] && range[1] <= 16.0) {
        return Err(ModelError::BadCount("ratio range", range[0].to_bits()));
    }
    let (table_words, lut_floats) = (u64::from(u32_at(bytes, 80)), u64::from(u32_at(bytes, 84)));
    let buckets = u64::from(shape.angles) * u64::from(shape.strengths) * u64::from(shape.coherences);
    // At most 72 * 4 * 8 words.
    let want_table = buckets * u64::from(PHASES) * 8;
    if table_words != want_table {
        return Err(ModelError::BadCount("table words", table_words as u32));
    }
    let want_lut = if shape.has_lut { LUT_KEYS * u64::from(PHASES) } else { 0 };
    if lut_floats != want_lut {
        return Err(ModelError::BadCount("lut floats", lut_floats as u32));
    }
    let verified = check_length_and_hash(bytes, version, FAST_HEADER, 4 * (table_words + lut_floats))?;
    let table_end = FAST_HEADER + 4 * table_words as usize;
    let table: Vec<u32> = bytes[FAST_HEADER..table_end].chunks_exact(4).map(|c| u32::from_le_bytes([c[0], c[1], c[2], c[3]])).collect();
    let lut = floats(&bytes[table_end..table_end + 4 * lut_floats as usize]);
    // The nine taps of each (bucket, phase), as halves: the first nine of its sixteen.
    let taps_finite = table.chunks_exact(8).all(|row| {
        (0..9).all(|k| half_is_finite(if k % 2 == 0 { (row[k / 2] & 0xffff) as u16 } else { (row[k / 2] >> 16) as u16 }))
    });
    if !taps_finite {
        return Err(ModelError::NotFinite("filter table"));
    }
    if lut.iter().any(|v| !v.is_finite()) {
        return Err(ModelError::NotFinite("pattern table"));
    }
    Ok(FastModel {
        angles: shape.angles,
        strengths: shape.strengths,
        coherences: shape.coherences,
        strength_edges: shape.strength_edges,
        coherence_edges: shape.coherence_edges,
        strength_edge_count: shape.strength_edge_count,
        coherence_edge_count: shape.coherence_edge_count,
        ratio_range: range,
        table,
        lut,
        verified,
    })
}

/// A model of either kind from a file's bytes, told by its magic.
pub fn parse_any(bytes: &[u8]) -> Result<Loaded, ModelError> {
    match bytes.get(..4) {
        None => Err(ModelError::TooShort(bytes.len())),
        Some(m) if m == FAST_MAGIC => parse_fast(bytes).map(Loaded::Fast),
        Some(m) if m == MAGIC => parse(bytes).map(Loaded::High),
        Some(_) => Err(ModelError::BadMagic),
    }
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

/// Whether the environment asks for the quality path: `LARP_CHANCESCALE_QUALITY=high` (any case; `3pass` and `quality`
/// are taken too). Anything else (or nothing) is the fast path.
fn quality_high(value: Option<&str>) -> bool {
    matches!(value.map(str::trim), Some(v) if ["high", "quality", "3pass"].iter().any(|w| v.eq_ignore_ascii_case(w)))
}

/// The files the model may be in, best first: `LARP_CHANCESCALE_PATH` (a file, taken as it is whatever its kind; or a
/// folder), else `chancescale\` beside `larp.exe`; in a folder, the FAST file's name then the HIGH file's (the other way
/// round when `high`).
pub fn locate(variable: Option<&str>, exe_dir: Option<&Path>, high: bool) -> Result<Vec<PathBuf>, String> {
    let names = if high { [FILE_NAME, FAST_FILE_NAME] } else { [FAST_FILE_NAME, FILE_NAME] };
    let in_folder = |dir: &Path| names.iter().map(|n| dir.join(n)).collect();
    match variable.map(str::trim).filter(|p| !p.is_empty()) {
        Some(path) => {
            let path = PathBuf::from(path);
            Ok(if path.is_dir() { in_folder(&path) } else { vec![path] })
        }
        None => exe_dir.map(|d| in_folder(&d.join("chancescale"))).ok_or_else(|| "the executable's folder is not known".to_owned()),
    }
}

/// Reads the model at `path`, of either kind.
pub fn load(path: &Path) -> Result<Loaded, ModelError> {
    let file = std::fs::File::open(path).map_err(|e| ModelError::Io(format!("{} ({e})", path.display())))?;
    let size = file.metadata().map_err(|e| ModelError::Io(e.to_string()))?.len();
    if size > MAX_FILE {
        return Err(ModelError::TooLarge(size));
    }
    parse_any(&read_capped(file, MAX_FILE)?)
}

/// The pass for this run and its file (empty for the built-in pass), or why there is none.
static MODEL: OnceLock<Result<(Loaded, PathBuf), String>> = OnceLock::new();

const CUBIC_SCALE: f64 = 0.9;

// An explicit environment value fixes the scale for the run, including across F10 resets.
// Check the original decimal before rounding to the f32 stored by dlss::ask_scale.
fn cubic_requested(scale: Option<&str>, high: bool) -> bool {
    !high && scale.and_then(|s| s.trim().parse::<f64>().ok()) == Some(CUBIC_SCALE)
}

fn read_model() -> Result<(Loaded, PathBuf), String> {
    let high = quality_high(std::env::var("LARP_CHANCESCALE_QUALITY").ok().as_deref());
    if desktop_cubic() || cubic_requested(std::env::var("LARP_UPSCALER_SCALE").ok().as_deref(), high) {
        return Ok((Loaded::Cubic, PathBuf::new()));
    }
    let exe_dir = std::env::current_exe().ok().and_then(|e| e.parent().map(Path::to_path_buf));
    let candidates = locate(std::env::var("LARP_CHANCESCALE_PATH").ok().as_deref(), exe_dir.as_deref(), high)?;
    let mut tried = Vec::new();
    for path in &candidates {
        if !path.is_file() {
            tried.push(format!("no file at {}", path.display()));
            continue;
        }
        match load(path) {
            Ok(model) => {
                if !tried.is_empty() {
                    tracing::warn!("ChanceScale: using {} ({})", path.display(), tried.join("; "));
                }
                return Ok((model, path.clone()));
            }
            Err(e) => tried.push(format!("{}: {e}", path.display())),
        }
    }
    Err(format!(
        "no model ({}; LARP_CHANCESCALE_PATH names a file or its folder; else {FAST_FILE_NAME} or {FILE_NAME} in a chancescale folder beside larp.exe)",
        tried.join("; ")
    ))
}

/// The model of this run (read at the first call), or why there is none.
pub(crate) fn model() -> Result<&'static Loaded, &'static str> {
    MODEL.get_or_init(read_model).as_ref().map(|(m, _)| m).map_err(String::as_str)
}

// The pass. HIGH, `shaders/chancescale/chancescale_ratio.hlsl`: CSBase (cubic upscale of the input in YCbCr), CSGrad
// (gradient products of its luma), CSApply (structure-tensor hash, the 7x7 filter, the pattern table's correction), each
// over the whole output with 16x16 groups. The working buffers are as large as the output (3 floats a pixel each); the
// model's two tables are uploaded once, on the first list that records the pass.
// FAST, `shaders/chancescale/chancescale_fast_ratio.hlsl`: CSFR, one dispatch over the output with 16x16 groups, no
// working buffers. Its filter table is the constant buffer `Tab` (b1, 9216 bytes): a ROOT constant buffer view over a
// default-heap buffer of ours, filled once with the tables. Root constants cannot hold it (the signature is limited to
// 64 DWORDs and the 24 of `Params` are in it already, as are 2 for the view and 1 for the descriptor table); a
// descriptor table could, but a root view needs no heap slot and no copy per dispatch, and the 9216 bytes
// (36 * 256) fit the 64 KiB a constant buffer view may span. The pattern table stays a structured buffer (t2).

use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering::Relaxed};
use std::sync::{Arc, Mutex};

use windows::Win32::Graphics::Direct3D12::*;
use windows::Win32::Graphics::Dxgi::Common::*;

use crate::host::{HostList, transition};

const SOURCE: &str = include_str!("../../../shaders/chancescale/chancescale_ratio.hlsl");
const FAST_SOURCE: &str = include_str!("../../../shaders/chancescale/chancescale_fast_ratio.hlsl");
/// A pass: the shader's text and the entry in it.
type Pass = (&'static str, windows::core::PCSTR);
/// HIGH: the three passes of the model, then the plain stretch (the last, [`Shared::blit`]) that stands in for them
/// where they cannot run.
const HIGH_PASSES: [Pass; 4] = [
    (SOURCE, windows::core::s!("CSBase")),
    (SOURCE, windows::core::s!("CSGrad")),
    (SOURCE, windows::core::s!("CSApply")),
    (SOURCE, windows::core::s!("CSBlit")),
];
/// FAST: the one pass, then the same plain stretch (its `Params` and registers are the fast shader's, so one root
/// signature serves both).
const FAST_PASSES: [Pass; 2] = [(FAST_SOURCE, windows::core::s!("CSFR")), (SOURCE, windows::core::s!("CSBlit"))];
// Only desktop FAST pays for the 3200 extra bytes of shared memory per group.
// Warmup and the first real frame must agree on this shader before we know the view formats.
const FAST_HDR_SOURCE: &str = concat!(
    "#define SAMOGON_HDR_FAST 1\n",
    include_str!("../../../shaders/chancescale/chancescale_fast_ratio.hlsl")
);
const FAST_HDR_PASSES: [Pass; 2] = [(FAST_HDR_SOURCE, windows::core::s!("CSFR")), (SOURCE, windows::core::s!("CSBlit"))];
const CUBIC_PASSES: [Pass; 2] = [
    (include_str!("chancescale_cubic.hlsl"), windows::core::s!("CSCubic")),
    (SOURCE, windows::core::s!("CSBlit")),
];
const CLEAN_FAST: [Pass; 2] = [
    (concat!(include_str!("samogon_hdr.hlsl"), "\n#define SAMOGON_HDR_FAST 1\n",
        include_str!("../../../shaders/chancescale/chancescale_fast_ratio.hlsl")), windows::core::s!("CSFR")),
    FAST_HDR_PASSES[1],
];
const CLEAN_CUBIC: [Pass; 2] = [
    (concat!(include_str!("samogon_hdr.hlsl"), "\n", include_str!("chancescale_cubic.hlsl")), windows::core::s!("CSCubic")),
    CUBIC_PASSES[1],
];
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
    if desktop_cubic() && matches!(MODEL.get(), Some(Ok((Loaded::Cubic, _)))) {
        return cubic_range(scale);
    }
    scale_refused_for(scale, matches!(MODEL.get(), Some(Ok((Loaded::Cubic, _)))))
}

fn desktop_cubic() -> bool {
    static ENABLED: OnceLock<bool> = OnceLock::new();
    *ENABLED.get_or_init(|| std::env::var_os("SAMOGON_MENU").is_some()
        && std::env::var("SAMOGON_CUBIC").as_deref() == Ok("1"))
}

fn cubic_range(scale: f64) -> Option<String> {
    (!(1.0 / 3.0..=1.0).contains(&scale)).then(|| format!("unsupported cubic render scale {scale}"))
}

#[test]
fn desktop_cubic_allows_the_whole_menu_range_but_no_supersampling() {
    for v in [1.0 / 3.0, 0.5, 0.58, 2.0 / 3.0, 0.77, 0.8, 0.9, 1.0] {
        assert!(cubic_range(v).is_none());
    }
    for v in [0.0, -0.5, 0.3, 1.01, f64::NAN] {
        assert!(cubic_range(v).is_some());
    }
}

fn scale_refused_for(scale: f64, cubic: bool) -> Option<String> {
    if cubic {
        return (scale as f32 != CUBIC_SCALE as f32)
            .then(|| format!("render scale {scale:.3} does not match the fixed cubic scale {CUBIC_SCALE}"));
    }
    // At 80% dlss::ask_scale stores 0.80000001192. Accept that exact f32 endpoint
    // without extending the model range to any other f32 or changing the dispatch margin.
    if scale == f64::from((1.0 / MIN_RATIO) as f32) {
        return None;
    }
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

fn desktop_fast() -> bool {
    static DESKTOP: OnceLock<bool> = OnceLock::new();
    *DESKTOP.get_or_init(|| std::env::var_os("SAMOGON_MENU").is_some())
}

fn fast_hdr_mode(mode: u32, hdr: bool, read: DXGI_FORMAT, write: DXGI_FORMAT) -> u32 {
    if mode == 1 && hdr && read == DXGI_FORMAT_R16G16B16A16_FLOAT && write == DXGI_FORMAT_R16G16B16A16_FLOAT {
        2
    } else {
        mode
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

/// The shader's `Params` (a `cbuffer`, 96 bytes), as root constants; the same in both shaders.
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

fn params(model: &Shape, render: [u32; 2], upscale: [u32; 2], in_mode: u32) -> Params {
    Params {
        out_size: upscale,
        in_size: render,
        angles: model.angles,
        strengths: model.strengths,
        coherences: model.coherences,
        use_lut: u32::from(model.has_lut),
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

/// Label the selected implementation in the desktop overlay. The settings
/// path only observes an already prepared filter, never opening a model file.
pub(crate) fn desktop_filter() -> Option<&'static str> {
    if !desktop_fast() || given_up().is_some() {
        return None;
    }
    let (loaded, _) = MODEL.get()?.as_ref().ok()?;
    Some(match loaded {
        Loaded::Cubic => "Catmull–Rom",
        Loaded::Fast(_) => "FAST",
        Loaded::High(_) => "HIGH",
    })
}

#[test]
#[ignore = "isolated process with desktop cubic selected before model initialization"]
fn desktop_cubic_status_follows_model_preparation() {
    assert!(desktop_cubic());
    assert!(MODEL.get().is_none());
    assert_eq!(desktop_filter(), None);
    assert!(MODEL.get().is_none());
    assert!(prepare().unwrap().contains("Catmull-Rom"));
    assert_eq!(desktop_filter(), Some("Catmull–Rom"));
}

/// Reads the model (the line to print: what and where) or says why there is none.
pub fn prepare() -> Result<String, String> {
    let (m, path) = MODEL.get_or_init(read_model).as_ref().map_err(Clone::clone)?;
    let hash = if m.verified() { "BLAKE3 verified" } else { "no hash in the file" };
    Ok(match m {
        Loaded::Cubic if desktop_cubic() => "ChanceScale cubic (Catmull-Rom, no model), desktop selection".to_owned(),
        Loaded::Cubic => "ChanceScale cubic (Catmull-Rom, no model), explicit 0.9 render scale".to_owned(),
        Loaded::Fast(m) => format!(
            "ChanceScale FAST (1 pass): {} ({}x{}x{} buckets, {} table words, {} pattern table floats, trained at ratios {} to {}, {hash}); runs at ratios {MIN_RATIO} to {MAX_RATIO}",
            path.display(),
            m.angles,
            m.strengths,
            m.coherences,
            m.table.len(),
            m.lut.len(),
            m.ratio_range[0],
            m.ratio_range[1],
        ),
        Loaded::High(m) => format!(
            "ChanceScale HIGH (3 passes): {} ({}x{}x{} buckets, {} filter floats, {} table floats, {hash}); runs at ratios {MIN_RATIO} to {MAX_RATIO}",
            path.display(),
            m.angles,
            m.strengths,
            m.coherences,
            m.filters.len(),
            m.lut.len(),
        ),
    })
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
    /// The index of the plain stretch in `pipelines`: the last.
    blit: usize,
    views: ID3D12DescriptorHeap,
    cpu: usize,
    gpu: u64,
    step: u32,
    next: AtomicU32,
}

/// The model's tables on the card. HIGH: `filters`, StructuredBuffer<float>. FAST: `tab`, the constant buffer of
/// [`TAB_BYTES`] (the model's table padded with zeros). Both: `lut`, StructuredBuffer<float>.
struct Tables {
    filters: Option<ID3D12Resource>,
    tab: Option<ID3D12Resource>,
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
    shared: Arc<Shared>,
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
    /// The root signature, the heap and the pipelines of `passes` on `device`.
    fn new(device: &ID3D12Device, passes: &[Pass]) -> Result<Shared, String> {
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
            // The FAST shader's `Tab` (b1) as a root constant buffer view: 2 DWORDs. (Never set by the HIGH passes.)
            crate::host::root_param_descriptor(D3D12_ROOT_PARAMETER_TYPE_CBV, 1),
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
        let mut pipelines = Vec::with_capacity(passes.len());
        for &(source, entry) in passes {
            let name = unsafe { entry.to_string() }.unwrap_or_default();
            let code = crate::host::compile(source, entry, windows::core::s!("cs_5_1"))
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
        tracing::info!(ms = started.elapsed().as_millis() as u64, "ChanceScale: {} passes compiled (cs_5_1)", passes.len());
        // SAFETY: plain queries of a live heap and device.
        Ok(unsafe {
            Shared {
                cpu: views.GetCPUDescriptorHandleForHeapStart().ptr,
                gpu: views.GetGPUDescriptorHandleForHeapStart().ptr,
                step: device.GetDescriptorHandleIncrementSize(kind),
                views,
                root,
                blit: pipelines.len() - 1,
                pipelines,
                next: AtomicU32::new(0),
            }
        })
    }
}

// Production has one model and device for the process. Cache exactly the
// immutable pipeline setup, leaving table buffers and uploads on first use.
// The WARP tests still build their own Shared on their own devices.
fn pipelines(device: &ID3D12Device, model: &Loaded) -> Result<Arc<Shared>, String> {
    static PIPELINES: OnceLock<Result<Arc<Shared>, String>> = OnceLock::new();
    PIPELINES.get_or_init(|| {
        let clean = desktop_fast() && std::env::var("SAMOGON_HDR_GUARD").as_deref() == Ok("1");
        let passes: &[Pass] = match model {
            Loaded::Fast(_) if clean => &CLEAN_FAST,
            Loaded::Cubic if clean => &CLEAN_CUBIC,
            Loaded::Fast(_) if desktop_fast() => &FAST_HDR_PASSES,
            Loaded::Fast(_) => &FAST_PASSES,
            Loaded::High(_) => &HIGH_PASSES,
            Loaded::Cubic => &CUBIC_PASSES,
        };
        Shared::new(device, passes).map(Arc::new)
    }).clone()
}

pub(crate) fn warm_pipelines(device: &ID3D12Device) -> Result<(), String> {
    let Some(Ok((model, _))) = MODEL.get() else { return Err("model not prepared".into()) };
    pipelines(device, model).map(drop)
}

impl Gpu {
    fn new(device: &ID3D12Device, model: &Loaded) -> Result<Gpu, String> {
        let shared = pipelines(device, model)?;
        let copy_dest = D3D12_RESOURCE_STATE_COPY_DEST;
        let none = D3D12_RESOURCE_FLAG_NONE;
        let (filters, tab) = match model {
            Loaded::High(m) => (Some(buffer(m.filters.len() as u64 * 4, copy_dest, none, "the filters")?), None),
            Loaded::Fast(_) => (None, Some(buffer(TAB_BYTES, copy_dest, none, "the filter table")?)),
            Loaded::Cubic => (None, None),
        };
        let lut = match model.lut_len() {
            0 => None,
            n => Some(buffer(n as u64 * 4, copy_dest, none, "the pattern table")?),
        };
        Ok(Gpu { shared, tables: Tables { filters, tab, lut, upload: Mutex::new(Staging { state: Upload::Idle, sent: None }) }, work: Mutex::new(None) })
    }

    /// Whether the tables are on the card. The first call sends their copy on a list of ours and returns false; the
    /// calls after it look at the fence, and return true once it has passed (so nothing is lost if the title discards
    /// the list its dispatch was recorded on: the copy does not depend on any list of the title's).
    fn tables_ready(&self, model: &Loaded) -> Result<bool, String> {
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
        // The table's words as a constant buffer need the whole buffer: padded with zeros to its size.
        let padded: Vec<u32> = match model {
            Loaded::Fast(m) => {
                let mut words = m.table.clone();
                words.resize(TAB_WORDS, 0);
                words
            }
            Loaded::High(_) | Loaded::Cubic => Vec::new(),
        };
        let (filter_floats, lut_floats): (&[f32], &[f32]) = match model {
            Loaded::High(m) => (&m.filters, &m.lut),
            Loaded::Fast(m) => (&[], &m.lut),
            Loaded::Cubic => (&[], &[]),
        };
        let shader_read = D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE;
        let constant_read = D3D12_RESOURCE_STATE_VERTEX_AND_CONSTANT_BUFFER;
        let tables = [
            (self.tables.filters.as_ref(), bytes_of(filter_floats), shader_read),
            (self.tables.tab.as_ref(), bytes_of(&padded), constant_read),
            (self.tables.lut.as_ref(), bytes_of(lut_floats), shader_read),
        ];
        for (to, data, after) in tables {
            let Some(to) = to else { continue };
            let bytes = data.len();
            let (from, at) = host
                .upload_buffer(crate::hostmem::Pool::Sharpen, bytes as u64)
                .ok_or("no upload memory for the tables")?;
            // SAFETY: an upload buffer of `bytes` bytes, mapped; the data is plain bytes.
            unsafe { std::ptr::copy_nonoverlapping(data.as_ptr(), at, bytes) };
            // SAFETY: an open list, our buffer and the staging buffer, which `Sent` holds until the fence passes.
            unsafe { list.CopyBufferRegion(to, 0, &from, 0, bytes as u64) };
            moved.push(transition(to, D3D12_RESOURCE_STATE_COPY_DEST, after));
            staging.push(from);
        }
        // SAFETY: an open list; the barriers name our buffers; closed before it is sent.
        unsafe {
            list.ResourceBarrier(&moved);
            list.Close().map_err(|e| format!("the tables' copy: closing ({e})"))?;
        }
        host.run_own(&list, &fence, 1).map_err(|e| format!("the tables' copy was not sent ({e})"))?;
        tracing::info!(
            filters = filter_floats.len() + padded.len(),
            table = lut_floats.len(),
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

/// A slice of plain numbers as bytes.
fn bytes_of<T: Copy>(values: &[T]) -> &[u8] {
    // SAFETY: `T` is f32 or u32 here: no padding, every byte initialised, no invalid bit patterns for u8.
    unsafe { std::slice::from_raw_parts(values.as_ptr().cast::<u8>(), std::mem::size_of_val(values)) }
}

fn gpu(device: &ID3D12Device, model: &Loaded) -> Result<&'static Gpu, String> {
    static GPU: OnceLock<Result<Gpu, String>> = OnceLock::new();
    GPU.get_or_init(|| Gpu::new(device, model).inspect_err(|why| give_up(why.clone()))).as_ref().map_err(Clone::clone)
}

/// Passes recorded since the last report.
static PASSES: AtomicU64 = AtomicU64::new(0);
/// The first model pass can have the same sizes and format as a stretch while the tables upload.
static LAST: Mutex<Option<([u32; 2], [u32; 2], i32, bool, u32)>> = Mutex::new(None);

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

/// The production dispatch of [`record`], also run headless by the test below: binds the views, the constants and the
/// tables of `model` on `l` and dispatches its passes over the `upscale`-sized output (`full`: the model's passes, else
/// the stretch blit). `cread` is the view format of `color`, `write` the format the output is stored in, `mode` the
/// input mode ([`input_mode`]), `work` the HIGH working buffers when they are used.
#[allow(clippy::too_many_arguments)]
fn bind_and_dispatch(
    device: &ID3D12Device,
    l: &ID3D12GraphicsCommandList,
    gpu: &Gpu,
    model: &Loaded,
    color: &ID3D12Resource,
    cread: DXGI_FORMAT,
    output: &ID3D12Resource,
    write: DXGI_FORMAT,
    render: [u32; 2],
    upscale: [u32; 2],
    mode: u32,
    full: bool,
    work: Option<&Work>,
) {
    let constants = params(&model.shape(), render, upscale, mode);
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
        Format: crate::mvfg::read_format(cread),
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
    let all_uav = D3D12_RESOURCE_BARRIER {
        Type: D3D12_RESOURCE_BARRIER_TYPE_UAV,
        Flags: D3D12_RESOURCE_BARRIER_FLAG_NONE,
        Anonymous: D3D12_RESOURCE_BARRIER_0 {
            UAV: std::mem::ManuallyDrop::new(D3D12_RESOURCE_UAV_BARRIER { pResource: std::mem::ManuallyDrop::new(None) }),
        },
    };
    // SAFETY: an open list; slots of our heap; our buffers, kept by the list until it has run; the title's input and
    // output, live through the call and in the layouts the title hands its upscaler (`crate::dlss` `input`, `output`);
    // our heap, root signature and pipelines, live as long as the process; constants of the root signature's count.
    unsafe {
        device.CreateShaderResourceView(color, Some(&read), cpu(0));
        // The table of views: t0 the input, t1 the HIGH filters, t2 the pattern table, u0 and u1 the HIGH working
        // buffers, u2 the output. What a pass does not read gets a null view.
        let null = None::<&ID3D12Resource>;
        let filters = gpu.tables.filters.as_ref().filter(|_| full);
        let lut = gpu.tables.lut.as_ref().filter(|_| full);
        match filters {
            Some(f) => device.CreateShaderResourceView(f, Some(&structured(model.filters_len())), cpu(1)),
            None => device.CreateShaderResourceView(null, Some(&structured(1)), cpu(1)),
        }
        match lut {
            Some(l) => device.CreateShaderResourceView(l, Some(&structured(model.lut_len())), cpu(2)),
            None => device.CreateShaderResourceView(null, Some(&structured(1)), cpu(2)),
        }
        match work {
            Some(work) => {
                device.CreateUnorderedAccessView(&work.base, None::<&ID3D12Resource>, Some(&floats(elements)), cpu(3));
                device.CreateUnorderedAccessView(&work.products, None::<&ID3D12Resource>, Some(&floats(elements)), cpu(4));
            }
            None => {
                device.CreateUnorderedAccessView(null, None::<&ID3D12Resource>, Some(&floats(1)), cpu(3));
                device.CreateUnorderedAccessView(null, None::<&ID3D12Resource>, Some(&floats(1)), cpu(4));
            }
        }
        device.CreateUnorderedAccessView(output, None::<&ID3D12Resource>, Some(&store), cpu(5));
        l.SetDescriptorHeaps(&[Some(shared.views.clone())]);
        l.SetComputeRootSignature(&shared.root);
        l.SetComputeRoot32BitConstants(0, CONSTANTS, (&raw const constants).cast(), 0);
        if let Some(tab) = gpu.tables.tab.as_ref().filter(|_| full) {
            l.SetComputeRootConstantBufferView(1, tab.GetGPUVirtualAddress());
        }
        l.SetComputeRootDescriptorTable(2, D3D12_GPU_DESCRIPTOR_HANDLE { ptr: shared.gpu + u64::from(slot * shared.step) });
        // (The last frame's reads of the working buffers are done before this frame writes them.)
        l.ResourceBarrier(std::slice::from_ref(&all_uav));
        let passes = if full { &shared.pipelines[..shared.blit] } else { &shared.pipelines[shared.blit..] };
        for pipeline in passes {
            l.SetPipelineState(pipeline);
            l.Dispatch(upscale[0].div_ceil(GROUP), upscale[1].div_ceil(GROUP), 1);
            l.ResourceBarrier(std::slice::from_ref(&all_uav));
        }
    }
}


/// Records the model's passes (one for FAST, three for HIGH) into `list`: `color` (the title's input, `render` of it in use) upscaled to the `upscale`-sized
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
    let cubic = matches!(model, Loaded::Cubic);
    let stretch = if cubic {
        None // No trained filter, dimension constraints or tables to upload.
    } else if !ratio_fits(ratios) {
        Some(format!(
            "ratio {:.3} x {:.3} (render {}x{} to {}x{}) is outside {MIN_RATIO} to {MAX_RATIO}",
            ratios[0], ratios[1], render[0], render[1], upscale[0], upscale[1]
        ))
    } else if !gpu.tables_ready(model).inspect_err(|why| give_up(why.clone()))? {
        Some("the model's tables are not on the card yet".to_owned())
    } else {
        None
    };
    // Only the HIGH passes use working buffers.
    let work = match (&stretch, model) {
        (None, Loaded::High(_)) => Some(gpu.work(upscale).inspect_err(|why| give_up(why.clone()))?),
        _ => None,
    };
    if let Some(why) = &stretch {
        stretched(why);
    }
    let mode = if cubic || stretch.is_some() {
        0
    } else {
        let read = crate::mvfg::read_format(cdesc.Format);
        let mode = input_mode(read, hdr);
        if matches!(model, Loaded::Fast(_)) && desktop_fast() { fast_hdr_mode(mode, hdr, read, write) } else { mode }
    };

    let signature = (render, upscale, odesc.Format.0, stretch.is_some(), mode);
    if LAST.lock().unwrap_or_else(|e| e.into_inner()).replace(signature) != Some(signature) {
        tracing::info!(
            render = format_args!("{}x{}", render[0], render[1]),
            output = format_args!("{}x{}", upscale[0], upscale[1]),
            ratio = format_args!("{:.3} x {:.3}", ratios[0], ratios[1]),
            input_format = cdesc.Format.0,
            output_format = odesc.Format.0,
            input_mode = match mode {
                2 => "linear HDR (highlights preserved)",
                1 => "linear",
                _ if cubic || stretch.is_some() => "source",
                _ => "display-referred",
            },
            stretch_only = stretch.is_some(),
            path = match model {
                Loaded::Cubic => "cubic (Catmull-Rom, no model)",
                Loaded::Fast(_) => "fast (one pass)",
                Loaded::High(_) => "high (three passes)",
            },
            "ChanceScale: pass recorded for these sizes"
        );
        if hdr && !cubic && stretch.is_none() && mode != 2 {
            static SAID: AtomicBool = AtomicBool::new(false);
            if !SAID.swap(true, Relaxed) {
                tracing::warn!(
                    "ChanceScale: the title's context is HDR (scene-referred linear input); the model was trained on \
                     display-referred pictures, so highlights above 1.0 are clipped and the quality is not verified"
                );
            }
        }
    }

    let full = stretch.is_none();
    let l = &list.list;
    bind_and_dispatch(
        device,
        l,
        gpu,
        model,
        color,
        crate::mvfg::read_format(cdesc.Format),
        output,
        write,
        render,
        upscale,
        mode,
        full,
        work.as_deref(),
    );
    if full {
        if let Some(work) = &work {
            list.keep(&work.base);
            list.keep(&work.products);
        }
        for table in [&gpu.tables.filters, &gpu.tables.tab, &gpu.tables.lut].into_iter().flatten() {
            list.keep(table);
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
        let folder = exe.join("chancescale");
        let fast_first = vec![folder.join(FAST_FILE_NAME), folder.join(FILE_NAME)];
        assert_eq!(locate(None, Some(exe), false).unwrap(), fast_first);
        assert_eq!(locate(Some("  "), Some(exe), false).unwrap(), fast_first);
        // The quality choice puts the three-pass model's name first.
        assert_eq!(locate(None, Some(exe), true).unwrap(), vec![folder.join(FILE_NAME), folder.join(FAST_FILE_NAME)]);
        assert_eq!(locate(Some("X:/no/such/model.csm"), Some(exe), false).unwrap(), vec![PathBuf::from("X:/no/such/model.csm")]);
        // An existing folder gets the files' names.
        let dir = std::env::temp_dir();
        assert_eq!(locate(Some(dir.to_str().unwrap()), None, false).unwrap(), vec![dir.join(FAST_FILE_NAME), dir.join(FILE_NAME)]);
        assert!(locate(None, None, false).is_err());
    }

    #[test]
    fn a_file_on_disk_loads() {
        let path = std::env::temp_dir().join(format!("larp-chancescale-test-{}.csm", std::process::id()));
        std::fs::write(&path, bytes(2, [2, 3, 3], false)).unwrap();
        let loaded = load(&path);
        std::fs::remove_file(&path).unwrap();
        let Loaded::High(m) = loaded.unwrap() else { panic!("a CHSC file is a HIGH model") };
        assert_eq!((m.angles, m.filters.len(), m.verified), (2, 2 * 9 * 4 * 49, true));
        assert!(matches!(load(&path), Err(ModelError::Io(_))));
    }

    fn model() -> Model {
        parse(&bytes(2, [1, 3, 3], true)).unwrap()
    }

    // ---- the CSFR (FAST) file

    /// A CSFR file's bytes with `angles` x `strengths` x `coherences` buckets (3 x 3 x 3 edges as in the shipped
    /// model's 8 x 3 x 3), the pattern table or not, as version `version`.
    fn fast_bytes(version: u32, [angles, strengths, coherences]: [u32; 3], lut: bool) -> Vec<u8> {
        let words = angles * strengths * coherences * PHASES * 8;
        let lut_floats = if lut { LUT_KEYS as u32 * PHASES } else { 0 };
        let mut out = Vec::new();
        out.extend_from_slice(&FAST_MAGIC);
        for v in [version, SCALE, FAST_PATCH, angles, strengths, coherences, 2, 2, u32::from(lut)] {
            out.extend_from_slice(&v.to_le_bytes());
        }
        for e in [1.25f32, 4.5, 0.0, 0.0, 0.25, 0.5, 0.0, 0.0, 1.3, 2.7] {
            out.extend_from_slice(&e.to_le_bytes());
        }
        out.extend_from_slice(&words.to_le_bytes());
        out.extend_from_slice(&lut_floats.to_le_bytes());
        for i in 0..words {
            // Two small finite halves a word (0x3c00 is 1.0).
            out.extend_from_slice(&(0x3c00_0000u32 | (i & 0x3ff)).to_le_bytes());
        }
        for i in 0..lut_floats {
            out.extend_from_slice(&(i as f32 * 0.001).to_le_bytes());
        }
        if version == VERSION_HASHED {
            let hash = blake3::hash(&out);
            out.extend_from_slice(hash.as_bytes());
        }
        out
    }

    #[test]
    fn a_plain_fast_model_parses() {
        let b = fast_bytes(1, [8, 3, 3], false);
        assert_eq!(b.len(), FAST_HEADER + 72 * 32 * 4);
        let m = parse_fast(&b).unwrap();
        assert_eq!((m.angles, m.strengths, m.coherences), (8, 3, 3));
        assert_eq!(m.table.len(), 72 * 32);
        assert_eq!(m.table[5], 0x3c00_0005);
        assert!(m.lut.is_empty() && !m.verified);
        assert_eq!(m.ratio_range, [1.3, 2.7]);
        assert_eq!(m.strength_edges, [1.25, 4.5, 0.0, 0.0]);
        assert_eq!(parse_any(&b), Ok(Loaded::Fast(m)));
    }

    #[test]
    fn a_hashed_fast_model_with_a_pattern_table_parses_and_is_verified() {
        let m = parse_fast(&fast_bytes(2, [8, 3, 3], true)).unwrap();
        assert_eq!(m.lut.len(), 1_562_500);
        assert!(m.verified);
        assert_eq!(m.lut[1], 0.001);
        // A flipped byte in the body, and in the hash.
        for at in [FAST_HEADER + 10, usize::MAX] {
            let mut b = fast_bytes(2, [8, 3, 3], false);
            let at = at.min(b.len() - 1);
            b[at] ^= 1;
            assert_eq!(parse_fast(&b), Err(ModelError::BadHash));
        }
    }

    #[test]
    fn every_truncation_of_a_fast_model_is_refused() {
        for version in [1, 2] {
            let b = fast_bytes(version, [2, 3, 3], false);
            for len in 0..b.len() {
                assert!(parse_fast(&b[..len]).is_err(), "version {version}, {len} of {} bytes", b.len());
                assert!(parse_any(&b[..len]).is_err(), "version {version}, {len} of {} bytes (any)", b.len());
            }
        }
        let mut b = fast_bytes(1, [2, 3, 3], false);
        b.push(0);
        assert!(matches!(parse_fast(&b), Err(ModelError::SizeMismatch { .. })));
    }

    #[test]
    fn fast_counts_the_shader_cannot_index_are_refused() {
        // Field offsets: scale 8, patch 12, angles 16, strengths 20, coherences 24, edge counts 28 and 32, has_lut 36,
        // table words 80, pattern floats 84.
        let cases: [(usize, u32); 18] = [
            (8, 3),
            (8, 1),
            (12, 7), // the HIGH patch is not this shader's
            (12, 5),
            (16, 0),
            (16, 65),
            (16, 9), // 9 x 3 x 3 = 81 buckets: more than the constant buffer holds
            (20, 0),
            (20, 17),
            (24, 0),
            (28, 5),
            (28, 3),
            (32, 3),
            (36, 2),
            (80, 0),
            (80, u32::MAX),
            (84, 4),
            (84, u32::MAX),
        ];
        for (at, value) in cases {
            let mut b = fast_bytes(1, [8, 3, 3], false);
            set(&mut b, at, value);
            assert!(parse_fast(&b).is_err(), "field at {at} = {value}");
        }
        // Counts at the limits of the header, a file of the header only: a size error, not an allocation.
        let mut huge = fast_bytes(1, [8, 3, 3], false);
        huge.truncate(FAST_HEADER);
        set(&mut huge, 80, 72 * 32);
        assert!(matches!(parse_fast(&huge), Err(ModelError::SizeMismatch { .. })));
    }

    #[test]
    fn a_fast_model_over_the_size_limit_is_refused() {
        // The biggest the header limits allow is the 72 buckets and the pattern table: far under the file cap.
        let most = FAST_HEADER as u64 + TAB_BYTES + LUT_KEYS * u64::from(PHASES) * 4 + HASH as u64;
        assert!(most < MAX_FILE);
        assert_eq!(read_capped(std::io::repeat(7).take(MAX_FILE + 10), MAX_FILE), Err(ModelError::TooLarge(MAX_FILE + 1)));
        // A header that claims more buckets than 72 is refused before the length is looked at.
        let mut b = fast_bytes(1, [8, 3, 3], false);
        set(&mut b, 16, 16);
        assert_eq!(parse_fast(&b), Err(ModelError::BadCount("buckets", 144)));
    }

    #[test]
    fn values_that_are_not_finite_in_a_fast_model_are_refused() {
        let mut b = fast_bytes(1, [8, 3, 3], false);
        b[FAST_HEADER..FAST_HEADER + 4].copy_from_slice(&0x7c00_3c00u32.to_le_bytes()); // high half: infinity
        assert_eq!(parse_fast(&b), Err(ModelError::NotFinite("filter table")));
        let mut b = fast_bytes(1, [8, 3, 3], false);
        b[FAST_HEADER..FAST_HEADER + 4].copy_from_slice(&0x3c00_7e00u32.to_le_bytes()); // low half: NaN
        assert_eq!(parse_fast(&b), Err(ModelError::NotFinite("filter table")));
        // The nine taps are the halves 0 to 8 of the eight words of a (bucket, phase): word 4's low half is the last tap
        // read; its high half and the words 5 to 7 are padding the shader never reads.
        let mut b = fast_bytes(1, [8, 3, 3], false);
        b[FAST_HEADER + 4..FAST_HEADER + 8].copy_from_slice(&0x3c00_7c00u32.to_le_bytes()); // halves 2, 3
        assert!(parse_fast(&b).is_err());
        let mut b = fast_bytes(1, [8, 3, 3], false);
        b[FAST_HEADER + 16..FAST_HEADER + 20].copy_from_slice(&0x7c00_3c00u32.to_le_bytes()); // high half (padding) infinite
        assert!(parse_fast(&b).is_ok(), "the 10th half onward is padding");
        let mut b = fast_bytes(1, [8, 3, 3], false);
        b[40..44].copy_from_slice(&f32::INFINITY.to_le_bytes());
        assert_eq!(parse_fast(&b), Err(ModelError::NotFinite("edges")));
        let mut b = fast_bytes(1, [8, 3, 3], false);
        b[72..76].copy_from_slice(&f32::NAN.to_le_bytes());
        assert_eq!(parse_fast(&b), Err(ModelError::NotFinite("ratio range")));
        let mut b = fast_bytes(1, [8, 3, 3], false);
        b[76..80].copy_from_slice(&1.0f32.to_le_bytes()); // high below low
        assert!(matches!(parse_fast(&b), Err(ModelError::BadCount("ratio range", _))));
        let mut b = fast_bytes(1, [8, 3, 3], true);
        let last = b.len() - 4;
        b[last..].copy_from_slice(&f32::NEG_INFINITY.to_le_bytes());
        assert_eq!(parse_fast(&b), Err(ModelError::NotFinite("pattern table")));
    }

    #[test]
    fn the_kinds_are_told_apart_by_their_magic() {
        assert!(matches!(parse_any(&bytes(1, [1, 3, 3], false)), Ok(Loaded::High(_))));
        assert!(matches!(parse_any(&fast_bytes(1, [8, 3, 3], false)), Ok(Loaded::Fast(_))));
        // Each parser takes only its own magic.
        assert_eq!(parse(&fast_bytes(1, [8, 3, 3], false)), Err(ModelError::BadMagic));
        assert_eq!(parse_fast(&bytes(1, [1, 3, 3], false)), Err(ModelError::BadMagic));
        let mut b = fast_bytes(1, [8, 3, 3], false);
        b[0] = b'X';
        assert_eq!(parse_any(&b), Err(ModelError::BadMagic));
        assert_eq!(parse_any(&[]), Err(ModelError::TooShort(0)));
        assert_eq!(parse_any(b"CSF"), Err(ModelError::TooShort(3)));
    }

    #[test]
    fn a_fast_file_on_disk_loads() {
        let path = std::env::temp_dir().join(format!("larp-chancescale-fast-test-{}.csfr", std::process::id()));
        std::fs::write(&path, fast_bytes(2, [2, 3, 3], false)).unwrap();
        let loaded = load(&path);
        std::fs::remove_file(&path).unwrap();
        let Loaded::Fast(m) = loaded.unwrap() else { panic!("a CSFR file is a FAST model") };
        assert_eq!((m.angles, m.table.len(), m.verified), (2, 2 * 9 * 32, true));
    }

    #[test]
    fn the_quality_variable_asks_for_high_only_by_name() {
        assert!(!quality_high(None) && !quality_high(Some("")) && !quality_high(Some("fast")) && !quality_high(Some("low")));
        for v in ["high", " HIGH ", "High"] {
            assert!(quality_high(Some(v)), "{v:?}");
        }
    }

    #[test]
    fn a_models_shape_gives_the_constants_of_either_kind() {
        let fast = parse_fast(&fast_bytes(1, [8, 3, 3], true)).unwrap();
        let p = params(&fast.shape(), [848, 480], [1280, 720], 1);
        assert_eq!((p.angles, p.strengths, p.coherences, p.use_lut, p.in_mode), (8, 3, 3, 1, 1));
        assert_eq!((p.strength_edge_count, p.coherence_edge_count), (2, 2));
        assert_eq!(Loaded::Fast(fast).filters_len(), 0);
    }

    /// The constant buffer's size in Rust and the shader's `Tab` declaration say the same.
    #[test]
    fn the_filter_table_is_the_constant_buffer_the_shader_declares() {
        assert!(FAST_SOURCE.contains(&format!("#define NB_MAX {FAST_BUCKETS}")));
        assert!(FAST_SOURCE.contains("uint4 TabC[NB_MAX * 8];"));
        assert!(FAST_SOURCE.contains("register(b1)"));
        // 72 buckets x 4 phases x 2 uint4 of 16 bytes.
        assert_eq!(TAB_BYTES, 72 * 4 * 2 * 16);
        assert_eq!(TAB_WORDS * 4, 9216);
        // One more bucket than the shader declares would read past the buffer.
        assert_eq!(FAST_BUCKETS * PHASES * 8, 2304);
        assert!(FAST_SOURCE.contains("[numthreads(16, 16, 1)]\nvoid CSFR(") || FAST_SOURCE.contains("[numthreads(16, 16, 1)]\r\nvoid CSFR("));
        assert_eq!(GROUP, 16);
        // Root signature: 24 constants + 2 (view) + 1 (table) DWORDs, the limit is 64.
        const { assert!(CONSTANTS + 2 + 1 < 65) };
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
        // Both shaders (HIGH and FAST) declare the same cbuffer.
        for source in [SOURCE, FAST_SOURCE] {
            let block = &source[source.find("cbuffer Params").unwrap()..];
            let block = &block[..block.find("};").unwrap()];
            let mut last = 0;
            for (offset, want, name) in at {
                assert_eq!(offset, want, "{name}");
                let found = block.find(&format!("{name};")).unwrap_or_else(|| panic!("{name} is not in the shader's cbuffer"));
                assert!(found >= last, "{name} is out of order in the shader's cbuffer");
                last = found;
            }
        }
        for entry in ["CSBase", "CSGrad", "CSApply", "CSBlit"] {
            assert!(SOURCE.contains(&format!("void {entry}(")), "{entry}");
        }
        assert!(FAST_SOURCE.contains("void CSFR("));
    }

    /// The compiler the pass uses at run time (`crate::host::compile`, `D3DCompile`), on the shader as embedded.
    #[test]
    fn the_shader_compiles_for_all_entries_at_cs_5_1() {
        for (source, entry) in HIGH_PASSES.into_iter().chain(FAST_PASSES).chain(FAST_HDR_PASSES).chain(CUBIC_PASSES).chain(CLEAN_FAST).chain(CLEAN_CUBIC) {
            let code = crate::host::compile(source, entry, windows::core::s!("cs_5_1"));
            let name = unsafe { entry.to_string() }.unwrap();
            let code = code.unwrap_or_else(|e| panic!("{name}: {e}"));
            assert!(code.len() > 1000 && &code[..4] == b"DXBC", "{name}: {} bytes", code.len());
        }
    }

    /// The root signature and the pipelines of both paths on a real device (the machine's adapter; skipped with none): the
    /// shader's registers fit the root signature's table.
    #[test]
    fn the_root_signature_and_the_pipelines_are_made_on_a_device() {
        let mut device: Option<ID3D12Device> = None;
        // SAFETY: plain device creation on the default adapter.
        if unsafe { D3D12CreateDevice(None::<&windows::core::IUnknown>, windows::Win32::Graphics::Direct3D::D3D_FEATURE_LEVEL_11_0, &mut device) }.is_err() {
            eprintln!("no D3D12 device: skipped");
            return;
        }
        let device = device.unwrap();
        for passes in [&HIGH_PASSES[..], &FAST_PASSES[..], &FAST_HDR_PASSES[..], &CUBIC_PASSES[..], &CLEAN_FAST[..], &CLEAN_CUBIC[..]] {
            let shared = Shared::new(&device, passes).unwrap_or_else(|e| panic!("{e}"));
            assert_eq!(shared.pipelines.len(), passes.len());
            assert_eq!(shared.blit, passes.len() - 1);
        }
    }

    #[test]
    fn the_constants_hold_the_ratios_the_model_and_the_scale_of_the_pictures() {
        let p = params(&model().shape(), [640, 368], [1280, 720], 0);
        assert_eq!((p.out_size, p.in_size), ([1280, 720], [640, 368]));
        assert_eq!(p.ratio, [2.0, 720.0 / 368.0]);
        assert_eq!((p.angles, p.strengths, p.coherences, p.use_lut), (1, 3, 3, 1));
        assert_eq!((p.strength_edge_count, p.coherence_edge_count), (2, 2));
        assert_eq!((p.in_scale, p.out_scale, p.in_mode), (255.0, 1.0 / 255.0, 0));
        let plain = parse(&bytes(1, [1, 3, 3], false)).unwrap();
        assert_eq!(params(&plain.shape(), [848, 480], [1280, 720], 1).use_lut, 0);
        assert_eq!(params(&plain.shape(), [848, 480], [1280, 720], 1).in_mode, 1);
    }

    #[test]
    fn model_accepts_the_exact_f32_endpoint_only() {
        let edge = 0.8_f32;
        assert!(scale_refused_for(f64::from(edge), false).is_none());
        assert!(ratio_fits(ratios([1536, 864], [1920, 1080])));
        for scale in [edge.next_up(), 0.8001, 0.9, 1.0] {
            assert!(scale_refused_for(f64::from(scale), false).is_some());
        }
    }

    #[test]
    fn cubic_is_only_for_an_explicit_fast_ninety_percent() {
        assert!(cubic_requested(Some("0.90"), false));
        assert!(!cubic_requested(Some("0.9"), true));
        for text in [None, Some("0.8"), Some("0.8001"), Some("0.90001"), Some("native"), Some("1")] {
            assert!(!cubic_requested(text, false));
        }
        assert!(scale_refused_for(f64::from(0.9_f32), true).is_none());
        assert!(scale_refused_for(1.0, true).is_some());
        assert!(!ratio_fits(ratios([1728, 976], [1920, 1080])));
        assert_eq!((Loaded::Cubic.filters_len(), Loaded::Cubic.lut_len()), (0, 0));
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
    fn fast_hdr_preserves_only_linear_hdr_with_half_float_views() {
        let f = DXGI_FORMAT_R16G16B16A16_FLOAT;
        let u = DXGI_FORMAT_R8G8B8A8_UNORM;
        assert_eq!(fast_hdr_mode(1, true, f, f), 2);
        assert_eq!(fast_hdr_mode(0, true, f, f), 0);
        assert_eq!(fast_hdr_mode(1, false, f, f), 1);
        assert_eq!(fast_hdr_mode(1, true, u, f), 1);
        assert_eq!(fast_hdr_mode(1, true, f, u), 1);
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
        let path = locate(std::env::var("LARP_CHANCESCALE_PATH").ok().as_deref(), None, false).unwrap().remove(0);
        let m = load(&path).unwrap();
        let s = m.shape();
        println!(
            "{}: {} model, {}x{}x{} buckets, {} filter floats, {} table floats, verified {}",
            path.display(),
            if matches!(m, Loaded::Fast(_)) { "FAST" } else { "HIGH" },
            s.angles,
            s.strengths,
            s.coherences,
            m.filters_len(),
            m.lut_len(),
            m.verified()
        );
    }
}

/// The FAST pass on a real D3D12 device, headless: the model's tables uploaded as the engine uploads them, the input
/// picture (UNORM8 RGBA) copied to a texture, `bind_and_dispatch` (the production dispatch) over an output of float
/// RGBA, the output read back and compared with the numpy reference written by
/// `tools/chancescale/make_engine_reference.py`. Runs when `LARP_TEST_DATA` (that script's folder) and
/// `LARP_CHANCESCALE_PATH` (the FAST model file) are set and a D3D12 adapter exists; otherwise it says why and passes.
/// `cargo test -p larp-gpu chancescale_fast_matches_reference -- --nocapture`
#[cfg(test)]
mod gpu_tests {
    use super::*;
    use std::ffi::c_void;
    use std::time::Duration;
    use windows::core::Interface;

    const CASES: [&str; 3] = ["x2", "inexact", "ratio_1_95"];

    /// A buffer of `bytes` in `heap` (no host bookkeeping).
    fn raw_buffer(device: &ID3D12Device, heap: D3D12_HEAP_TYPE, bytes: u64, state: D3D12_RESOURCE_STATES) -> ID3D12Resource {
        let heap = D3D12_HEAP_PROPERTIES { Type: heap, ..Default::default() };
        let desc = D3D12_RESOURCE_DESC {
            Dimension: D3D12_RESOURCE_DIMENSION_BUFFER,
            Width: bytes.max(4),
            Height: 1,
            DepthOrArraySize: 1,
            MipLevels: 1,
            Format: DXGI_FORMAT_UNKNOWN,
            SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
            Layout: D3D12_TEXTURE_LAYOUT_ROW_MAJOR,
            ..Default::default()
        };
        let mut made: Option<ID3D12Resource> = None;
        // SAFETY: plain creation of a committed buffer.
        unsafe { device.CreateCommittedResource(&heap, D3D12_HEAP_FLAG_NONE, &desc, state, None, &mut made) }.expect("a buffer");
        made.expect("a buffer")
    }

    /// A 2D texture (default heap).
    fn texture(device: &ID3D12Device, w: u32, h: u32, format: DXGI_FORMAT, flags: D3D12_RESOURCE_FLAGS, state: D3D12_RESOURCE_STATES) -> ID3D12Resource {
        let heap = D3D12_HEAP_PROPERTIES { Type: D3D12_HEAP_TYPE_DEFAULT, ..Default::default() };
        let desc = D3D12_RESOURCE_DESC {
            Dimension: D3D12_RESOURCE_DIMENSION_TEXTURE2D,
            Width: u64::from(w),
            Height: h,
            DepthOrArraySize: 1,
            MipLevels: 1,
            Format: format,
            SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
            Flags: flags,
            ..Default::default()
        };
        let mut made: Option<ID3D12Resource> = None;
        // SAFETY: plain creation of a committed texture.
        unsafe { device.CreateCommittedResource(&heap, D3D12_HEAP_FLAG_NONE, &desc, state, None, &mut made) }.expect("a texture");
        made.expect("a texture")
    }

    /// Row pitch of a copy: a multiple of 256 bytes.
    fn pitch(width: u32, bytes_per_pixel: u32) -> u32 {
        (width * bytes_per_pixel).div_ceil(256) * 256
    }

    /// One list of ours, its allocator, the queue and the fence the lists are waited on with.
    struct Lists {
        queue: ID3D12CommandQueue,
        alloc: ID3D12CommandAllocator,
        list: ID3D12GraphicsCommandList,
        fence: ID3D12Fence,
        value: u64,
    }

    impl Lists {
        fn new(device: &ID3D12Device) -> Lists {
            // SAFETY: plain creation of the queue, allocator, list and fence of a fresh device.
            unsafe {
                let queue: ID3D12CommandQueue = device
                    .CreateCommandQueue(&D3D12_COMMAND_QUEUE_DESC { Type: D3D12_COMMAND_LIST_TYPE_DIRECT, ..Default::default() })
                    .expect("a queue");
                let alloc: ID3D12CommandAllocator = device.CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT).expect("an allocator");
                let list: ID3D12GraphicsCommandList = device
                    .CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT, &alloc, None)
                    .expect("a list");
                // A new list is open: closed, so the allocator can be reset before the first run.
                list.Close().expect("close the new list");
                let fence: ID3D12Fence = device.CreateFence(0, D3D12_FENCE_FLAG_NONE).expect("a fence");
                Lists { queue, alloc, list, fence, value: 0 }
            }
        }

        /// Records with `record`, sends the list and waits until the GPU has run it.
        fn run(&mut self, record: impl FnOnce(&ID3D12GraphicsCommandList)) {
            // SAFETY: the allocator and list are idle (the last run was waited on); the list is closed before it is sent.
            unsafe {
                self.alloc.Reset().expect("reset the allocator");
                self.list.Reset(&self.alloc, None).expect("reset the list");
                record(&self.list);
                self.list.Close().expect("close the list");
                let lists = [Some(self.list.cast::<ID3D12CommandList>().expect("a command list"))];
                self.queue.ExecuteCommandLists(&lists);
                self.value += 1;
                self.queue.Signal(&self.fence, self.value).expect("signal the fence");
            }
            while unsafe { self.fence.GetCompletedValue() } < self.value {
                std::thread::sleep(Duration::from_millis(1));
            }
        }
    }

    /// An upload buffer holding `data` (mapped only while it is copied).
    fn upload(device: &ID3D12Device, data: &[u8]) -> ID3D12Resource {
        let buffer = raw_buffer(device, D3D12_HEAP_TYPE_UPLOAD, data.len() as u64, D3D12_RESOURCE_STATE_GENERIC_READ);
        let mut mapped: *mut c_void = std::ptr::null_mut();
        // SAFETY: an upload buffer of `data.len()` bytes, mapped whole and written in bounds, then unmapped.
        unsafe {
            buffer.Map(0, None, Some(&mut mapped)).expect("map the upload buffer");
            std::ptr::copy_nonoverlapping(data.as_ptr(), mapped.cast::<u8>(), data.len());
            buffer.Unmap(0, None);
        }
        buffer
    }

    /// The engine's FAST tables on the card, as `Gpu::tables_ready` leaves them once the copy has passed.
    fn gpu_with_tables(device: &ID3D12Device, lists: &mut Lists, model: &Loaded) -> Gpu {
        let Loaded::Fast(m) = model else { panic!("the FAST test needs a FAST model") };
        let shared = Shared::new(device, &FAST_PASSES).unwrap_or_else(|e| panic!("{e}"));
        let mut words = m.table.clone();
        words.resize(TAB_WORDS, 0);
        let tab = raw_buffer(device, D3D12_HEAP_TYPE_DEFAULT, TAB_BYTES, D3D12_RESOURCE_STATE_COPY_DEST);
        let tab_up = upload(device, bytes_of(&words));
        let lut = (!m.lut.is_empty()).then(|| raw_buffer(device, D3D12_HEAP_TYPE_DEFAULT, m.lut.len() as u64 * 4, D3D12_RESOURCE_STATE_COPY_DEST));
        let lut_up = upload(device, bytes_of(&m.lut));
        lists.run(|l| {
            // SAFETY: an open list; the buffers are live until the run has been waited on (they are returned with the Gpu).
            unsafe {
                l.CopyBufferRegion(&tab, 0, &tab_up, 0, TAB_BYTES);
                let mut moved = vec![transition(&tab, D3D12_RESOURCE_STATE_COPY_DEST, D3D12_RESOURCE_STATE_VERTEX_AND_CONSTANT_BUFFER)];
                if let Some(lut) = &lut {
                    l.CopyBufferRegion(lut, 0, &lut_up, 0, m.lut.len() as u64 * 4);
                    moved.push(transition(lut, D3D12_RESOURCE_STATE_COPY_DEST, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE));
                }
                l.ResourceBarrier(&moved);
            }
        });
        Gpu {
            shared: Arc::new(shared),
            tables: Tables { filters: None, tab: Some(tab), lut, upload: Mutex::new(Staging { state: Upload::Done, sent: None }) },
            work: Mutex::new(None),
        }
    }

    /// Mean, max and the share over 0.5 of |got - want| over the RGB values, in 0..255.
    fn compare(got: &[f32], want: &[f32]) -> (f64, f64, f64) {
        let mut sum = 0.0f64;
        let mut max = 0.0f64;
        let mut over = 0usize;
        for (g, w) in got.iter().zip(want) {
            let d = (f64::from(*g) - f64::from(*w)).abs();
            sum += d;
            max = max.max(d);
            over += usize::from(d > 0.5);
        }
        let n = got.len() as f64;
        (sum / n, max, over as f64 / n)
    }

    #[test]
    fn chancescale_fast_matches_reference() {
        let Ok(dir) = std::env::var("LARP_TEST_DATA") else {
            eprintln!("LARP_TEST_DATA not set (the folder of make_engine_reference.py): skipped");
            return;
        };
        let Ok(model_path) = std::env::var("LARP_CHANCESCALE_PATH") else {
            eprintln!("LARP_CHANCESCALE_PATH not set (the FAST model file): skipped");
            return;
        };
        let mut device: Option<ID3D12Device> = None;
        // SAFETY: plain device creation on the default adapter.
        if unsafe { D3D12CreateDevice(None::<&windows::core::IUnknown>, windows::Win32::Graphics::Direct3D::D3D_FEATURE_LEVEL_11_0, &mut device) }.is_err() {
            eprintln!("no D3D12 device: skipped");
            return;
        }
        let device = device.expect("a device");
        let model = load(Path::new(&model_path)).unwrap_or_else(|e| panic!("{e}"));
        let mut lists = Lists::new(&device);
        let gpu = gpu_with_tables(&device, &mut lists, &model);
        let read = crate::mvfg::read_format(DXGI_FORMAT_R8G8B8A8_UNORM);
        let write = crate::mvfg::write_format(DXGI_FORMAT_R32G32B32A32_FLOAT);
        let mode = input_mode_by_format(read, false).0;
        for name in CASES {
            let dims = std::fs::read_to_string(format!("{dir}/{name}.txt")).expect("the case's dims");
            let d: Vec<u32> = dims.split_whitespace().map(|v| v.parse().expect("a number")).collect();
            let (render, upscale) = ([d[0], d[1]], [d[2], d[3]]);
            let input = std::fs::read(format!("{dir}/{name}.in")).expect("the input");
            let want: Vec<f32> = std::fs::read(format!("{dir}/{name}.exp"))
                .expect("the expected output")
                .chunks_exact(4)
                .map(|b| f32::from_le_bytes([b[0], b[1], b[2], b[3]]))
                .collect();
            assert_eq!(input.len(), (render[0] * render[1] * 4) as usize);
            assert_eq!(want.len(), (upscale[0] * upscale[1] * 3) as usize);

            // The picture: rows padded to the copy's pitch.
            let in_pitch = pitch(render[0], 4);
            let mut padded = vec![0u8; (in_pitch * render[1]) as usize];
            for y in 0..render[1] as usize {
                let row = &input[y * render[0] as usize * 4..][..render[0] as usize * 4];
                padded[y * in_pitch as usize..][..row.len()].copy_from_slice(row);
            }
            let color = texture(&device, render[0], render[1], DXGI_FORMAT_R8G8B8A8_UNORM, D3D12_RESOURCE_FLAG_NONE, D3D12_RESOURCE_STATE_COPY_DEST);
            let picture = upload(&device, &padded);
            lists.run(|l| {
                let to = D3D12_TEXTURE_COPY_LOCATION {
                    pResource: std::mem::ManuallyDrop::new(Some(color.clone())),
                    Type: D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX,
                    Anonymous: D3D12_TEXTURE_COPY_LOCATION_0 { SubresourceIndex: 0 },
                };
                let from = D3D12_TEXTURE_COPY_LOCATION {
                    pResource: std::mem::ManuallyDrop::new(Some(picture.clone())),
                    Type: D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT,
                    Anonymous: D3D12_TEXTURE_COPY_LOCATION_0 {
                        PlacedFootprint: D3D12_PLACED_SUBRESOURCE_FOOTPRINT {
                            Offset: 0,
                            Footprint: D3D12_SUBRESOURCE_FOOTPRINT {
                                Format: DXGI_FORMAT_R8G8B8A8_UNORM,
                                Width: render[0],
                                Height: render[1],
                                Depth: 1,
                                RowPitch: in_pitch,
                            },
                        },
                    },
                };
                // SAFETY: an open list; both resources live until the run is waited on.
                unsafe {
                    l.CopyTextureRegion(&to, 0, 0, 0, &from, None);
                    l.ResourceBarrier(&[transition(&color, D3D12_RESOURCE_STATE_COPY_DEST, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE)]);
                }
            });
            let output = texture(
                &device,
                upscale[0],
                upscale[1],
                DXGI_FORMAT_R32G32B32A32_FLOAT,
                D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS,
                D3D12_RESOURCE_STATE_UNORDERED_ACCESS,
            );
            let out_pitch = pitch(upscale[0], 16);
            let readback = raw_buffer(&device, D3D12_HEAP_TYPE_READBACK, u64::from(out_pitch * upscale[1]), D3D12_RESOURCE_STATE_COPY_DEST);
            lists.run(|l| {
                bind_and_dispatch(&device, l, &gpu, &model, &color, read, &output, write, render, upscale, mode, true, None);
                let to = D3D12_TEXTURE_COPY_LOCATION {
                    pResource: std::mem::ManuallyDrop::new(Some(readback.clone())),
                    Type: D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT,
                    Anonymous: D3D12_TEXTURE_COPY_LOCATION_0 {
                        PlacedFootprint: D3D12_PLACED_SUBRESOURCE_FOOTPRINT {
                            Offset: 0,
                            Footprint: D3D12_SUBRESOURCE_FOOTPRINT {
                                Format: DXGI_FORMAT_R32G32B32A32_FLOAT,
                                Width: upscale[0],
                                Height: upscale[1],
                                Depth: 1,
                                RowPitch: out_pitch,
                            },
                        },
                    },
                };
                let from = D3D12_TEXTURE_COPY_LOCATION {
                    pResource: std::mem::ManuallyDrop::new(Some(output.clone())),
                    Type: D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX,
                    Anonymous: D3D12_TEXTURE_COPY_LOCATION_0 { SubresourceIndex: 0 },
                };
                // SAFETY: an open list; the output is in the state the dispatch leaves it in (unordered access).
                unsafe {
                    l.ResourceBarrier(&[transition(&output, D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_COPY_SOURCE)]);
                    l.CopyTextureRegion(&to, 0, 0, 0, &from, None);
                }
            });
            // Read the output back: RGBA floats in 0..1 (the shader stores rgb * OutScale), so 255 * value.
            let mut got = Vec::with_capacity(want.len());
            let mut mapped: *mut c_void = std::ptr::null_mut();
            // SAFETY: the readback buffer is mapped whole, read in bounds for its rows, and unmapped.
            unsafe {
                readback.Map(0, None, Some(&mut mapped)).expect("map the readback");
                let bytes = std::slice::from_raw_parts(mapped.cast::<u8>(), (out_pitch * upscale[1]) as usize);
                for y in 0..upscale[1] as usize {
                    let row = &bytes[y * out_pitch as usize..];
                    for x in 0..upscale[0] as usize {
                        for c in 0..3 {
                            let at = (x * 4 + c) * 4;
                            got.push(255.0 * f32::from_le_bytes([row[at], row[at + 1], row[at + 2], row[at + 3]]));
                        }
                    }
                }
                readback.Unmap(0, None);
            }
            let (mean, max, over) = compare(&got, &want);
            eprintln!(
                "ChanceScale FAST {name}: {}x{} -> {}x{}: mean abs diff {mean:.5} (of 255), max {max:.4}, share over 0.5 {:.6}",
                render[0], render[1], upscale[0], upscale[1], over
            );
            assert!(mean < 0.05, "{name}: mean abs diff {mean} over the 0.05 gate (max {max}, share over 0.5 {over})");
        }
    }
}
