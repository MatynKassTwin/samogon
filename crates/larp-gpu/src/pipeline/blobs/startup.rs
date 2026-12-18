//! Optional sequential copy of blobs that a native desktop run actually
//! loaded during the menu hold. Thousands of small random reads on a cold
//! hard disk can stall several workers behind a single seek queue. This is
//! never an identity or an index of its own. Names still come from the full
//! pipeline keys and must exist in the active adapter/driver/PIX directory.
//! The individual verified files remain authoritative and the only fallback.

use std::collections::HashMap;
use std::fs::File;
use std::io::{self, BufReader, BufWriter, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Instant;

use super::canonical_hex;

const FILE: &str = "samogon-start-v1.bin";
const TAG: &[u8; 8] = b"SAMPSO01";
const LIMIT: usize = 512 << 20;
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

fn room() -> bool {
    use windows_sys::Win32::System::SystemInformation::{GlobalMemoryStatusEx, MEMORYSTATUSEX};
    // SAFETY: MEMORYSTATUSEX consists solely of integer counters.
    let mut m = MEMORYSTATUSEX {
        dwLength: std::mem::size_of::<MEMORYSTATUSEX>() as u32,
        ..unsafe { std::mem::zeroed() }
    };
    // SAFETY: the initialized structure is exclusively borrowed for the call.
    let ok = unsafe { GlobalMemoryStatusEx(&mut m) };
    ok != 0 && m.ullAvailPhys >= 3 << 30 && m.ullAvailPageFile >= 6 << 30
}

#[derive(Default)]
struct Table {
    entries: HashMap<Key, Arc<[u8]>>,
    bytes: usize,
    added: usize,
    hits: usize,
    refused: bool,
}

impl Table {
    fn insert(&mut self, k: Key, blob: &Arc<[u8]>, limit: usize) {
        let n = blob.len();
        if n == 0 || n > MAX_ENTRY || self.entries.len() >= MAX_KEYS || self.bytes + n > limit {
            return;
        }
        if let std::collections::hash_map::Entry::Vacant(slot) = self.entries.entry(k) {
            slot.insert(Arc::clone(blob));
            self.bytes += n;
            self.added += 1;
        }
    }

    fn remove(&mut self, k: &Key) {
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

    fn load(dir: &Path, mut input: impl Read, len: u64) -> io::Result<Self> {
        fn invalid() -> io::Error {
            io::ErrorKind::InvalidData.into()
        }
        let max = OVERHEAD + MAX_KEYS * RECORD + LIMIT;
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
                || table.bytes + n > LIMIT
                || table.entries.contains_key(&k)
            {
                return Err(invalid());
            }
            let mut data = vec![0; n];
            get(&mut data)?;
            table.entries.insert(k, Arc::from(data));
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
}

#[derive(Default)]
pub(super) struct Pack {
    // At most one sequential read, never under the pending blob map lock.
    // None is final, even if a late worker races the end of the hold.
    table: OnceLock<Mutex<Option<Table>>>,
}

impl Pack {
    pub(super) fn find(&self, dir: &Path, name: &str) -> Option<Arc<[u8]>> {
        let k = key(name)?;
        let table = self.table.get_or_init(|| {
            if !room() {
                tracing::info!("Samogon: skipping startup pack due to low memory");
                return Mutex::new(None);
            }
            let began = Instant::now();
            let load = || {
                let file = File::open(dir.join(FILE))?;
                let len = file.metadata()?.len();
                Table::load(dir, BufReader::with_capacity(1 << 20, file), len)
            };
            let table = match load() {
                Ok(table) => {
                    tracing::info!(entries = table.entries.len(), mib = table.bytes >> 20,
                        ms = began.elapsed().as_millis() as u64, "Samogon: startup pack loaded");
                    table
                }
                Err(e) if e.kind() == io::ErrorKind::NotFound => Table::default(),
                Err(e) => {
                    tracing::warn!(error = %e, "Samogon: invalid startup pack, falling back to individual blobs");
                    Table::default()
                }
            };
            Mutex::new(Some(table))
        });
        let mut guard = table.lock().unwrap_or_else(|e| e.into_inner());
        let table = guard.as_mut()?;
        let hit = Arc::clone(table.entries.get(&k)?);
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
            Some(data) => table.insert(k, data, LIMIT),
            None => table.remove(&k),
        }
    }

    pub(super) fn finish(&self, dir: &Path) -> Option<Snapshot> {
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
    pub(super) fn write(self) {
        let start = Instant::now();
        if let Err(e) = self.publish() {
            tracing::warn!(error = %e, "Samogon: startup pack not saved");
        } else {
            tracing::info!(
                entries = self.table.entries.len(),
                mib = self.table.bytes >> 20,
                ms = start.elapsed().as_millis() as u64,
                "Samogon: startup pack saved"
            );
        }
    }

    fn publish(&self) -> io::Result<()> {
        let tmp = self.dir.join(format!("{FILE}.{}.tmp", std::process::id()));
        let mut file = File::options().create_new(true).write(true).open(&tmp)?;
        let save = self
            .table
            .save(&self.dir, BufWriter::with_capacity(1 << 20, &mut file))
            .and_then(|_| file.sync_data());
        drop(file);
        let done = save.and_then(|_| std::fs::rename(&tmp, self.dir.join(FILE)));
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
    fn only_a_whole_file_in_its_original_device_scope_can_supply_data() {
        let (table, data) = example();
        let read = |dir: &str, data: &[u8]| {
            Table::load(Path::new(dir), Cursor::new(data), data.len() as u64)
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
        assert!(Table::load(Path::new(scope), Cursor::new(&data), u64::MAX).is_err());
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
