//! ChanceScale: a counted spatial upscaler (no neural network) as a fourth answer to the title's FidelityFX upscaler
//! ([`crate::dlss::CHANCE`]). The shader is `shaders/chancescale/chancescale_ratio.hlsl` (three compute passes; see its
//! README), the model a flat file ([`Model`]) made by `tools/chancescale/export_model.py` from a ChanceLM model trained
//! on mixed ratios.
//!
//! This part is the model's file: where it is looked for ([`locate`]), and its reading ([`parse`]), which trusts nothing
//! in the file: the header is checked against what the shader can index before any count is used to size anything.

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
    MODEL.get_or_init(|| read_model()).as_ref().map(|(m, _)| m).map_err(String::as_str)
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

    /// With `LARP_CHANCESCALE_PATH` at a model made by the exporter: `cargo test -p larp-gpu chancescale -- --ignored`.
    #[test]
    #[ignore = "needs a model file"]
    fn the_real_model_loads() {
        let path = locate(std::env::var("LARP_CHANCESCALE_PATH").ok().as_deref(), None).unwrap();
        let m = load(&path).unwrap();
        println!("{}: {}x{}x{} buckets, {} filter floats, {} table floats, verified {}", path.display(), m.angles, m.strengths, m.coherences, m.filters.len(), m.lut.len(), m.verified);
    }
}
