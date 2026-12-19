//! Optional local copy of frequently read translation files on the
//! launcher's system drive. Only admits the shader converters and their exact
//! content keys. Neither the application shader ABI nor a pipeline key changes.
//!
//! The original cache remains authoritative on cold misses. Never copy a
//! second file during gameplay. I/O errors disable further promotion, without
//! preventing the game from using the original cache.
use super::{CacheKey, Flight, tempfile_in};
use std::collections::HashSet;
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock, Weak};

const MAX_BYTES: u64 = 2 << 30;
const MAX_FILE: u64 = 8 << 20;
const MAX_FILES: usize = 80_000;
static ACTIVE: OnceLock<Weak<Front>> = OnceLock::new();

pub(super) fn shader(id: &str) -> bool {
    matches!(id, "shader.dxil" | "shader-quad-mask.dxil")
}

#[derive(Debug)]
struct Ledger {
    // Includes previously promoted files removed by decode on a failed
    // read. Never seed the same broken entry from the backing store twice.
    known: HashSet<blake3::Hash>,
    bytes: u64,
}

#[derive(Debug)]
pub(super) struct Front {
    root: PathBuf,
    ledger: Mutex<Ledger>,
    filling: AtomicBool,
    hits: AtomicU64,
    fills: AtomicU64,
}

pub(super) enum Look {
    Hit(PathBuf),
    Cold,
    // The ordinary cache will convert this key again at the missing path.
    Repair(PathBuf),
}

fn canonical(s: &str, n: usize) -> bool {
    s.len() == n
        && s.bytes()
            .all(|c| c.is_ascii_digit() || matches!(c, b'a'..=b'f'))
}

// Accounting is done once on the fast drive. Never traverse links, never
// walk the slow cache, and never prune old entries as a side effect of playing.
fn account(root: &Path) -> io::Result<Ledger> {
    let mut usage = Ledger {
        known: HashSet::new(),
        bytes: 0,
    };
    for d in std::fs::read_dir(root)? {
        let d = d?;
        let name = d.file_name();
        let Some(prefix) = name.to_str().filter(|s| canonical(s, 2)) else {
            continue;
        };
        if !d.file_type()?.is_dir() {
            continue;
        }
        for f in std::fs::read_dir(d.path())? {
            let f = f?;
            let name = f.file_name();
            let Some(suffix) = name.to_str().filter(|s| canonical(s, 62)) else {
                continue;
            };
            if !f.file_type()?.is_file() {
                continue;
            }
            if usage.known.len() >= MAX_FILES {
                return Err(io::Error::other("too many local cache files"));
            }
            if let Ok(hash) = blake3::Hash::from_hex(format!("{prefix}{suffix}")) {
                usage.known.insert(hash);
                usage.bytes = usage.bytes.saturating_add(f.metadata()?.len());
            }
        }
    }
    Ok(usage)
}

impl Front {
    fn new(root: PathBuf) -> io::Result<Self> {
        let ledger = Mutex::new(account(&root)?);
        Ok(Self {
            root,
            ledger,
            filling: AtomicBool::new(true),
            hits: AtomicU64::new(0),
            fills: AtomicU64::new(0),
        })
    }

    pub(super) fn desktop(slow: &Path) -> Option<Arc<Self>> {
        if !cfg!(windows)
            || !slow.ends_with("shaders")
            || std::env::var_os("SAMOGON_MENU").is_none()
        {
            return None;
        }
        let root = PathBuf::from(std::env::var_os("SAMOGON_SHADER_DIR")?);
        if !root.is_absolute() || root == slow || !root.ends_with("shaders") {
            return None;
        }
        let fast =
            larp_core::config::cache_dir_at(&root).and_then(|path| Ok(Arc::new(Self::new(path)?)));
        match fast {
            Ok(fast) => {
                ACTIVE.set(Arc::downgrade(&fast)).ok()?;
                tracing::info!("Samogon: local translation cache active");
                Some(fast)
            }
            Err(e) => {
                tracing::warn!(error=%e, "Samogon: local translation cache unavailable, using package");
                None
            }
        }
    }

    pub(super) fn startup_root() -> Option<PathBuf> {
        ACTIVE.get()?.upgrade().map(|front| front.root.clone())
    }

    pub(super) fn finish() {
        if let Some(front) = ACTIVE.get().and_then(Weak::upgrade) {
            front.filling.store(false, Ordering::Release);
            let ledger = front.ledger.lock().unwrap_or_else(|e| e.into_inner());
            tracing::info!(
                "Samogon local shaders: hits={} added={} files={} mib={}",
                front.hits.load(Ordering::Relaxed),
                front.fills.load(Ordering::Relaxed),
                ledger.known.len(),
                ledger.bytes >> 20
            );
        }
    }

    fn path(&self, key: &CacheKey) -> PathBuf {
        let hex = key.to_hex();
        self.root.join(&hex[..2]).join(&hex[2..])
    }

    pub(super) fn lookup(&self, key: &CacheKey) -> Look {
        let known = self
            .ledger
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .known
            .contains(&key.0);
        if !known {
            return Look::Cold;
        }
        let path = self.path(key);
        if path.is_file() {
            self.hits.fetch_add(1, Ordering::Relaxed);
            Look::Hit(path)
        } else {
            Look::Repair(path)
        }
    }

    pub(super) fn promote(&self, key: &CacheKey, source: &Path) -> Option<PathBuf> {
        if !self.filling.load(Ordering::Acquire) {
            return None;
        }
        let dst = self.path(key);
        if source == dst {
            return None;
        }
        let flight = Flight::new(&dst);
        let _guard = flight.lock().lock().unwrap_or_else(|e| e.into_inner());
        if !self.filling.load(Ordering::Acquire) {
            return None;
        }
        if let Look::Hit(path) = self.lookup(key) {
            return Some(path);
        }
        let from = std::fs::File::open(source).ok()?;
        let n = from.metadata().ok()?.len();
        if n == 0 || n > MAX_FILE {
            return None;
        }
        {
            let mut l = self.ledger.lock().unwrap_or_else(|e| e.into_inner());
            if l.known.len() >= MAX_FILES
                || l.bytes.saturating_add(n) > MAX_BYTES
                || l.known.contains(&key.0)
            {
                return None;
            }
            l.bytes += n;
        }
        let copied = publish(from, n, &dst);
        let mut l = self.ledger.lock().unwrap_or_else(|e| e.into_inner());
        match copied {
            Ok(()) => {
                l.known.insert(key.0);
                self.fills.fetch_add(1, Ordering::Relaxed);
                Some(dst.clone())
            }
            Err(e) => {
                l.bytes -= n;
                if self.filling.swap(false, Ordering::AcqRel) {
                    tracing::warn!(error=%e,"Samogon: local shader copy failed, staying with the package");
                }
                None
            }
        }
    }
}

fn publish(from: std::fs::File, n: u64, dst: &Path) -> io::Result<()> {
    let dir = dst.parent().expect("hashed path");
    std::fs::create_dir_all(dir)?;
    if std::fs::symlink_metadata(dir)?.file_type().is_symlink() {
        return Err(io::Error::other("local shard is a symlink"));
    }
    // Read through the open backing file. A concurrent rename cannot
    // substitute a new file under a live handle. No partial publications.
    let mut bytes = Vec::with_capacity(n as usize);
    from.take(n + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 != n {
        return Err(io::Error::other("length changed"));
    }
    let tmp = tempfile_in(dir);
    let mut out = std::fs::File::options()
        .write(true)
        .create_new(true)
        .open(&tmp)?;
    let written = out.write_all(&bytes);
    drop(out);
    let done = written.and_then(|_| std::fs::rename(&tmp, dst));
    if done.is_err() {
        let _ = std::fs::remove_file(tmp);
    }
    done
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Cache, Converter};
    use std::sync::atomic::AtomicUsize;
    struct Folder(PathBuf);
    impl Folder {
        fn new() -> Self {
            let p = tempfile_in(&std::env::temp_dir());
            std::fs::create_dir(&p).unwrap();
            Self(p)
        }
    }
    impl Drop for Folder {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }
    struct Convert(&'static str, AtomicUsize);
    impl Converter for Convert {
        fn id(&self) -> &'static str {
            self.0
        }
        fn version(&self) -> u32 {
            1
        }
        fn convert(&self, b: &[u8]) -> anyhow::Result<Vec<u8>> {
            self.1.fetch_add(1, Ordering::Relaxed);
            Ok(b.to_owned())
        }
    }
    #[test]
    fn exact_key_seeding_and_decoder_repair() {
        let folder = Folder::new();
        let fast = Folder::new();
        let from = Cache::open(&folder.0).unwrap();
        let tr = Convert("shader.dxil", AtomicUsize::new(0));
        let input = b"example";
        let original = from.get_or_convert(&tr, input).unwrap();
        let front = Arc::new(Front::new(fast.0.clone()).unwrap());
        let cache = Cache {
            root: folder.0.clone(),
            front: Some(front.clone()),
        };
        let hot = cache.get_or_convert(&tr, input).unwrap();
        assert_ne!(hot, original);
        assert!(hot.starts_with(&fast.0));
        assert_eq!(std::fs::read(&hot).unwrap(), input);
        let restart = Cache {
            root: folder.0.clone(),
            front: Some(Arc::new(Front::new(fast.0.clone()).unwrap())),
        };
        assert_eq!(restart.get_or_convert(&tr, input).unwrap(), hot);
        assert_eq!(tr.1.load(Ordering::Relaxed), 1);
        // Same contract as the shader decoder: remove a failed read and
        // ask a second time. It must really convert, even if both copies broke.
        std::fs::remove_file(&hot).unwrap();
        std::fs::write(&original, b"damaged").unwrap();
        assert_eq!(
            std::fs::read(restart.get_or_convert(&tr, input).unwrap()).unwrap(),
            input
        );
        assert_eq!(tr.1.load(Ordering::Relaxed), 2);
        let quad = Convert("shader-quad-mask.dxil", AtomicUsize::new(0));
        assert_ne!(cache.get_or_convert(&quad, input).unwrap(), hot);
        let other = Convert("image.bin", AtomicUsize::new(0));
        assert!(
            cache
                .get_or_convert(&other, input)
                .unwrap()
                .starts_with(&folder.0)
        );
        front.filling.store(false, Ordering::Release);
        assert!(
            cache
                .get_or_convert(&tr, b"new")
                .unwrap()
                .starts_with(&folder.0)
        );
        assert_eq!(cache.get_or_convert(&tr, input).unwrap(), hot);
    }

    #[test]
    fn noncanonical_names_oversized_and_changed_sources_are_ignored() {
        let fast = Folder::new();
        std::fs::write(fast.0.join("tmp"), b"ignore").unwrap();
        let f = Front::new(fast.0.clone()).unwrap();
        let key = CacheKey(blake3::hash(b"key"));
        let src = fast.0.join("sample");
        let file = std::fs::File::create(&src).unwrap();
        file.set_len(MAX_FILE + 1).unwrap();
        drop(file);
        assert!(f.promote(&key, &src).is_none());
        assert!(publish(std::fs::File::open(&src).unwrap(), 5, &f.path(&key)).is_err());
        assert!(!f.path(&key).exists());
        assert!(account(&fast.0).unwrap().known.is_empty());
    }
}
