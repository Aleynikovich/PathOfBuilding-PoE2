//! The disk cache: one folder per game version, named by its key, holding the files found in the index, the
//! pictures as PNG and the extracted tables. Files are named by the hash of the game's path, never by its text.

use crate::index::{Hashes, Location};
use crate::{Error, Result};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::thread::JoinHandle;

/// The list of files found in the index, kept so that the index needn't be read again for them.
pub(crate) const RECORDS: &str = "records.json";
/// Bumped when the records file changes shape: an older one is then ignored.
const RECORDS_FORMAT: u32 = 1;
/// A records file for a few thousand pictures is a few hundred KB.
const LARGEST_RECORDS: u64 = 64 * 1024 * 1024;

/// Whether a folder name is a version key: 16 lower-case hex digits. Only such folders, and those set aside from them
/// below, are ever deleted.
pub(crate) fn is_key(name: &str) -> bool {
    name.len() == 16 && name.bytes().all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'))
}

/// Whether a folder name is one [`remove_other_versions`] set aside: `<key>.<process>.<number>.old`.
fn is_set_aside(name: &str) -> bool {
    name.ends_with(".old") && name.get(..16).is_some_and(is_key) && name.as_bytes().get(16) == Some(&b'.')
}

/// Deletes the folders of other game versions next to `keep`. Each is renamed out of the way at once and deleted on
/// a thread of its own, since a few thousand pictures take a while to delete and nothing should wait for that;
/// folders a crash left half deleted go the same way. A folder in use elsewhere stays until next time. The thread is
/// returned for tests to wait on.
pub(crate) fn remove_other_versions(root: &Path, keep: &str) -> Option<JoinHandle<()>> {
    static SET_ASIDE: AtomicU64 = AtomicU64::new(0);
    let entries = std::fs::read_dir(root).ok()?;
    let mut doomed = Vec::new();
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if !entry.file_type().is_ok_and(|kind| kind.is_dir()) {
            continue;
        }
        if is_set_aside(&name) {
            doomed.push(entry.path());
        } else if is_key(&name) && name != keep {
            let aside = root.join(format!("{name}.{}.{}.old", std::process::id(), SET_ASIDE.fetch_add(1, Ordering::Relaxed)));
            if std::fs::rename(entry.path(), &aside).is_ok() {
                doomed.push(aside);
            }
        }
    }
    if doomed.is_empty() {
        return None;
    }
    std::thread::Builder::new()
        .name("gameart-cleanup".to_string())
        .spawn(move || {
            for dir in doomed {
                let _ = std::fs::remove_dir_all(dir);
            }
        })
        .ok()
}

/// Deletes the temporary files a crash left in `dir`.
pub(crate) fn remove_leftovers(dir: &Path) {
    let Ok(entries) = std::fs::read_dir(dir) else { return };
    for entry in entries.flatten() {
        if entry.file_name().to_string_lossy().ends_with(".tmp") {
            let _ = std::fs::remove_file(entry.path());
        }
    }
}

/// Writes a file so that readers only ever see it whole: to a name of its own first, then renamed into place.
/// Two writers of the same picture both succeed, as the bytes they write are the same; a file in use that holds
/// other bytes, such as an older list of the game's files, wasn't written.
pub fn write_whole(path: &Path, bytes: &[u8]) -> Result<()> {
    static WRITES: AtomicU64 = AtomicU64::new(0);
    let dir = path.parent().ok_or_else(|| Error::new(format!("{} has no folder", path.display())))?;
    std::fs::create_dir_all(dir).map_err(|e| Error::new(format!("can't make {}: {e}", dir.display())))?;
    let name = path.file_name().map(|name| name.to_string_lossy().into_owned()).unwrap_or_default();
    let temporary = dir.join(format!("{name}.{}.{}.tmp", std::process::id(), WRITES.fetch_add(1, Ordering::Relaxed)));
    let written = std::fs::File::create(&temporary).and_then(|mut file| file.write_all(bytes));
    if let Err(error) = written {
        let _ = std::fs::remove_file(&temporary);
        return Err(Error::new(format!("can't write {}: {error}", temporary.display())));
    }
    if let Err(error) = std::fs::rename(&temporary, path) {
        let _ = std::fs::remove_file(&temporary);
        // Another writer put the same file there first, and it is in use
        let same = std::fs::metadata(path).is_ok_and(|meta| meta.is_file() && meta.len() == bytes.len() as u64) && std::fs::read(path).is_ok_and(|there| there == bytes);
        if same {
            return Ok(());
        }
        return Err(Error::new(format!("can't write {}: {error}", path.display())));
    }
    Ok(())
}

/// What is known of the files asked for so far: where each is, or that the game hasn't got it.
#[derive(Debug, Default)]
pub(crate) struct Records {
    bundles: Vec<String>,
    numbers: HashMap<String, u32>,
    files: HashMap<u64, Option<(u32, u32, u32)>, Hashes>,
}

#[derive(Serialize, Deserialize)]
struct Saved {
    format: u32,
    bundles: Vec<String>,
    /// [path hash, bundle number, offset, size]
    files: Vec<(u64, u32, u32, u32)>,
    /// Path hashes the index hasn't got.
    missing: Vec<u64>,
}

impl Records {
    pub(crate) fn len(&self) -> usize {
        self.files.len()
    }

    pub(crate) fn knows(&self, hash: u64) -> bool {
        self.files.contains_key(&hash)
    }

    /// Where the file is; None when unknown or not in the game.
    pub(crate) fn location(&self, hash: u64) -> Option<Location> {
        let (bundle, offset, size) = (*self.files.get(&hash)?)?;
        Some(Location { bundle: self.bundles.get(bundle as usize)?.clone(), offset, size })
    }

    pub(crate) fn found(&mut self, hash: u64, location: Location) {
        let next = self.bundles.len() as u32;
        let number = *self.numbers.entry(location.bundle.clone()).or_insert(next);
        if number == next {
            self.bundles.push(location.bundle);
        }
        self.files.insert(hash, Some((number, location.offset, location.size)));
    }

    pub(crate) fn missing(&mut self, hash: u64) {
        self.files.insert(hash, None);
    }

    /// The records saved in `path`; empty when there are none or they can't be used.
    pub(crate) fn load(path: &Path) -> Records {
        let readable = std::fs::metadata(path).is_ok_and(|meta| meta.len() <= LARGEST_RECORDS);
        let saved: Option<Saved> = readable.then(|| std::fs::read(path).ok()).flatten().and_then(|bytes| serde_json::from_slice(&bytes).ok());
        let Some(saved) = saved.filter(|saved| saved.format == RECORDS_FORMAT) else { return Records::default() };
        let mut records = Records::default();
        for (hash, bundle, offset, size) in saved.files {
            // A file whose bundle isn't listed means the records are damaged: none of them is trusted
            let Some(name) = saved.bundles.get(bundle as usize) else { return Records::default() };
            records.found(hash, Location { bundle: name.clone(), offset, size });
        }
        for hash in saved.missing {
            records.missing(hash);
        }
        records
    }

    pub(crate) fn save(&self, path: &Path) -> Result<()> {
        let mut files = Vec::new();
        let mut missing = Vec::new();
        for (hash, place) in &self.files {
            match place {
                Some((bundle, offset, size)) => files.push((*hash, *bundle, *offset, *size)),
                None => missing.push(*hash),
            }
        }
        files.sort_unstable();
        missing.sort_unstable();
        let saved = Saved { format: RECORDS_FORMAT, bundles: self.bundles.clone(), files, missing };
        let bytes = serde_json::to_vec(&saved).map_err(|e| Error::new(format!("can't write the list of the game's files: {e}")))?;
        write_whole(path, &bytes)
    }
}

/// Where the PNG of a picture is cached.
pub(crate) fn picture_path(dir: &Path, hash: u64) -> PathBuf {
    dir.join("png").join(format!("{hash:016x}.png"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keys_and_other_versions() {
        assert!(is_key("0123456789abcdef"));
        for name in ["0123456789ABCDEF", "0123456789abcde", "tables", "..", "0123456789abcdeg"] {
            assert!(!is_key(name), "{name}");
        }
        for name in ["aaaaaaaaaaaaaaaa.1.2.old", "aaaaaaaaaaaaaaaa.old"] {
            assert!(is_set_aside(name), "{name}");
        }
        for name in ["aaaaaaaaaaaaaaaa", "aaaaaaaaaaaaaaa.1.old", "AAAAAAAAAAAAAAAA.1.old", "aaaaaaaaaaaaaaaa-1.old", "aaaaaaaaaaaaaaaa.1.older", "tables.old", ".old"] {
            assert!(!is_set_aside(name), "{name}");
        }
        let root = crate::tests::scratch("cache-versions");
        // Two older versions, one with many pictures; the current one; a version a crash left half deleted; others
        for name in ["aaaaaaaaaaaaaaaa", "bbbbbbbbbbbbbbbb", "dddddddddddddddd.7.0.old", "somethingelse", "eeeeeeeeeeeeeeee-not-a-key"] {
            std::fs::create_dir_all(root.join(name).join("png")).unwrap();
        }
        for n in 0..500 {
            std::fs::write(root.join("aaaaaaaaaaaaaaaa").join("png").join(format!("{n:016x}.png")), b"picture").unwrap();
        }
        std::fs::create_dir_all(root.join("ffffffffffffffff").join("png")).unwrap();
        std::fs::write(root.join("cccccccccccccccc"), b"a file, not a folder").unwrap();
        let cleanup = remove_other_versions(&root, "bbbbbbbbbbbbbbbb");
        // Out of the way at once, deleted on the thread
        assert!(!root.join("aaaaaaaaaaaaaaaa").exists() && !root.join("ffffffffffffffff").exists());
        cleanup.expect("there was something to delete").join().unwrap();
        let mut left: Vec<String> = std::fs::read_dir(&root).unwrap().flatten().map(|entry| entry.file_name().to_string_lossy().into_owned()).collect();
        left.sort();
        assert_eq!(left, ["bbbbbbbbbbbbbbbb", "cccccccccccccccc", "eeeeeeeeeeeeeeee-not-a-key", "somethingelse"]);
        // Nothing to delete: no thread
        assert!(remove_other_versions(&root, "bbbbbbbbbbbbbbbb").is_none());
        assert!(remove_other_versions(&root.join("not there"), "bbbbbbbbbbbbbbbb").is_none());
    }

    #[test]
    fn writes_whole_files_even_two_at_once() {
        let dir = crate::tests::scratch("cache-write");
        let path = dir.join("png").join("0000000000000001.png");
        std::thread::scope(|scope| {
            for _ in 0..8 {
                scope.spawn(|| write_whole(&path, &[7u8; 100_000]).unwrap());
            }
        });
        assert_eq!(std::fs::read(&path).unwrap(), vec![7u8; 100_000]);
        let left: Vec<_> = std::fs::read_dir(path.parent().unwrap()).unwrap().flatten().map(|entry| entry.file_name()).collect();
        assert_eq!(left.len(), 1, "{left:?}");
        std::fs::write(dir.join("png").join("x.png.1.2.tmp"), b"cut off").unwrap();
        remove_leftovers(&dir.join("png"));
        assert_eq!(std::fs::read_dir(dir.join("png")).unwrap().count(), 1);
    }

    /// A file held open by a program that doesn't let others replace it, as an indexer or a backup tool may: it
    /// counts as written only when it holds the same bytes already.
    #[cfg(windows)]
    #[test]
    fn a_file_in_use_counts_as_written_only_if_it_is_the_same() {
        use std::os::windows::fs::OpenOptionsExt;
        let dir = crate::tests::scratch("cache-in-use");
        let path = dir.join(RECORDS);
        std::fs::write(&path, b"older records").unwrap();
        // Shared for reading only
        let held = std::fs::File::options().read(true).share_mode(1).open(&path).unwrap();
        assert!(write_whole(&path, b"older records").is_ok());
        assert!(write_whole(&path, b"newer records").is_err());
        drop(held);
        assert_eq!(std::fs::read(&path).unwrap(), b"older records");
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 1, "a temporary file stays");
        write_whole(&path, b"newer records").unwrap();
        assert_eq!(std::fs::read(&path).unwrap(), b"newer records");
    }

    #[test]
    fn records_survive_a_save() {
        let dir = crate::tests::scratch("cache-records");
        let path = dir.join(RECORDS);
        let mut records = Records::default();
        records.found(1, Location { bundle: "Tiny.V2".into(), offset: 5, size: 6 });
        records.found(2, Location { bundle: "Other".into(), offset: 7, size: 8 });
        records.found(3, Location { bundle: "Tiny.V2".into(), offset: 9, size: 10 });
        records.missing(4);
        records.save(&path).unwrap();
        let loaded = Records::load(&path);
        assert_eq!(loaded.len(), 4);
        assert_eq!(loaded.location(3), Some(Location { bundle: "Tiny.V2".into(), offset: 9, size: 10 }));
        assert!(loaded.knows(4) && loaded.location(4).is_none());
        assert!(!loaded.knows(5));
        // Damaged, cut off or from another format: nothing is trusted
        for text in ["{\"format\":1,\"bundles\":[],\"files\":[[1,0,0,0]],\"missing\":[]}", "{\"format\":1,\"bund", "{\"format\":9,\"bundles\":[],\"files\":[],\"missing\":[5]}", "garbage"] {
            std::fs::write(&path, text).unwrap();
            assert_eq!(Records::load(&path).len(), 0, "{text}");
        }
        assert_eq!(Records::load(&dir.join("none.json")).len(), 0);
    }
}
