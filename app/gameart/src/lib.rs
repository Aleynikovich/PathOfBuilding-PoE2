//! The game's own art and data tables, read at run time from the player's Path of Exile 2 install.
//!
//! Nothing of the game goes into the repository. The Steam install keeps its files in `Bundles2`: bundles of
//! files compressed in 256 KB blocks, and an index (`_.index.bin`) that says which bundle holds each file, filed
//! under the hash of its path. A [`Library`] finds the files it is asked for in the index once, keeps only those,
//! reads just the blocks that hold a file, and caches what it made (pictures as PNG, data tables) on disk in a
//! folder per game version. Everything read from the game's files is checked before it is used: a damaged or
//! changed file is an error, never a crash.

#![forbid(unsafe_code)]

mod bundle;
mod cache;
mod dds;
mod index;
mod install;
mod keyvalues;
mod murmur;
mod oodle;
mod picture;
mod read;

pub use cache::write_whole;
pub use install::{find_install, holds_bundles, index_file, Install};
pub use murmur::hash_path;
pub use picture::Picture;

use cache::Records;
use std::collections::HashSet;
use std::fmt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, UNIX_EPOCH};

/// Anything that went wrong, as a message for a person.
#[derive(Debug, Clone, PartialEq)]
pub struct Error(String);

impl Error {
    pub fn new(message: impl Into<String>) -> Error {
        Error(message.into())
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for Error {}

pub type Result<T> = std::result::Result<T, Error>;

/// The largest file read out of the game: its largest data table is about 25 MB, its pictures a few MB.
const LARGEST_FILE: u64 = 256 * 1024 * 1024;
/// How long a request for paths that aren't known yet waits for others to share its pass over the index.
const GATHER: Duration = Duration::from_millis(25);

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Threads for decompressing: a few, so that the game running next to the app keeps its cores.
fn threads() -> usize {
    std::thread::available_parallelism().map_or(2, |count| (count.get() / 2).clamp(1, 4))
}

/// What identifies a version of the game: the size and time of its index, which every patch rewrites.
fn index_stamp(index: &Path) -> Result<(u64, u128)> {
    let meta = std::fs::metadata(index).map_err(|e| Error::new(format!("can't read the game's index {}: {e}", index.display())))?;
    let modified = meta.modified().ok().and_then(|time| time.duration_since(UNIX_EPOCH).ok()).map_or(0, |since| since.as_nanos());
    Ok((meta.len(), modified))
}

/// The version key of the install in `dir`: 16 hex digits that change whenever the game does, and whenever the way
/// its pictures are made does (`PICTURE_FORMAT`).
pub fn version_key(dir: &Path) -> Result<String> {
    let (len, modified) = index_stamp(&index_file(dir))?;
    Ok(key_of(len, modified, PICTURE_FORMAT))
}

/// Bumped when the pictures made from the game's files change: decoding (dds.rs) or putting layers together
/// (picture.rs). The version key changes with it, so the pictures made before, kept in the key's cache folder and
/// by the window under the key's addresses, are made again.
const PICTURE_FORMAT: u32 = 1;

fn key_of(len: u64, modified: u128, picture_format: u32) -> String {
    format!("{:016x}", murmur::murmur64a(format!("{len}:{modified}:{picture_format}").as_bytes(), 0x9e37_79b9))
}

/// Tables extracted by [`Library::extract_tables`].
#[derive(Debug, Clone, PartialEq)]
pub struct Tables {
    /// The folder they are in, as `<name>.datc64`.
    pub dir: PathBuf,
    /// Names the game has no table for.
    pub missing: Vec<String>,
}

/// Whether a table name is one this reads: lower case letters, digits and underscores, as in `src/Export/spec.lua`.
fn table_name(name: &str) -> bool {
    !name.is_empty() && name.len() <= 64 && name.bytes().all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'_')
}

/// Where the game keeps a data table: `data/balance/` today, `data/` in older versions.
fn table_paths(name: &str) -> [String; 2] {
    [format!("data/balance/{name}.datc64"), format!("data/{name}.datc64")]
}

/// Whether a bundle's name can be used as a path below `Bundles2`: folder names made of the characters the game
/// uses, no `..`, no drive or root.
fn plain_bundle_name(name: &str) -> bool {
    !name.is_empty() && name.split('/').all(|part| !part.is_empty() && part != "." && part != ".." && part.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '-' | '.' | ' ' | '+' | '(' | ')' | '\'')))
}

/// One install of the game and its cache folder for the install's current version.
pub struct Library {
    dir: PathBuf,
    index: PathBuf,
    stamp: (u64, u128),
    key: String,
    folder: PathBuf,
    records: Mutex<Records>,
    /// Held during a pass over the index: one at a time.
    pass: Mutex<()>,
    /// Hashes waiting for the next pass, so that requests that arrive together share one.
    queued: Mutex<HashSet<u64>>,
    passes: AtomicU32,
}

impl Library {
    /// Opens the install in `dir`, with its cache in a folder of `cache_root` named by its version key. The cache
    /// folders of other versions there are deleted, on a thread of their own: opening doesn't wait for that.
    pub fn open(dir: &Path, cache_root: &Path) -> Result<Library> {
        let index = index_file(dir);
        let stamp = index_stamp(&index)?;
        let key = key_of(stamp.0, stamp.1, PICTURE_FORMAT);
        let folder = cache_root.join(&key);
        std::fs::create_dir_all(&folder).map_err(|e| Error::new(format!("can't make the cache folder {}: {e}", folder.display())))?;
        let _deleting = cache::remove_other_versions(cache_root, &key);
        for part in ["png", "tables"] {
            cache::remove_leftovers(&folder.join(part));
        }
        cache::remove_leftovers(&folder);
        let records = Records::load(&folder.join(cache::RECORDS));
        Ok(Library { dir: dir.to_path_buf(), index, stamp, key, folder, records: Mutex::new(records), pass: Mutex::new(()), queued: Mutex::new(HashSet::new()), passes: AtomicU32::new(0) })
    }

    /// The game's folder.
    pub fn dir(&self) -> &Path {
        &self.dir
    }

    /// The version key: it changes whenever the game is patched, and with `PICTURE_FORMAT`.
    pub fn key(&self) -> &str {
        &self.key
    }

    /// The cache folder of this version, for the caller's own files.
    pub fn folder(&self) -> &Path {
        &self.folder
    }

    /// Whether the game on disk is still the version this was opened for. After a patch the files are elsewhere in
    /// the bundles: open the install again.
    pub fn is_current(&self) -> bool {
        index_stamp(&self.index).is_ok_and(|stamp| stamp == self.stamp)
    }

    /// How many paths are known, found or not.
    pub fn known(&self) -> usize {
        lock(&self.records).len()
    }

    /// How many passes over the index this has made; each costs about a tenth of a second and 20 MB for that time.
    pub fn passes(&self) -> u32 {
        self.passes.load(Ordering::Relaxed)
    }

    fn check_current(&self) -> Result<()> {
        if self.is_current() {
            Ok(())
        } else {
            Err(Error::new("Path of Exile 2 was updated while this was open; open it again"))
        }
    }

    /// Makes sure the files with these path hashes are known: one pass over the index for those that aren't,
    /// shared with any other request waiting at the same time. What was found is saved for next time.
    fn learn(&self, hashes: &[u64]) -> Result<()> {
        let unknown: Vec<u64> = {
            let records = lock(&self.records);
            hashes.iter().copied().filter(|hash| !records.knows(*hash)).collect()
        };
        if unknown.is_empty() {
            return Ok(());
        }
        lock(&self.queued).extend(&unknown);
        // The pictures of a pane that just opened arrive a few at a time over a few milliseconds: waiting a moment
        // lets them all into one pass, where the first alone would make a pass and the rest a second one
        std::thread::sleep(GATHER);
        let _pass = lock(&self.pass);
        let mut wanted: HashSet<u64> = std::mem::take(&mut *lock(&self.queued));
        // A pass that failed took these from the queue too
        wanted.extend(unknown);
        {
            let records = lock(&self.records);
            wanted.retain(|hash| !records.knows(*hash));
        }
        if wanted.is_empty() {
            return Ok(());
        }
        self.check_current()?;
        let wanted: Vec<u64> = wanted.into_iter().collect();
        self.passes.fetch_add(1, Ordering::Relaxed);
        let mut found = index::look_up(&self.index, &wanted, threads())?;
        let mut records = lock(&self.records);
        for hash in wanted {
            match found.remove(&hash) {
                Some(location) => records.found(hash, location),
                None => records.missing(hash),
            }
        }
        // Not being able to save it only costs a pass next time
        if let Err(error) = records.save(&self.folder.join(cache::RECORDS)) {
            eprintln!("pob-gameart: {error}");
        }
        Ok(())
    }

    /// Looks up many paths at once, with at most one pass over the index; answers which of them the game has.
    pub fn resolve<S: AsRef<str>>(&self, paths: &[S]) -> Result<Vec<bool>> {
        let hashes: Vec<u64> = paths.iter().map(|path| hash_path(path.as_ref())).collect();
        self.learn(&hashes)?;
        let records = lock(&self.records);
        Ok(hashes.iter().map(|hash| records.location(*hash).is_some()).collect())
    }

    /// The bytes of one of the game's files, such as "Art/2DItems/Rings/Ring1.dds"; None when the game hasn't it.
    pub fn read(&self, path: &str) -> Result<Option<Vec<u8>>> {
        self.read_hash(hash_path(path))
    }

    fn read_hash(&self, hash: u64) -> Result<Option<Vec<u8>>> {
        self.learn(&[hash])?;
        let Some(location) = lock(&self.records).location(hash) else { return Ok(None) };
        if !plain_bundle_name(&location.bundle) {
            return Err(Error::new(format!("the game's index names a bundle '{}', which isn't read", location.bundle)));
        }
        self.check_current()?;
        let bundle = self.dir.join("Bundles2").join(format!("{}.bundle.bin", location.bundle));
        bundle::read_file(&bundle, location.offset, location.size, LARGEST_FILE, threads()).map(Some)
    }

    /// One of the game's pictures (a `.dds` file) decoded, with layered art put together into one picture.
    pub fn picture(&self, path: &str) -> Result<Option<Picture>> {
        let Some(bytes) = self.read(path)? else { return Ok(None) };
        let picture = dds::decode(&bytes).map_err(|e| Error::new(format!("{path}: {e}")))?;
        Ok(Some(picture::finish(path, picture)))
    }

    /// One of the game's pictures as PNG, from the cache when it was made before; None when the game hasn't it.
    pub fn picture_png(&self, path: &str) -> Result<Option<Vec<u8>>> {
        let cached = cache::picture_path(&self.folder, hash_path(path));
        if let Ok(bytes) = std::fs::read(&cached) {
            if picture::whole_png(&bytes) {
                return Ok(Some(bytes));
            }
        }
        let Some(picture) = self.picture(path)? else { return Ok(None) };
        let bytes = picture.png()?;
        // A cache that can't be written only costs making the picture again next time
        if let Err(error) = cache::write_whole(&cached, &bytes) {
            eprintln!("pob-gameart: {error}");
        }
        Ok(Some(bytes))
    }

    /// Extracts the game's data tables by name ("baseitemtypes", as in `src/Export/spec.lua`) into the cache
    /// folder's `tables/`, as `<name>.datc64`. Tables extracted before for this version are kept as they are.
    pub fn extract_tables<S: AsRef<str>>(&self, names: &[S]) -> Result<Tables> {
        let dir = self.folder.join("tables");
        std::fs::create_dir_all(&dir).map_err(|e| Error::new(format!("can't make {}: {e}", dir.display())))?;
        let mut wanted = Vec::new();
        for name in names {
            let name = name.as_ref();
            if !table_name(name) {
                return Err(Error::new(format!("'{name}' isn't a table name")));
            }
            if !dir.join(format!("{name}.datc64")).is_file() {
                wanted.push(name);
            }
        }
        let paths: Vec<String> = wanted.iter().flat_map(|name| table_paths(name)).collect();
        self.resolve(&paths)?;
        let mut missing = Vec::new();
        for name in wanted {
            let mut found = None;
            for path in table_paths(name) {
                if let Some(bytes) = self.read(&path)? {
                    found = Some(bytes);
                    break;
                }
            }
            match found {
                Some(bytes) => cache::write_whole(&dir.join(format!("{name}.datc64")), &bytes)?,
                None => missing.push(name.to_string()),
            }
        }
        Ok(Tables { dir, missing })
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::bundle::tests::stored_bundle;
    use crate::index::tests::index_tables;

    /// An empty folder of the test's own under the target folder.
    pub(crate) fn scratch(name: &str) -> PathBuf {
        let dir = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("..").join("target").join("gameart-tests").join(name);
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    /// A tiny install: one bundle with two files, a picture and a table, and the index that finds them.
    fn tiny_install(dir: &Path) {
        let picture = crate::dds::tests::dds(2, 2, 28, &[200u8; 16]);
        let table = b"\x02\x00\x00\x00rows".to_vec();
        let mut data = picture.clone();
        data.extend(&table);
        std::fs::create_dir_all(dir.join("Bundles2").join("Folders")).unwrap();
        std::fs::write(dir.join("Bundles2").join("Folders").join("things.bundle.bin"), stored_bundle(&data, 64)).unwrap();
        let tables = index_tables(
            &["Folders/things", "../escape"],
            &[
                (hash_path("art/2ditems/rings/ring1.dds"), 0, 0, picture.len() as u32),
                (hash_path("data/balance/words.datc64"), 0, picture.len() as u32, table.len() as u32),
                (hash_path("art/2ditems/evil.dds"), 1, 0, 4),
            ],
        );
        std::fs::write(dir.join("Bundles2").join("_.index.bin"), stored_bundle(&tables, 256)).unwrap();
    }

    #[test]
    fn a_tiny_install_end_to_end() {
        let root = scratch("library-tiny");
        let game = root.join("game");
        let cache_root = root.join("cache");
        tiny_install(&game);
        std::fs::create_dir_all(cache_root.join("0000000000000000")).unwrap();
        let library = Library::open(&game, &cache_root).unwrap();
        assert!(cache::is_key(library.key()));
        assert_eq!(library.key(), version_key(&game).unwrap());
        assert!(!cache_root.join("0000000000000000").exists(), "the old version's cache stays");
        assert!(library.is_current());

        assert_eq!(library.resolve(&["Art/2DItems/Rings/Ring1.dds", "art/nothing.dds"]).unwrap(), vec![true, false]);
        assert_eq!(library.known(), 2);
        let png = library.picture_png("Art/2DItems/Rings/Ring1.dds").unwrap().unwrap();
        assert!(picture::whole_png(&png));
        assert!(cache::picture_path(library.folder(), hash_path("art/2ditems/rings/ring1.dds")).is_file());
        assert_eq!(library.picture_png("art/nothing.dds").unwrap(), None);
        // Both were found in the one pass of resolve, the missing one too
        assert_eq!(library.passes(), 1);
        // A bundle name that would leave Bundles2 is refused
        assert!(library.read("art/2ditems/evil.dds").is_err());

        let tables = library.extract_tables(&["words", "nothere"]).unwrap();
        assert_eq!(tables.missing, vec!["nothere".to_string()]);
        assert_eq!(std::fs::read(tables.dir.join("words.datc64")).unwrap(), b"\x02\x00\x00\x00rows");
        assert!(library.extract_tables(&["../x"]).is_err());

        // What was found is saved: opened again, nothing needs the index. Its bytes are spoilt here while its size
        // and time stay, so a pass over it would fail
        drop(library);
        let index = game.join("Bundles2").join("_.index.bin");
        let modified = std::fs::metadata(&index).unwrap().modified().unwrap();
        let len = std::fs::metadata(&index).unwrap().len() as usize;
        std::fs::write(&index, vec![0u8; len]).unwrap();
        std::fs::File::options().write(true).open(&index).unwrap().set_modified(modified).unwrap();
        let reopened = Library::open(&game, &cache_root).unwrap();
        assert!(reopened.is_current());
        assert!(reopened.known() >= 4);
        assert!(reopened.read("art/2ditems/rings/ring1.dds").unwrap().is_some());
        assert_eq!(reopened.passes(), 0);
        assert!(reopened.read("art/2ditems/never-asked.dds").is_err());

        // A patch: the index changes, and nothing more is read from the bundles until the install is opened again
        std::fs::write(&index, b"patched").unwrap();
        assert!(!reopened.is_current());
        assert!(reopened.read("art/2ditems/rings/ring1.dds").is_err());
        assert_ne!(version_key(&game).unwrap(), reopened.key());
    }

    #[test]
    fn the_key_follows_the_game_and_the_picture_code() {
        let key = key_of(1000, 2000, PICTURE_FORMAT);
        assert!(cache::is_key(&key));
        // Pictures made by other code are another version: another cache folder (the old one is deleted as an older
        // game version's is), and other addresses in the window
        assert_ne!(key, key_of(1000, 2000, PICTURE_FORMAT + 1));
        assert_ne!(key, key_of(1000, 2001, PICTURE_FORMAT));
        assert_ne!(key, key_of(1001, 2000, PICTURE_FORMAT));
    }

    #[test]
    fn requests_that_arrive_together_share_one_pass() {
        let root = scratch("library-together");
        let game = root.join("game");
        tiny_install(&game);
        let library = Library::open(&game, &root.join("cache")).unwrap();
        // A pane's pictures, asked for at once from threads of their own as the window's requests are
        let paths: Vec<String> = (0..12).map(|n| format!("art/2ditems/rings/ring{n}.dds")).collect();
        let start = std::sync::Barrier::new(paths.len());
        std::thread::scope(|scope| {
            for path in &paths {
                let (library, start) = (&library, &start);
                scope.spawn(move || {
                    start.wait();
                    library.read(path).unwrap();
                });
            }
        });
        assert_eq!(library.passes(), 1);
        assert_eq!(library.known(), paths.len());
        assert_eq!(library.resolve(&paths).unwrap().iter().filter(|found| **found).count(), 1);
        assert_eq!(library.passes(), 1);
    }

    #[test]
    fn bundle_names_stay_below_bundles2() {
        for name in ["Tiny.V2", "Streaming/Folders/art/2ditems/weapons/twohandweapons/warstaves", "Folders/a b/c-d_e"] {
            assert!(plain_bundle_name(name), "{name}");
        }
        for name in ["", "../x", "a/../b", "/abs", "a//b", "C:\\x", "a\\b", "x:y", "a/./b"] {
            assert!(!plain_bundle_name(name), "{name}");
        }
    }

    #[test]
    fn table_names() {
        assert!(table_name("baseitemtypes") && table_name("soul_cores2"));
        for name in ["", "BaseItemTypes", "../x", "a.b", "a/b", &"x".repeat(65)] {
            assert!(!table_name(name), "{name}");
        }
    }
}
