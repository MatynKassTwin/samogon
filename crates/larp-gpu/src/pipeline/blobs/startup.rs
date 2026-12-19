//! Optional sequential copy of blobs that a native desktop run actually
//! loaded during the menu hold. Thousands of small random reads on a cold
//! hard disk can stall several workers behind a single seek queue. This is
//! never an identity or an index of its own. Names still come from the full
//! pipeline keys and must exist in the active adapter/driver/PIX directory.
//! The individual verified files remain authoritative and the only fallback.

use std::collections::{BTreeSet, HashMap};
use std::fs::File;
use std::io::{self, BufReader, BufWriter, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Instant;

use super::canonical_hex;

const FILE: &str = "samogon-start-v1.bin";
const TAG: &[u8; 8] = b"SAMPSO01";
const LIMIT: usize = 512 << 20;
const LARGE: usize = 1024 << 20;
const MAX_ENTRY: usize = 16 << 20;
const MAX_KEYS: usize = 16_384;
const REBUILD: usize = 64;
const OVERHEAD: usize = 8 + 32 + 4 + 32;
const RECORD: usize = 32 + 4;
type Key = [u8; 32];

fn key(name: &str) -> Option<Key> {
    let bytes = Key::try_from(name.as_bytes()).ok()?;
    canonical_hex(&bytes).then_some(bytes)
}

// Only instantiated by Store for a fully scoped native desktop folder.
// An accidentally copied file from a different driver, device or PIX mode
// must fail even when the requested pipeline has the exact same name.
fn scope(dir: &Path) -> blake3::Hash {
    blake3::hash(dir.as_os_str().as_encoded_bytes())
}

fn cap(ok: bool, large: bool, free: u64, commit: u64) -> usize {
    if !ok || free < (3 << 30) || commit < (6 << 30) {
        0
    } else if large && free >= (5 << 30) && commit >= (8 << 30) {
        LARGE
    } else {
        LIMIT
    }
}

fn room() -> usize {
    use windows_sys::Win32::System::SystemInformation::{GlobalMemoryStatusEx, MEMORYSTATUSEX};
    // SAFETY: MEMORYSTATUSEX consists solely of integer counters.
    let mut m = MEMORYSTATUSEX {
        dwLength: std::mem::size_of::<MEMORYSTATUSEX>() as u32,
        ..unsafe { std::mem::zeroed() }
    };
    // SAFETY: the initialized structure is exclusively borrowed for the call.
    let ok = unsafe { GlobalMemoryStatusEx(&mut m) };
    cap(
        ok != 0,
        std::env::var("SAMOGON_PSO_PACK").as_deref() == Ok("large"),
        m.ullAvailPhys,
        m.ullAvailPageFile,
    )
}

#[derive(Default)]
struct Table {
    entries: HashMap<Key, Arc<[u8]>>,
    bytes: usize,
    // Only records loaded from disk and not yet used by this boot can
    // make way for new requests. A hit or an addition stays protected.
    unused: BTreeSet<Key>,
    unused_bytes: usize,
    evicted: usize,
    added: usize,
    hits: usize,
    refused: bool,
    budget: usize,
    fast: Option<PathBuf>,
}

impl Table {
    fn protect(&mut self, k: &Key) {
        if self.unused.remove(k) {
            self.unused_bytes -= self.entries[k].len();
        }
    }

    fn insert(&mut self, k: Key, blob: &Arc<[u8]>, limit: usize) {
        let n = blob.len();
        if let Some(old) = self.entries.get(&k) {
            if Arc::ptr_eq(old, blob) || old == blob {
                self.protect(&k);
                return;
            }
            // A rechecked source supplied a different driver blob. Do
            // not re-publish the superseded bytes even if it won't fit.
            self.remove(&k);
        }
        let limit = limit.min(LARGE);
        if n == 0 || n > MAX_ENTRY || (self.bytes - self.unused_bytes) + n > limit {
            return;
        }
        while self.entries.len() >= MAX_KEYS || self.bytes + n > limit {
            let Some(victim) = self.unused.pop_first() else { return };
            let old = self.entries.remove(&victim).expect("unused startup entry");
            self.unused_bytes -= old.len();
            self.bytes -= old.len();
            self.evicted += 1;
        }
        self.entries.insert(k, Arc::clone(blob));
        self.bytes += n;
        self.added += 1;
    }

    fn remove(&mut self, k: &Key) {
        self.protect(k);
        if let Some(b) = self.entries.remove(k) {
            self.bytes -= b.len();
            self.refused = true;
        }
    }

    fn should_write(&self) -> bool {
        self.added >= REBUILD || self.refused
    }

    fn save(&self, dir: &Path, mut output: impl Write) -> io::Result<()> {
        let mut digest = blake3::Hasher::new();
        let mut send = |bytes: &[u8]| -> io::Result<()> {
            output.write_all(bytes)?;
            digest.update(bytes);
            Ok(())
        };
        send(TAG)?;
        send(scope(dir).as_bytes())?;
        send(&(self.entries.len() as u32).to_le_bytes())?;
        for (k, blob) in &self.entries {
            send(k)?;
            send(&(blob.len() as u32).to_le_bytes())?;
            send(blob)?;
        }
        output.write_all(digest.finalize().as_bytes())?;
        output.flush()
    }

    fn load(dir: &Path, mut input: impl Read, len: u64, budget: usize) -> io::Result<Self> {
        fn invalid() -> io::Error {
            io::ErrorKind::InvalidData.into()
        }
        let budget = budget.min(LARGE);
        let max = OVERHEAD + MAX_KEYS * RECORD + budget;
        if !(OVERHEAD as u64..=max as u64).contains(&len) {
            return Err(invalid());
        }
        let mut digest = blake3::Hasher::new();
        let mut get = |bytes: &mut [u8]| -> io::Result<()> {
            input.read_exact(bytes)?;
            digest.update(bytes);
            Ok(())
        };
        let mut header = [0; 8 + 32];
        get(&mut header)?;
        if &header[..8] != TAG || &header[8..] != scope(dir).as_bytes() {
            return Err(invalid());
        }
        let mut word = [0; 4];
        get(&mut word)?;
        let count = u32::from_le_bytes(word) as usize;
        let mut remaining = len as usize - OVERHEAD;
        if count > MAX_KEYS || remaining < count * (RECORD + 1) {
            return Err(invalid());
        }
        let mut table = Table::default();
        for _ in 0..count {
            let mut k = [0; 32];
            get(&mut k)?;
            get(&mut word)?;
            let n = u32::from_le_bytes(word) as usize;
            if !canonical_hex(&k)
                || n == 0
                || n > MAX_ENTRY
                || n + RECORD > remaining
                || table.bytes + n > budget
                || table.entries.contains_key(&k)
            {
                return Err(invalid());
            }
            let mut data = vec![0; n];
            get(&mut data)?;
            table.entries.insert(k, Arc::from(data));
            table.unused.insert(k);
            table.unused_bytes += n;
            table.bytes += n;
            remaining -= RECORD + n;
        }
        let mut check = [0; 32];
        input.read_exact(&mut check)?;
        if remaining != 0 || digest.finalize().as_bytes() != &check || input.read(&mut [0])? != 0 {
            return Err(invalid());
        }
        Ok(table)
    }

    // One pack per destination. A change of device, driver, native scope or
    // package invalidates the previous SSD copy before *any* blob is served.
    fn open(dir: &Path, budget: usize, fast: Option<PathBuf>) -> Self {
        let began = Instant::now();
        let load = |folder: &Path| {
            let file = File::open(folder.join(FILE))?;
            let len = file.metadata()?.len();
            Self::load(dir, BufReader::with_capacity(1 << 20, file), len, budget)
        };
        let report = |e: &io::Error, local: bool| {
            if e.kind() != io::ErrorKind::NotFound {
                tracing::warn!(local, error=%e, "Samogon: invalid or oversized startup pack, falling back");
            }
        };
        let mut local = false;
        let mut table = fast.as_deref().and_then(|path| {
            match load(path) {
                Ok(found) => {
                    local = true;
                    Some(found)
                }
                Err(e) => { report(&e, true); None }
            }
        }).unwrap_or_else(|| {
            match load(dir) {
                Ok(mut found) => {
                    // A previous package pack can seed the requested fast
                    // copy even if it is already full.
                    if fast.is_some() && !found.entries.is_empty() {
                        found.added = found.entries.len();
                    }
                    found
                }
                Err(e) => { report(&e, false); Self::default() }
            }
        });
        table.budget = budget;
        table.fast = fast;
        tracing::info!(
            entries = table.entries.len(), mib = table.bytes >> 20,
            ms = began.elapsed().as_millis() as u64, local,
            limit_mib = budget >> 20, "Samogon: startup pack loaded"
        );
        table
    }
}

#[derive(Default)]
pub(super) struct Pack {
    // At most one sequential read, never under the pending blob map lock.
    // None is final, even if a late worker races the end of the hold.
    table: OnceLock<Mutex<Option<Table>>>,
    world: AtomicBool,
}

impl Pack {
    // When enabled the title constructs another set of live pipelines
    // between accepting input and finishing its render phases. Only a
    // generously sized local pack may stay open for that bounded window.
    pub(super) fn include_world(&self) -> bool {
        let local = self.table.get().is_some_and(|table| {
            let guard = table.lock().unwrap_or_else(|e| e.into_inner());
            guard.as_ref().is_some_and(|t| t.fast.is_some() && t.budget == LARGE)
        });
        if local && room() == LARGE {
            self.world.store(true, Relaxed);
            true
        } else {
            false
        }
    }

    pub(super) fn world(&self) -> bool {
        self.world.load(Relaxed)
    }

    pub(super) fn room_for_world() -> bool {
        room() == LARGE
    }

    pub(super) fn find(&self, dir: &Path, name: &str) -> Option<Arc<[u8]>> {
        let k = key(name)?;
        let table = self.table.get_or_init(|| {
            let budget = room();
            if budget == 0 {
                tracing::info!("Samogon: skipping startup pack due to low memory");
                return Mutex::new(None);
            }
            // The large pack can use the SSD directory checked when
            // initializing the shader cache. No new standalone path variable.
            let fast = (budget == LARGE)
                .then(larp_pipeline::Cache::shader_preload_dir)
                .flatten();
            let table = Table::open(dir, budget, fast);
            Mutex::new(Some(table))
        });
        let mut guard = table.lock().unwrap_or_else(|e| e.into_inner());
        let table = guard.as_mut()?;
        let hit = Arc::clone(table.entries.get(&k)?);
        table.protect(&k);
        table.hits += 1;
        Some(hit)
    }

    pub(super) fn record(&self, name: &str, data: Option<&Arc<[u8]>>) {
        let (Some(k), Some(table)) = (key(name), self.table.get()) else {
            return;
        };
        let mut guard = table.lock().unwrap_or_else(|e| e.into_inner());
        let Some(table) = guard.as_mut() else { return };
        match data {
            Some(data) => table.insert(k, data, table.budget),
            None => table.remove(&k),
        }
    }

    pub(super) fn finish(&self, dir: &Path) -> Option<Snapshot> {
        self.world.store(false, Relaxed);
        let table = self
            .table
            .get_or_init(|| Mutex::new(None))
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take()?;
        tracing::info!(
            hits = table.hits,
            added = table.added,
            mib = table.bytes >> 20,
            evicted = table.evicted,
            "Samogon: startup pack released"
        );
        table.should_write().then(|| Snapshot {
            dir: dir.to_owned(),
            table,
        })
    }
}

pub(super) struct Snapshot {
    dir: PathBuf,
    table: Table,
}

impl Snapshot {
    // Runs only on the existing background disk writer. No file opens,
    // hash passes, or flushes on the title thread.
    pub(super) fn write(self) -> bool {
        let start = Instant::now();
        if let Err(e) = self.publish() {
            tracing::warn!(error = %e, "Samogon: startup pack not saved");
            false
        } else {
            tracing::info!(
                entries = self.table.entries.len(),
                mib = self.table.bytes >> 20,
                ms = start.elapsed().as_millis() as u64,
                "Samogon: startup pack saved"
            );
            true
        }
    }

    fn publish(&self) -> io::Result<()> {
        let storage = self.table.fast.as_ref().unwrap_or(&self.dir);
        let (tmp, mut file) = super::create_temp(&storage.join(FILE))?;
        let save = self
            .table
            .save(&self.dir, BufWriter::with_capacity(1 << 20, &mut file))
            .and_then(|_| file.sync_data());
        drop(file);
        let done = save.and_then(|_| std::fs::rename(&tmp, storage.join(FILE)));
        if done.is_err() {
            let _ = std::fs::remove_file(tmp);
        }
        done
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;
    fn example() -> (Table, Vec<u8>) {
        let mut table = Table::default();
        for digit in b'a'..=b'd' {
            table.insert([digit; 32], &Arc::from([digit; 129]), LIMIT);
        }
        let mut bytes = vec![];
        table
            .save(Path::new("adapter1-driver2-plain"), &mut bytes)
            .unwrap();
        (table, bytes)
    }

    #[test]
    fn packed_hold_hits_check_their_source_and_late_reads_recheck_the_file() {
        use super::super::{Scope, Store, WarmIndex, WindowsIdentity, path_of, play, write};
        let identity = WindowsIdentity { adapter: [18; 32], driver: 43, pix: false };
        let dir = std::env::temp_dir().join(format!(
            "samogon-startup-check-{}-{}",
            std::process::id(),
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()
        ));
        std::fs::create_dir(&dir).unwrap();
        let mut store = Store::new(&dir, Scope::NativeWindows(Some(identity)), 0);
        let (table, _) = example();
        let name = "a".repeat(32);
        let blob = table.entries[&[b'a'; 32]].clone();
        let pack = Pack::default();
        assert!(pack.table.set(Mutex::new(Some(table))).is_ok());
        store.startup = Some(pack);
        store.play = Some(play::Play::for_preload(false));
        *store.warm_index.lock().unwrap() = Some(Arc::new(WarmIndex::local(true)));
        let source = store.entries.as_deref().unwrap();
        write(source, &name, &blob, false);
        assert!(store.from_startup(source, &name, || false).is_none());
        assert_eq!(store.from_startup(source, &name, || true), Some(blob));
        assert!(store.from_startup(source, &"b".repeat(32), || true).is_none());
        std::fs::remove_file(path_of(source, &name)).unwrap();
        // HOLD changed while opening a pack. Its positive snapshot may
        // no longer be trusted, even if the late-load window is active.
        let first = std::cell::Cell::new(true);
        assert!(store.from_startup(source, &name, || first.replace(false)).is_none());
        store.discard_index();
        store.startup.as_ref().unwrap().world.store(true, Relaxed);
        assert!(store.from_startup(source, &name, || false).is_none());
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn finish_closes_the_late_window_and_cannot_reopen_or_allocate_it() {
        let pack = Pack::default();
        assert!(!pack.include_world());
        let (table, _) = example();
        let data = table.entries[&[b'a'; 32]].clone();
        assert!(pack.table.set(Mutex::new(Some(table))).is_ok());
        pack.world.store(true, Relaxed);
        let scope = Path::new("adapter1-driver2-plain");
        let name = "a".repeat(32);
        assert!(pack.world());
        assert_eq!(pack.find(scope, &name), Some(data.clone()));
        assert!(pack.finish(scope).is_none());
        assert!(!pack.world());
        pack.record(&name, Some(&data));
        assert!(pack.find(scope, &name).is_none());
        assert!(!pack.include_world());
        assert!(pack.finish(scope).is_none());
    }

    #[test]
    fn only_a_whole_file_in_its_original_device_scope_can_supply_data() {
        let (table, data) = example();
        let read = |dir: &str, data: &[u8]| {
            Table::load(Path::new(dir), Cursor::new(data), data.len() as u64, LIMIT)
        };
        let scope = "adapter1-driver2-plain";
        let loaded = read(scope, &data).unwrap();
        assert_eq!(loaded.entries, table.entries);
        assert!(!loaded.should_write());
        for elsewhere in [
            "adapter2-driver2-plain",
            "adapter1-driver3-plain",
            "adapter1-driver2-pix",
        ] {
            assert!(read(elsewhere, &data).is_err());
        }
        for i in [0, 7, 8, 39, 43, 44, 75, 76, 80, 85, data.len() - 1] {
            let mut damaged = data.clone();
            damaged[i] ^= 1;
            assert!(read(scope, &damaged).is_err(), "offset {i}");
            assert!(read(scope, &data[..i]).is_err());
        }
        let mut padded = data.clone();
        padded.push(0);
        assert!(read(scope, &padded).is_err());
        assert!(Table::load(Path::new(scope), Cursor::new(&data), u64::MAX, LIMIT).is_err());
    }

    #[test]
    fn large_needs_an_explicit_option_and_real_memory_headroom() {
        let gb = 1u64 << 30;
        assert_eq!(cap(false, true, 16 * gb, 32 * gb), 0);
        assert_eq!(cap(true, true, 2 * gb, 32 * gb), 0);
        assert_eq!(cap(true, true, 9 * gb, 5 * gb), 0);
        assert_eq!(cap(true, false, 8 * gb, 10 * gb), LIMIT);
        assert_eq!(cap(true, true, 4 * gb, 10 * gb), LIMIT);
        assert_eq!(cap(true, true, 5 * gb, 7 * gb), LIMIT);
        assert_eq!(cap(true, true, 5 * gb, 8 * gb), LARGE);
        let (table, data) = example();
        let scope = Path::new("adapter1-driver2-plain");
        let read = |cap| Table::load(scope, Cursor::new(&data), data.len() as u64, cap);
        assert!(read(table.bytes - 1).is_err());
        assert_eq!(read(table.bytes).unwrap().entries, table.entries);
    }

    #[test]
    fn secondary_file_falls_back_to_matching_package_then_checks_scope_on_reopen() {
        let root = std::env::temp_dir().join(format!(
            "samogon-start-test-{}-{}",
            std::process::id(),
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()
        ));
        std::fs::create_dir(&root).unwrap();
        let slow = root.join("adapter-driver-plain");
        let fast = root.join("local");
        std::fs::create_dir(&slow).unwrap();
        std::fs::create_dir(&fast).unwrap();
        let (table, _) = example();
        table.save(&slow, File::create(slow.join(FILE)).unwrap()).unwrap();
        std::fs::write(fast.join(FILE), b"truncated").unwrap();
        let seed = Table::open(&slow, LARGE, Some(fast.clone()));
        assert_eq!(seed.entries, table.entries);
        let busy = fast.join(FILE).with_extension(format!("{}-0.tmp", std::process::id()));
        std::fs::write(&busy, b"do not replace").unwrap();
        Snapshot { dir: slow.clone(), table: seed }.publish().unwrap();
        assert_eq!(std::fs::read(&busy).unwrap(), b"do not replace");
        std::fs::remove_file(busy).unwrap();
        std::fs::remove_file(slow.join(FILE)).unwrap();
        let loaded = Table::open(&slow, LARGE, Some(fast.clone()));
        assert_eq!(loaded.entries, table.entries);
        assert!(!loaded.should_write());
        for other in ["other-device", "other-driver", "adapter-driver-pix"] {
            let check = Table::open(&root.join(other), LARGE, Some(fast.clone()));
            assert!(check.entries.is_empty());
        }
        std::fs::remove_file(fast.join(FILE)).unwrap();
        std::fs::remove_dir(fast).unwrap();
        std::fs::remove_dir(slow).unwrap();
        std::fs::remove_dir(root).unwrap();
    }

    #[test]
    fn a_full_startup_pack_recycles_only_unused_entries() {
        let scope = Path::new("adapter1-driver2-plain");
        let (sample, data) = example();
        let limit = sample.bytes;
        let mut t = Table::load(scope, Cursor::new(&data), data.len() as u64, limit).unwrap();
        let a = [b'a'; 32];
        let f = [b'f'; 32];
        t.protect(&a);
        t.protect(&a);
        let old = t.entries.clone();
        let huge: Arc<[u8]> = Arc::from(vec![1; limit]);
        t.insert(f, &huge, limit);
        assert_eq!(t.entries, old, "an impossible insertion must evict nothing");
        let pair: Arc<[u8]> = Arc::from([5; 258]);
        t.insert(f, &pair, limit);
        assert_eq!(t.evicted, 2);
        assert_eq!(t.bytes, limit);
        assert_eq!(t.unused_bytes, 129);
        assert_eq!(t.entries[&a], old[&a]);
        assert_eq!(t.entries[&f], pair);
        assert!(!t.should_write(), "do not republish a large file on every tiny change");
        t.remove(&[b'd'; 32]);
        assert_eq!(t.unused_bytes, 0);
        t.insert(a, &Arc::from([9; 200]), limit);
        assert_eq!(t.bytes, 458);
        assert!(t.should_write());
        let mut out = Vec::new();
        t.save(scope, &mut out).unwrap();
        let reread = Table::load(scope, Cursor::new(&out), out.len() as u64, limit).unwrap();
        assert_eq!(reread.entries, t.entries);
        assert_eq!(reread.unused_bytes, t.bytes);
    }

    #[test]
    fn a_full_key_index_can_learn_the_current_workload() {
        let scope = Path::new("adapter1-driver2-plain");
        let mut t = Table::default();
        let k = |n: usize| key(&format!("{n:032x}")).unwrap();
        let data: Arc<[u8]> = Arc::from([2]);
        for i in 0..MAX_KEYS {
            t.insert(k(i), &data, LIMIT);
        }
        let mut saved = Vec::new();
        t.save(scope, &mut saved).unwrap();
        let mut t = Table::load(scope, Cursor::new(&saved), saved.len() as u64, LIMIT).unwrap();
        t.protect(&k(0));
        for n in MAX_KEYS..MAX_KEYS + REBUILD {
            t.insert(k(n), &data, LIMIT);
        }
        assert_eq!((t.entries.len(), t.bytes, t.evicted), (MAX_KEYS, MAX_KEYS, REBUILD));
        assert!(t.entries.contains_key(&k(0)));
        assert!(t.entries.contains_key(&k(MAX_KEYS)));
        assert!(t.should_write());
        for n in 0..MAX_KEYS {
            t.protect(&k(n));
        }
        t.insert(k(MAX_KEYS * 2), &data, LIMIT);
        assert_eq!(t.evicted, REBUILD);
        assert_eq!(t.unused_bytes, 0);
    }

    #[test]
    fn bounded_and_rejected_entries_are_never_kept() {
        let mut t = Table::default();
        let a = [b'a'; 32];
        let b = [b'b'; 32];
        let blob: Arc<[u8]> = Arc::from([5; 7]);
        t.insert(a, &blob, 7);
        t.insert(a, &blob, 100);
        t.insert(b, &blob, 13);
        assert_eq!(t.bytes, 7);
        assert_eq!(t.entries.len(), 1);
        assert!(!t.should_write());
        t.remove(&a);
        assert!(t.should_write());
        assert_eq!(t.bytes, 0);
        assert!(t.entries.is_empty());
        assert!(key("../bad").is_none());
        assert!(key(&"g".repeat(32)).is_none());
        let pack = Pack::default();
        assert!(pack.finish(Path::new("unused")).is_none());
        pack.record(&"a".repeat(32), Some(&blob));
        assert!(pack.find(Path::new("unused"), &"a".repeat(32)).is_none());
    }
}
