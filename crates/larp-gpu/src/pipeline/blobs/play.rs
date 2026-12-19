//! Optional local copy of less common native pipeline blobs. Built by an
//! explicit preload only, never on a frame thread. Each file covers one of
//! the original 256 shards. Only small tables stay in RAM after the menu.
//!
//! The package, full adapter/driver/PIX directory, key, size and write time
//! are authoritative. Reconcile at startup using directory enumeration,
//! before the disk goes idle. Never guess a driver or use a legacy folder.
//! The normal disk path handles all misses and refusals.
use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs::{File, Metadata};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering::Relaxed};
use std::sync::{Arc, OnceLock, RwLock};
use std::time::{Duration, Instant, UNIX_EPOCH};

use super::{HEADER, canonical_hex, create_temp, path_of};

const FOLDER: &str = "samogon-play-v1";
const MAGIC: &[u8; 8] = b"SAMPLAY1";
// Shards with rejected sources carry their exact stamps in the same atomic
// publication. Clean shards still use v1, including after a successful repair.
const REPAIR_MAGIC: &[u8; 8] = b"SAMPLAY2";
const REJECTED: u32 = 1 << 31;
const MAX_FILE: u64 = 64 << 20;
const MAX_ALL: u64 = 3 << 30;
const MAX_KEYS: usize = 131_072;
const MAX_SHARD: usize = 2_048;
const MAX_BLOB: u64 = 16 << 20;
// Only an explicit preload rechecks proven damage, never gaps in the index.
const MAX_RECHECK: usize = 4096;
const RESERVE: u64 = 5 << 30;
const HEAD: usize = 8 + 32 + 4;
const RECORD: usize = 32 + 4 + 8 + 16;
const HASH: usize = 32;
type Key = [u8; 32];

#[derive(Copy, Clone, PartialEq, Eq, Debug)]
struct Stamp {
    len: u32,
    time: u64,
}

#[derive(Copy, Clone, Debug)]
struct Entry {
    stamp: Stamp,
    offset: u32,
    digest: [u8; 16],
}

#[derive(Copy, Clone, Debug)]
enum Row {
    Blob(Entry),
    Rejected(Stamp),
}

fn plain(m: &Metadata) -> bool {
    use std::os::windows::fs::MetadataExt;
    // Includes junctions and links. Packaging always works under our own
    // folder and only opens regular entries inside the active source tree.
    m.file_attributes() & 0x400 == 0
}

fn directory(path: &Path) -> bool {
    path.symlink_metadata()
        .is_ok_and(|m| m.is_dir() && plain(&m))
}

fn stamp(m: &Metadata) -> Option<Stamp> {
    let len = m.len().checked_sub(HEADER as u64)?;
    if !plain(m) || !m.is_file() || !(1..=MAX_BLOB).contains(&len) {
        return None;
    }
    let time = m
        .modified()
        .ok()?
        .duration_since(UNIX_EPOCH)
        .ok()?
        .as_nanos()
        .try_into()
        .ok()?;
    Some(Stamp {
        len: len as u32,
        time,
    })
}

fn key(name: &str) -> Option<Key> {
    let k = Key::try_from(name.as_bytes()).ok()?;
    canonical_hex(&k).then_some(k)
}

fn scope(dir: &Path, prefix: &str) -> blake3::Hash {
    blake3::hash(dir.join(prefix).as_os_str().as_encoded_bytes())
}

fn invalid() -> io::Error {
    io::ErrorKind::InvalidData.into()
}

fn sources(dir: &Path, prefix: &str) -> io::Result<BTreeMap<Key, Stamp>> {
    let folder = dir.join(prefix);
    let mut keys = BTreeMap::new();
    if !directory(&folder) {
        return Ok(keys);
    }
    for f in std::fs::read_dir(&folder)? {
        let f = f?;
        let file_name = f.file_name();
        let name = file_name.as_encoded_bytes();
        if name.len() != 30 || !canonical_hex(name) {
            continue;
        }
        let Some(info) = f.metadata().ok().as_ref().and_then(stamp) else {
            continue;
        };
        let mut k = [0; 32];
        k[..2].copy_from_slice(prefix.as_bytes());
        k[2..].copy_from_slice(name);
        if keys.len() >= MAX_SHARD {
            return Err(invalid());
        }
        keys.insert(k, info);
    }
    Ok(keys)
}

fn index(file: &mut File, dir: &Path, prefix: &str) -> io::Result<BTreeMap<Key, Row>> {
    let len = file.metadata()?.len();
    if !(HEAD as u64 + HASH as u64..=MAX_FILE).contains(&len) {
        return Err(invalid());
    }
    let mut head = [0u8; HEAD];
    file.read_exact(&mut head)?;
    let count = u32::from_le_bytes(head[40..].try_into().unwrap()) as usize;
    let repair = &head[..8] == REPAIR_MAGIC;
    if (!repair && &head[..8] != MAGIC)
        || &head[8..40] != scope(dir, prefix).as_bytes()
        || !(1..=MAX_SHARD).contains(&count)
    {
        return Err(invalid());
    }
    let mut offset = (HEAD + count * RECORD + HASH) as u64;
    if offset > len || (offset == len && !repair) {
        return Err(invalid());
    }
    let mut bytes = vec![0u8; count * RECORD];
    let mut hash = [0u8; HASH];
    file.read_exact(&mut bytes)?;
    file.read_exact(&mut hash)?;
    if hash
        != *blake3::Hasher::new()
            .update(&head)
            .update(&bytes)
            .finalize()
            .as_bytes()
    {
        return Err(invalid());
    }
    let mut map = BTreeMap::new();
    let mut has_rejections = false;
    for row in bytes.chunks_exact(RECORD) {
        let k: Key = row[..32].try_into().unwrap();
        let size = u32::from_le_bytes(row[32..36].try_into().unwrap());
        let stamp = Stamp {
            len: size & !REJECTED,
            time: u64::from_le_bytes(row[36..44].try_into().unwrap()),
        };
        if !canonical_hex(&k)
            || &k[..2] != prefix.as_bytes()
            || !(1..=MAX_BLOB).contains(&u64::from(stamp.len))
        {
            return Err(invalid());
        }
        let digest: [u8; 16] = row[44..].try_into().unwrap();
        let record = if size & REJECTED != 0 {
            if !repair || digest != [0; 16] {
                return Err(invalid());
            }
            has_rejections = true;
            Row::Rejected(stamp)
        } else {
            let entry = Entry { stamp, offset: offset as u32, digest };
            offset += u64::from(stamp.len);
            Row::Blob(entry)
        };
        if offset > len || map.insert(k, record).is_some() {
            return Err(invalid());
        }
    }
    if offset != len || repair != has_rejections {
        return Err(invalid());
    }
    Ok(map)
}

fn get(file: &mut File, entry: Entry) -> io::Result<Option<Arc<[u8]>>> {
    file.seek(SeekFrom::Start(u64::from(entry.offset)))?;
    let mut bytes = vec![0u8; entry.stamp.len as usize];
    file.read_exact(&mut bytes)?;
    Ok((blake3::hash(&bytes).as_bytes()[..16] == entry.digest).then(|| Arc::from(bytes)))
}

// Ok(None) is a bad header or digest of a stable source. A failed read
// or a concurrent replacement never asks the driver to rebuild a pipeline.
fn source(dir: &Path, k: &Key, expected: Stamp) -> io::Result<Option<Arc<[u8]>>> {
    let path = path_of(dir, std::str::from_utf8(k).map_err(|_| invalid())?);
    if stamp(&path.symlink_metadata()?) != Some(expected) {
        return Err(invalid());
    }
    let mut file = File::open(&path)?;
    let mut header = [0u8; HEADER];
    file.read_exact(&mut header)?;
    let bytes = if &header[..8] == super::TAG && header[8..16] == u64::from(expected.len).to_le_bytes() {
        let entry = Entry {
            stamp: expected,
            offset: HEADER as u32,
            digest: header[16..].try_into().unwrap(),
        };
        get(&mut file, entry)?
    } else {
        None
    };
    if stamp(&file.metadata()?) != Some(expected)
        || (bytes.is_none() && stamp(&path.symlink_metadata()?) != Some(expected))
    {
        return Err(invalid());
    }
    Ok(bytes)
}

fn open(path: &Path) -> io::Result<File> {
    let m = path.symlink_metadata()?;
    if !plain(&m) || !m.is_file() || m.len() > MAX_FILE {
        return Err(invalid());
    }
    File::open(path)
}

// Full mode used to enumerate each HDD directory twice on a cold launch:
// once for the manifest, then for comparison with the local index. Share
// per-directory initialization with the worker that gets there first.
// Owned by Store::warm_index. Never used after HOLD or when publishing a
// new copy after repairs, where current source stamps must be read again.
pub(super) struct Snapshot {
    dir: OnceLock<PathBuf>,
    shards: [OnceLock<Option<BTreeMap<Key, Stamp>>>; 256],
    progress: std::sync::Mutex<ScanProgress>,
}

struct ScanProgress {
    last: Instant,
    scans: usize,
    entries: usize,
    reported: bool,
}

impl ScanProgress {
    fn record(&mut self, added: usize, now: Instant) -> bool {
        self.scans += 1;
        self.entries += added;
        if now.duration_since(self.last) >= Duration::from_secs(2) || (self.reported && self.scans == 256) {
            self.last = now;
            self.reported = true;
            return true;
        }
        false
    }
}

impl Snapshot {
    pub(super) fn new() -> Self {
        Self {
            dir: OnceLock::new(),
            shards: [const { OnceLock::new() }; 256],
            progress: std::sync::Mutex::new(ScanProgress {
                last: Instant::now(),
                scans: 0,
                entries: 0,
                reported: false,
            }),
        }
    }

    fn shard(&self, dir: &Path, id: u8) -> Option<&BTreeMap<Key, Stamp>> {
        let locked = self.dir.get_or_init(|| dir.to_path_buf());
        if locked.as_os_str() != dir.as_os_str() {
            return None;
        }
        self.shards[id as usize]
            .get_or_init(|| {
                let found = sources(dir, &format!("{id:02x}")).ok();
                // Only once per completed directory, outside filesystem I/O.
                let mut p = self.progress.lock().unwrap_or_else(|e| e.into_inner());
                if p.record(found.as_ref().map_or(0, BTreeMap::len), Instant::now()) {
                    tracing::info!(
                        scanned = p.scans, total = 256, entries = p.entries,
                        "Samogon: local PSO scan"
                    );
                }
                found
            })
            .as_ref()
    }

    pub(super) fn contains(&self, dir: &Path, id: u8, name: &str) -> bool {
        self.shard(dir, id)
            .is_some_and(|s| s.contains_key(name.as_bytes()))
    }
}

struct Reader {
    folder: PathBuf,
    entries: RwLock<HashMap<Key, Entry>>,
    recheck: HashSet<Key>,
}

impl Reader {
    #[cfg(test)]
    fn open(dir: &Path, folder: PathBuf, repair: bool) -> Option<Self> {
        Self::from_snapshot(dir, folder, repair, &Snapshot::new())
    }

    fn from_snapshot(dir: &Path, folder: PathBuf, repair: bool, snapshot: &Snapshot) -> Option<Self> {
        if !directory(dir) || !directory(&folder) {
            return None;
        }
        let began = Instant::now();
        let mut entries = HashMap::new();
        let mut recheck = HashSet::new();
        let mut rows = 0usize;
        let mut size = 0u64;
        for i in 0..256 {
            let prefix = format!("{i:02x}");
            let Ok(mut file) = open(&folder.join(&prefix)) else {
                continue;
            };
            let Ok(index) = index(&mut file, dir, &prefix) else {
                continue;
            };
            let Some(verified) = snapshot.shard(dir, i as u8) else {
                continue;
            };
            rows += index.len();
            if rows > MAX_KEYS {
                break;
            }
            size += file.metadata().ok()?.len();
            if size > MAX_ALL {
                break;
            }
            // Only a rejection with the same scope, key, size and timestamp
            // can bypass the warm manifest. New or replaced sources do not.
            for (k, row) in index {
                match row {
                    Row::Blob(entry) if verified.get(&k) == Some(&entry.stamp) => {
                        entries.insert(k, entry);
                    }
                    Row::Rejected(stamp)
                        if repair && recheck.len() < MAX_RECHECK && verified.get(&k) == Some(&stamp) =>
                    {
                        recheck.insert(k);
                    }
                    _ => {}
                }
            }
        }
        tracing::info!(
            entries = entries.len(),
            recheck = recheck.len(),
            mib = size >> 20,
            ms = began.elapsed().as_millis() as u64,
            "Samogon: local PSO index ready"
        );
        (!entries.is_empty() || !recheck.is_empty()).then_some(Self {
            folder,
            entries: RwLock::new(entries),
            recheck,
        })
    }
    fn forget(&self, k: &Key) {
        self.entries
            .write()
            .unwrap_or_else(|e| e.into_inner())
            .remove(k);
    }
    fn read(&self, k: Key) -> Option<Arc<[u8]>> {
        let entry = *self
            .entries
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .get(&k)?;
        let file = self.folder.join(std::str::from_utf8(&k[..2]).ok()?);
        let hit = open(&file).and_then(|mut f| get(&mut f, entry)).ok().flatten();
        if hit.is_none() {
            self.forget(&k)
        }
        hit
    }
}

#[derive(Default)]
pub(super) struct Play {
    reader: OnceLock<Option<Reader>>,
    repair: bool,
}
impl Play {
    pub(super) fn for_preload(repair: bool) -> Self {
        Self { repair, ..Self::default() }
    }

    pub(super) fn needs_read(&self, store: &super::Store, dir: &Path, name: &str) -> bool {
        if !self.repair {
            return false;
        }
        self.prepare(store, dir);
        self.reader.get().is_some_and(|reader| {
            reader.as_ref().is_some_and(|r| {
                !r.recheck.is_empty() && key(name).is_some_and(|k| r.recheck.contains(&k))
            })
        })
    }

    pub(super) fn prepare(&self, store: &super::Store, dir: &Path) {
        if self.reader.get().is_none()
            && let Some(local) = larp_pipeline::Cache::shader_preload_dir()
        {
            self.reader.get_or_init(|| {
                let warm = store.warm_index.lock().unwrap_or_else(|e| e.into_inner()).clone();
                let snapshot = warm.as_ref()?.snapshot()?;
                Reader::from_snapshot(dir, local.join(FOLDER), self.repair, snapshot)
            });
        }
    }
    pub(super) fn forget(&self, name: &str) {
        if let (Some(Some(reader)), Some(k)) = (self.reader.get(), key(name)) {
            reader.forget(&k)
        }
    }
    pub(super) fn read(&self, name: &str) -> Option<Arc<[u8]>> {
        let reader = self.reader.get()?.as_ref()?;
        let at = Instant::now();
        let blob = reader.read(key(name)?)?;
        let us = at.elapsed().as_micros() as u64;
        HITS.fetch_add(1, Relaxed);
        TIME.fetch_add(us, Relaxed);
        PEAK.fetch_max(us, Relaxed);
        Some(blob)
    }
}

static HITS: AtomicU64 = AtomicU64::new(0);
static TIME: AtomicU64 = AtomicU64::new(0);
static PEAK: AtomicU64 = AtomicU64::new(0);
pub(super) fn counts() -> (u64, f64, f64) {
    (
        HITS.load(Relaxed),
        TIME.load(Relaxed) as f64 / 1e3,
        PEAK.load(Relaxed) as f64 / 1e3,
    )
}

// Called only on an explicit preload, after waiting for the normal writer.
fn available(folder: &Path) -> Option<u64> {
    use std::os::windows::ffi::OsStrExt;
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn GetDiskFreeSpaceExW(
            folder: *const u16,
            available: *mut u64,
            total: *mut u64,
            free: *mut u64,
        ) -> i32;
    }
    let wide: Vec<_> = folder.as_os_str().encode_wide().chain([0]).collect();
    let mut bytes = 0;
    // SAFETY: NUL-terminated name, valid output, unused optional outputs null.
    let ok = unsafe {
        GetDiskFreeSpaceExW(
            wide.as_ptr(),
            &mut bytes,
            std::ptr::null_mut(),
            std::ptr::null_mut(),
        )
    };
    (ok != 0).then_some(bytes)
}

fn publish(path: &Path, description: &[u8], blobs: &[Arc<[u8]>]) -> io::Result<()> {
    use std::io::BufWriter;
    let (tmp, mut f) = create_temp(path)?;
    let result = (|| {
        let mut writer = BufWriter::with_capacity(1 << 20, &mut f);
        writer.write_all(description)?;
        writer.write_all(blake3::hash(description).as_bytes())?;
        for blob in blobs {
            writer.write_all(blob)?;
        }
        writer.flush()?;
        writer.get_ref().sync_data()
    })();
    drop(f);
    let result = result.and_then(|_| std::fs::rename(&tmp, path));
    if result.is_err() {
        let _ = std::fs::remove_file(tmp);
    }
    result
}

#[derive(Default, Debug)]
struct Stats {
    entries: usize,
    kept: usize,
    rebuilt: usize,
    missing: usize,
    rejected: usize,
    bytes: u64,
    occupied: u64,
}

fn prepare_shard(dir: &Path, folder: &Path, prefix: &str, stats: &mut Stats) -> io::Result<()> {
    let path = folder.join(prefix);
    let keys = sources(dir, prefix)?;
    if keys.is_empty() {
        return Ok(());
    }
    let cost = (HEAD + HASH + RECORD * keys.len()) as u64
        + keys.values().map(|k| u64::from(k.len)).sum::<u64>();
    let prior_len = path
        .symlink_metadata()
        .ok()
        .filter(|m| plain(m) && m.is_file())
        .map_or(0, |m| m.len());
    let after = stats
        .occupied
        .saturating_sub(prior_len)
        .saturating_add(cost);
    if after > MAX_ALL
        || cost > MAX_FILE
        || stats.entries + stats.rejected + keys.len() > MAX_KEYS
        || stats.bytes + cost > MAX_ALL
    {
        stats.missing += keys.len();
        return Ok(());
    }
    let mut prior = open(&path).ok().and_then(|mut file| {
        let old = index(&mut file, dir, prefix).ok()?;
        Some((file, old))
    });
    let mut list = Vec::with_capacity(HEAD + keys.len() * RECORD);
    list.extend_from_slice(MAGIC);
    list.extend_from_slice(scope(dir, prefix).as_bytes());
    list.extend_from_slice(&0u32.to_le_bytes());
    let mut blobs = Vec::with_capacity(keys.len());
    let mut changed = false;
    let mut rejected = 0usize;
    let mut payload = 0u64;
    for (k, current) in keys {
        let same = prior.as_mut().and_then(|(file, old)| {
            let Row::Blob(item) = *old.get(&k)? else { return None };
            if item.stamp != current {
                return None;
            }
            get(file, item).ok().flatten()
        });
        let blob = match same {
            Some(data) => {
                stats.kept += 1;
                Some(data)
            }
            None => match source(dir, &k, current) {
                Ok(Some(data)) => {
                    changed = true;
                    Some(data)
                }
                Ok(None) => {
                    stats.missing += 1;
                    rejected += 1;
                    changed |= !matches!(
                        prior.as_ref().and_then(|(_, old)| old.get(&k)),
                        Some(Row::Rejected(stamp)) if *stamp == current
                    );
                    None
                }
                Err(_) => {
                    stats.missing += 1;
                    continue;
                }
            },
        };
        list.extend_from_slice(&k);
        let size = if blob.is_some() { current.len } else { current.len | REJECTED };
        list.extend_from_slice(&size.to_le_bytes());
        list.extend_from_slice(&current.time.to_le_bytes());
        if let Some(blob) = blob {
            list.extend_from_slice(&blake3::hash(&blob).as_bytes()[..16]);
            payload += blob.len() as u64;
            blobs.push(blob);
        } else {
            list.extend_from_slice(&[0; 16]);
        }
    }
    // Even a shard with no surviving payload can request a targeted repair.
    let rows = blobs.len() + rejected;
    if rows == 0 {
        return Ok(());
    }
    let written = (list.len() + HASH) as u64 + payload;
    stats.rejected += rejected;
    stats.entries += blobs.len();
    stats.bytes += written;
    if !changed && prior.as_ref().is_some_and(|(_, old)| old.len() == rows) {
        return Ok(());
    }
    drop(prior);
    // Include all existing files, including abandoned temporaries. Only one
    // extra shard may be staged while its previous version remains live.
    if written > MAX_FILE || stats.occupied.saturating_add(written) > MAX_ALL + MAX_FILE {
        return Err(invalid());
    }
    if !available(folder).is_some_and(|free| free >= RESERVE + written) {
        return Err(io::Error::other(
            "insufficient space for the local PSO copy",
        ));
    }
    if rejected != 0 {
        list[..8].copy_from_slice(REPAIR_MAGIC);
    }
    list[40..44].copy_from_slice(&(rows as u32).to_le_bytes());
    publish(&path, &list, &blobs)?;
    stats.occupied = stats.occupied.saturating_sub(prior_len).saturating_add(written);
    stats.rebuilt += 1;
    Ok(())
}

fn build(dir: &Path, root: &Path) -> io::Result<Stats> {
    if !directory(root) || !directory(dir) {
        return Err(invalid());
    }
    let folder = root.join(FOLDER);
    std::fs::create_dir_all(&folder)?;
    if !directory(&folder) {
        return Err(invalid());
    }
    let mut stats = Stats::default();
    for f in std::fs::read_dir(&folder)? {
        let m = f?.metadata()?;
        if m.is_file() {
            stats.occupied = stats.occupied.saturating_add(m.len())
        }
    }
    let began = Instant::now();
    let mut noted = began;
    tracing::info!("Samogon: local PSO copy shards=0 total=256");
    for i in 0..256 {
        if began.elapsed() >= Duration::from_secs(30 * 60) {
            return Err(io::ErrorKind::TimedOut.into());
        }
        prepare_shard(dir, &folder, &format!("{i:02x}"), &mut stats)?;
        if i == 255 || noted.elapsed() >= Duration::from_secs(2) {
            tracing::info!(
                shards = i + 1,
                total = 256,
                mib = stats.bytes >> 20,
                entries = stats.entries,
                "Samogon: local PSO copy"
            );
            noted = Instant::now();
        }
    }
    Ok(stats)
}

pub(super) fn preload(dir: &Path) -> bool {
    let Some(root) = larp_pipeline::Cache::shader_preload_dir() else {
        tracing::warn!("Samogon: no local PSO folder");
        return false;
    };
    let began = Instant::now();
    match build(dir, &root) {
        Ok(stats) => {
            tracing::info!(
                entries = stats.entries,
                reused = stats.kept,
                written_shards = stats.rebuilt,
                missing = stats.missing,
                rejected = stats.rejected,
                mib = stats.bytes >> 20,
                ms = began.elapsed().as_millis() as u64,
                "Samogon: local PSO copy finished"
            );
            stats.entries > 0 && stats.missing == 0
        }
        Err(e) => {
            tracing::warn!(error=%e,"Samogon: local PSO copy incomplete");
            false
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    const A: &str = "01cc44dd55eeff3182f2961a175b2904";
    const B: &str = "01ff44dd55eeff3182f2961a175b2987";
    const OTHER: &str = "fecc44dd55eeff3182f2961a175b2904";
    struct Scratch(PathBuf);
    impl Scratch {
        fn new() -> Self {
            static ID: AtomicU64 = AtomicU64::new(0);
            let dir = std::env::temp_dir().join(format!(
                "samogon-pso-play-{}-{}-{}",
                std::process::id(),
                std::time::SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .unwrap()
                    .as_nanos(),
                ID.fetch_add(1, Relaxed)
            ));
            fs::create_dir(&dir).unwrap();
            Self(dir)
        }
    }
    impl Drop for Scratch {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }
    fn sample() -> (Scratch, PathBuf, PathBuf) {
        let s = Scratch::new();
        let package = s.0.join("blobs-windows-v1-adapter-driver-plain");
        let dest = s.0.join(FOLDER);
        super::super::write(&package, A, b"example a", false);
        super::super::write(&package, B, b"example b", false);
        super::super::write(&package, OTHER, b"example c", false);
        let fresh = build(&package, &s.0).unwrap();
        assert_eq!(
            (fresh.entries, fresh.kept, fresh.rebuilt, fresh.missing),
            (3, 0, 2, 0)
        );
        (s, package, dest)
    }

    #[test]
    fn scan_progress_is_bounded_and_quiet_on_a_hot_disk() {
        let t = Instant::now();
        let mut p = ScanProgress { last: t, scans: 0, entries: 0, reported: false };
        for _ in 0..256 {
            assert!(!p.record(2, t));
        }
        assert_eq!(p.entries, 512);
        let mut p = ScanProgress { last: t, scans: 0, entries: 0, reported: false };
        let end = t + Duration::from_secs(2);
        assert!(p.record(11, end));
        for _ in 1..255 {
            assert!(!p.record(1, end));
        }
        assert!(p.record(0, end));
        assert_eq!((p.scans, p.entries), (256, 265));
    }

    #[test]
    fn warmup_and_local_lookup_share_one_scan_per_source_directory() {
        let (s, dir, target) = sample();
        let data = super::super::WarmIndex::local(true);
        assert!(super::super::WarmIndex::local(false).snapshot().is_none());
        let index = data.snapshot().unwrap();
        std::thread::scope(|scope| {
            for _ in 0..6 {
                scope.spawn(|| {
                    assert!(data.contains(&dir, A));
                    assert!(data.contains(&dir, B));
                });
            }
        });
        assert_eq!(index.progress.lock().unwrap().scans, 1);
        assert!(!data.contains(&s.0.join("other-scope"), A));
        let p = Reader::from_snapshot(&dir, target.clone(), true, index).unwrap();
        assert_eq!(index.progress.lock().unwrap().scans, 2);
        assert!(data.contains(&dir, OTHER));
        assert_eq!(p.read(key(A).unwrap()).unwrap().as_ref(), b"example a");
        assert_eq!(index.progress.lock().unwrap().scans, 2);
        // Publishing reads fresh source data after warmup and a new
        // engine session takes a new snapshot, not a persistent one.
        super::super::write(&dir, A, b"later replacement", true);
        let fresh = Reader::open(&dir, target.clone(), false).unwrap();
        assert!(fresh.read(key(A).unwrap()).is_none());
        let next = build(&dir, &s.0).unwrap();
        assert_eq!((next.kept, next.rebuilt), (2, 1));
        let p = Reader::open(&dir, target, false).unwrap();
        assert_eq!(p.read(key(A).unwrap()).unwrap().as_ref(), b"later replacement");
    }

    #[test]
    fn only_a_scoped_copy_of_existing_sources_is_used() {
        let (s, dir, target) = sample();
        let again = build(&dir, &s.0).unwrap();
        assert_eq!(
            (again.entries, again.kept, again.rebuilt, again.missing),
            (3, 3, 0, 0)
        );
        let p = Reader::open(&dir, target.clone(), false).unwrap();
        assert_eq!(p.read(key(A).unwrap()).unwrap().as_ref(), b"example a");
        assert_eq!(p.read(key(B).unwrap()).unwrap().as_ref(), b"example b");
        assert_eq!(p.read(key(OTHER).unwrap()).unwrap().as_ref(), b"example c");
        p.forget(&key(A).unwrap());
        assert!(p.read(key(A).unwrap()).is_none());
        for folder in ["other-device", "other-driver", "pix"] {
            let other = s.0.join(folder);
            fs::create_dir_all(&other).unwrap();
            assert!(index(&mut File::open(target.join("01")).unwrap(), &other, "01").is_err());
        }
        let src = path_of(&dir, A);
        fs::remove_file(src).unwrap();
        let p = Reader::open(&dir, target.clone(), false).unwrap();
        assert!(p.read(key(A).unwrap()).is_none());
        assert!(p.read(key(B).unwrap()).is_some());
        super::super::write(&dir, B, b"new contents", true);
        let p = Reader::open(&dir, target, false).unwrap();
        assert!(p.read(key(B).unwrap()).is_none());
        assert!(p.read(key(OTHER).unwrap()).is_some());
    }

    #[test]
    fn interrupted_or_damaged_pack_falls_back_and_rebuilds_only_that_shard() {
        let (s, dir, target) = sample();
        let path = target.join("01");
        let data = fs::read(&path).unwrap();
        for len in [0, 1, HEAD - 1, HEAD, HEAD + HASH, data.len() - 1] {
            fs::write(&path, &data[..len]).unwrap();
            assert!(index(&mut File::open(&path).unwrap(), &dir, "01").is_err());
        }
        let mut bad = data.clone();
        bad[40..44].copy_from_slice(&u32::MAX.to_le_bytes());
        fs::write(&path, &bad).unwrap();
        assert!(index(&mut File::open(&path).unwrap(), &dir, "01").is_err());
        let mut bad = data.clone();
        bad[HEAD + 12] ^= 1;
        fs::write(&path, &bad).unwrap();
        assert!(index(&mut File::open(&path).unwrap(), &dir, "01").is_err());
        let mut bad = data.clone();
        *bad.last_mut().unwrap() ^= 1;
        fs::write(&path, &bad).unwrap();
        let p = Reader::open(&dir, target.clone(), false).unwrap();
        assert!(p.read(key(B).unwrap()).is_none());
        assert!(p.read(key(A).unwrap()).is_some());
        let fixed = build(&dir, &s.0).unwrap();
        assert_eq!((fixed.entries, fixed.kept, fixed.rebuilt), (3, 2, 1));
        assert_eq!(fs::read(&path).unwrap(), data);
        assert!(p.read(key(B).unwrap()).is_none());
        let new = Reader::open(&dir, target, false).unwrap();
        assert!(new.read(key(B).unwrap()).is_some());
    }

    #[test]
    fn an_interrupted_write_of_the_right_size_must_not_be_skipped_again() {
        let (s, dir, target) = sample();
        let file = path_of(&dir, A);
        let mut original = fs::read(&file).unwrap();
        original[HEADER..].fill(0);
        fs::write(&file, original).unwrap();
        fs::remove_file(target.join("01")).unwrap();
        let first = build(&dir, &s.0).unwrap();
        assert_eq!((first.entries, first.missing, first.rejected), (2, 1, 1));
        let normal = Reader::open(&dir, target.clone(), false).unwrap();
        assert!(normal.recheck.is_empty());

        let mut store = super::super::Store::new(
            &s.0,
            super::super::Scope::NativeWindows(None),
            0,
        );
        store.entries = Some(dir.clone());
        assert!(store.has_file(A, true));
        let play = Play::for_preload(true);
        assert!(play.reader.set(Reader::open(&dir, target.clone(), true)).is_ok());
        store.play = Some(play);
        // Both skip mechanisms use has_file() under HOLD. Outside HOLD
        // the actual read below still checks the payload, not just size.
        assert!(!store.has_file(A, true));
        assert!(store.has_file(B, true));
        assert!(store.has_file(OTHER, true));
        assert!(matches!(super::super::read(&store, A), super::super::Found::Damaged));
        super::super::write(&dir, A, b"restored", true);
        let retry = build(&dir, &s.0).unwrap();
        assert_eq!((retry.missing, retry.rebuilt, retry.kept, retry.rejected), (0, 1, 2, 0));
        let clean = Reader::open(&dir, target, true).unwrap();
        assert!(clean.recheck.is_empty());
        assert_eq!(clean.read(key(A).unwrap()).unwrap().as_ref(), b"restored");
    }

    #[test]
    fn entirely_rejected_shard_is_rechecked_and_recovers_to_v1() {
        let (s, dir, target) = sample();
        let k = key(OTHER).unwrap();
        let file = path_of(&dir, OTHER);
        let mut bad = fs::read(&file).unwrap();
        bad[HEADER] ^= 1;
        fs::write(&file, bad).unwrap();
        let shard = target.join("fe");
        fs::remove_file(&shard).unwrap();
        let first = build(&dir, &s.0).unwrap();
        assert_eq!((first.entries, first.missing, first.rejected), (2, 1, 1));
        let bytes = fs::read(&shard).unwrap();
        assert_eq!(&bytes[..8], REPAIR_MAGIC);
        assert_eq!(bytes.len(), HEAD + RECORD + HASH);
        let normal = Reader::open(&dir, target.clone(), false).unwrap();
        assert!(normal.recheck.is_empty());
        assert!(normal.read(k).is_none());
        let repair = Reader::open(&dir, target.clone(), true).unwrap();
        assert_eq!(repair.recheck, HashSet::from([k]));
        assert!(repair.read(k).is_none());
        assert_eq!(repair.read(key(A).unwrap()).unwrap().as_ref(), b"example a");
        let same = build(&dir, &s.0).unwrap();
        assert_eq!((same.rebuilt, same.missing, same.rejected), (0, 1, 1));

        super::super::write(&dir, OTHER, b"restored after repair", true);
        let changed = Reader::open(&dir, target.clone(), true).unwrap();
        assert!(changed.recheck.is_empty());
        let fixed = build(&dir, &s.0).unwrap();
        assert_eq!((fixed.entries, fixed.rebuilt, fixed.missing, fixed.rejected), (3, 1, 0, 0));
        assert_eq!(&fs::read(&shard).unwrap()[..8], MAGIC);
        let clean = Reader::open(&dir, target, true).unwrap();
        assert!(clean.recheck.is_empty());
        assert_eq!(clean.read(k).unwrap().as_ref(), b"restored after repair");
    }

    #[test]
    fn only_verified_damage_with_an_unchanged_stamp_requests_repair() {
        let (s, dir, target) = sample();
        let file = path_of(&dir, A);
        let mut bad = fs::read(&file).unwrap();
        bad[0] ^= 1;
        fs::write(&file, bad).unwrap();
        fs::remove_file(target.join("01")).unwrap();
        let first = build(&dir, &s.0).unwrap();
        assert_eq!((first.missing, first.rejected), (1, 1));
        let k = key(A).unwrap();
        let current = stamp(&file.symlink_metadata().unwrap()).unwrap();
        assert!(source(&dir, &k, current).unwrap().is_none());
        let mixed = Reader::open(&dir, target.clone(), true).unwrap();
        assert_eq!(mixed.recheck, HashSet::from([k]));
        assert_eq!(mixed.read(key(B).unwrap()).unwrap().as_ref(), b"example b");

        // A new key and a changed good key in a valid shard are not damage.
        super::super::write(&dir, "01000000000000000000000000000000", b"new", false);
        super::super::write(&dir, B, b"updated contents", true);
        let changed = Reader::open(&dir, target.clone(), true).unwrap();
        assert_eq!(changed.recheck, HashSet::from([k]));
        assert!(changed.read(key(B).unwrap()).is_none());
        File::options()
            .write(true)
            .open(&file)
            .unwrap()
            .set_modified(UNIX_EPOCH + Duration::from_secs(1_234_567_890))
            .unwrap();
        assert!(source(&dir, &k, current).is_err());
        assert!(Reader::open(&dir, target.clone(), true).unwrap().recheck.is_empty());
        fs::remove_file(&file).unwrap();
        assert!(source(&dir, &k, current).is_err());
        assert!(Reader::open(&dir, target, true).unwrap().recheck.is_empty());
    }

    #[test]
    fn rejection_records_require_scope_checksum_and_canonical_encoding() {
        let (s, dir, target) = sample();
        let file = path_of(&dir, OTHER);
        let mut bad = fs::read(&file).unwrap();
        bad[HEADER - 1] ^= 1;
        fs::write(&file, bad).unwrap();
        let path = target.join("fe");
        fs::remove_file(&path).unwrap();
        assert_eq!(build(&dir, &s.0).unwrap().rejected, 1);
        let data = fs::read(&path).unwrap();
        let parse = |folder: &Path| index(&mut File::open(&path).unwrap(), folder, "fe");
        assert!(parse(&dir).is_ok());
        for other in ["other-device", "other-driver", "pix"] {
            assert!(parse(&s.0.join(other)).is_err());
        }
        let mut corrupt = data.clone();
        corrupt[HEAD + 36] ^= 1;
        fs::write(&path, corrupt).unwrap();
        assert!(parse(&dir).is_err());
        assert!(Reader::open(&dir, target.clone(), true).unwrap().recheck.is_empty());
        // A valid checksum alone cannot turn malformed rows into repair requests.
        let mut malformed = vec![data.clone(); 5];
        malformed[0][..8].copy_from_slice(MAGIC);
        malformed[1][HEAD + 44] = 1;
        malformed[2][HEAD + 32..HEAD + 36].copy_from_slice(&REJECTED.to_le_bytes());
        malformed[3].push(0);
        malformed[4][HEAD] = b'0';
        for mut bytes in malformed {
            let end = HEAD + RECORD;
            let digest = blake3::hash(&bytes[..end]);
            bytes[end..end + HASH].copy_from_slice(digest.as_bytes());
            fs::write(&path, bytes).unwrap();
            assert!(parse(&dir).is_err());
        }
    }

    #[test]
    fn rejection_only_index_respects_the_global_recheck_limit() {
        // Supply a synthetic directory snapshot to avoid thousands of files.
        let s = Scratch::new();
        let dir = s.0.join("adapter-driver-plain");
        let target = s.0.join(FOLDER);
        fs::create_dir(&dir).unwrap();
        fs::create_dir(&target).unwrap();
        let snapshot = Snapshot::new();
        let mut left = MAX_RECHECK + 1;
        let mut id = 0usize;
        while left > 0 {
            let prefix = format!("{id:02x}");
            let n = left.min(MAX_SHARD);
            let mut rows = BTreeMap::new();
            let mut description = REPAIR_MAGIC.to_vec();
            description.extend_from_slice(scope(&dir, &prefix).as_bytes());
            description.extend_from_slice(&(n as u32).to_le_bytes());
            for i in 0..n {
                let k = key(&format!("{prefix}{i:030x}")).unwrap();
                let stamp = Stamp { len: 1, time: 23 };
                rows.insert(k, stamp);
                description.extend_from_slice(&k);
                description.extend_from_slice(&(stamp.len | REJECTED).to_le_bytes());
                description.extend_from_slice(&stamp.time.to_le_bytes());
                description.extend_from_slice(&[0; 16]);
            }
            snapshot.shards[id].set(Some(rows)).unwrap();
            publish(&target.join(prefix), &description, &[]).unwrap();
            left -= n;
            id += 1;
        }
        assert!(Reader::from_snapshot(&dir, target.clone(), false, &snapshot).is_none());
        let retry = Reader::from_snapshot(&dir, target, true, &snapshot).unwrap();
        assert_eq!(retry.recheck.len(), MAX_RECHECK);
        assert!(retry.entries.read().unwrap().is_empty());
    }

    #[test]
    fn stale_temporary_names_are_bypassed_without_modifying_other_files() {
        let (s, dir, target) = sample();
        let path = target.join("01");
        let candidate = |n: u32| path.with_extension(format!("{}-{n}.tmp", std::process::id()));
        fs::write(candidate(0), b"keep this").unwrap();
        super::super::write(&dir, A, b"replacement", true);
        assert_eq!(build(&dir, &s.0).unwrap().rebuilt, 1);
        assert_eq!(fs::read(candidate(0)).unwrap(), b"keep this");
        assert!(!candidate(1).exists());
        let saved = fs::read(&path).unwrap();
        for i in 1..32 {
            fs::write(candidate(i), b"other").unwrap();
        }
        assert_eq!(create_temp(&path).unwrap_err().kind(), io::ErrorKind::AlreadyExists);
        assert_eq!(fs::read(candidate(0)).unwrap(), b"keep this");
        assert_eq!(fs::read(candidate(31)).unwrap(), b"other");
        assert_eq!(fs::read(path).unwrap(), saved);
    }

    #[test]
    fn a_full_destination_is_not_a_repair_request() {
        let (_s, dir, target) = sample();
        let mut stats = Stats { occupied: MAX_ALL + MAX_FILE, ..Stats::default() };
        prepare_shard(&dir, &target, "01", &mut stats).unwrap();
        assert_eq!((stats.missing, stats.rejected), (2, 0));
    }

    #[test]
    fn damaged_original_cannot_seed_a_fresh_copy() {
        let (s, dir, target) = sample();
        let mut original = fs::read(path_of(&dir, A)).unwrap();
        original[HEADER - 1] ^= 1;
        fs::write(path_of(&dir, A), original).unwrap();
        fs::remove_file(target.join("01")).unwrap();
        let rebuilt = build(&dir, &s.0).unwrap();
        assert_eq!((rebuilt.entries, rebuilt.missing), (2, 1));
        let p = Reader::open(&dir, target, false).unwrap();
        assert!(p.read(key(A).unwrap()).is_none());
        assert!(p.read(key(B).unwrap()).is_some());
        assert!(key("../unexpected").is_none());
        assert!(key(&A.to_ascii_uppercase()).is_none());
    }
}
