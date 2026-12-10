//! The game's index of its files, `Bundles2/_.index.bin`: which bundle holds each file, where, and how big.
//!
//! The index is a bundle itself. Decompressed it holds a u32 count of bundles and, for each, its name (u32 length,
//! then the name) and its size (u32); then a u32 count of files and 20 bytes for each: the u64 hash of its path,
//! u32 bundle, u32 offset, u32 size. The directories and the paths themselves come after, and aren't needed: a
//! file is looked up by the hash of its path. The index has about 4.3 million files and is 150 MB decompressed, so
//! it is never kept: one pass reads it a few blocks at a time and keeps only the files asked for.

use crate::bundle::{self, Head};
use crate::read::{u32_at, u64_at};
use crate::{Error, Result};
use std::collections::{HashMap, HashSet};
use std::fs::File;
use std::hash::{BuildHasherDefault, Hasher};
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

/// A bundle's name is a folder path of a few dozen characters.
const LONGEST_NAME: u32 = 4096;
/// All bundle names together: the game's are about 3 MB. Without a limit, a damaged index could name 2^24 bundles of
/// the longest names, which a pass would keep.
const MOST_NAME_BYTES: usize = 64 * 1024 * 1024;
/// Far more than the game has (65,055 bundles, 4,325,204 files), as a check that the counts are counts.
const MOST_BUNDLES: u32 = 1 << 24;
const MOST_FILES: u32 = 1 << 28;
/// Decompressed bytes handled at once: enough blocks to share out over a few threads.
const BATCH: u64 = 2 * 1024 * 1024;
/// Bytes per file in the index.
const FILE_RECORD: usize = 20;

/// Where a file is: `size` bytes at `offset` in the bundle `bundle`, decompressed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Location {
    pub bundle: String,
    pub offset: u32,
    pub size: u32,
}

/// The path hashes are hashes already: a hash map needn't hash them again.
#[derive(Default)]
pub(crate) struct Same(u64);

impl Hasher for Same {
    fn finish(&self) -> u64 {
        self.0
    }

    fn write(&mut self, bytes: &[u8]) {
        for byte in bytes {
            self.0 = self.0.rotate_left(8) ^ u64::from(*byte);
        }
    }

    fn write_u64(&mut self, value: u64) {
        self.0 = value;
    }
}

pub(crate) type Hashes = BuildHasherDefault<Same>;

#[derive(Debug, Clone, Copy, PartialEq)]
enum Stage {
    BundleCount,
    Bundles(u32),
    FileCount,
    Files(u32),
    Done,
}

/// The bundle and file tables, read as the decompressed bytes arrive. Bytes that end mid-record wait for the next.
struct Tables<'w> {
    wanted: &'w HashSet<u64, Hashes>,
    stage: Stage,
    pending: Vec<u8>,
    /// Every bundle's name, one after another, and where each ends: the files found name them by number.
    names: Vec<u8>,
    ends: Vec<usize>,
    found: HashMap<u64, (u32, u32, u32), Hashes>,
}

impl Tables<'_> {
    fn feed(&mut self, data: &[u8]) -> Result<()> {
        self.pending.extend_from_slice(data);
        let Tables { wanted, stage, pending, names, ends, found } = self;
        let bytes = pending.as_slice();
        let mut at = 0;
        loop {
            match *stage {
                Stage::BundleCount | Stage::FileCount => {
                    let Some(count) = u32_at(bytes, at) else { break };
                    at += 4;
                    *stage = if *stage == Stage::BundleCount {
                        if count > MOST_BUNDLES {
                            return Err(Error::new(format!("the index says it has {count} bundles")));
                        }
                        Stage::Bundles(count)
                    } else {
                        if count > MOST_FILES {
                            return Err(Error::new(format!("the index says it has {count} files")));
                        }
                        Stage::Files(count)
                    };
                }
                Stage::Bundles(0) => *stage = Stage::FileCount,
                Stage::Bundles(left) => {
                    let Some(len) = u32_at(bytes, at) else { break };
                    if len > LONGEST_NAME {
                        return Err(Error::new(format!("the index names a bundle with {len} characters")));
                    }
                    let start = at + 4;
                    let end = start + len as usize;
                    // The name and the u32 after it must both be here
                    let (Some(name), Some(_)) = (bytes.get(start..end), u32_at(bytes, end)) else { break };
                    if names.len() + name.len() > MOST_NAME_BYTES {
                        return Err(Error::new(format!("the index's bundle names are over {} MB together", MOST_NAME_BYTES >> 20)));
                    }
                    names.extend_from_slice(name);
                    ends.push(names.len());
                    at = end + 4;
                    *stage = Stage::Bundles(left - 1);
                }
                Stage::Files(0) => *stage = Stage::Done,
                Stage::Files(left) => {
                    let whole = ((bytes.len() - at) / FILE_RECORD).min(left as usize);
                    if whole == 0 {
                        break;
                    }
                    let records = bytes.get(at..at + whole * FILE_RECORD).unwrap_or_default();
                    for record in records.as_chunks::<FILE_RECORD>().0 {
                        let (Some(hash), Some(bundle), Some(offset), Some(size)) = (u64_at(record, 0), u32_at(record, 8), u32_at(record, 12), u32_at(record, 16)) else { continue };
                        if wanted.contains(&hash) {
                            found.entry(hash).or_insert((bundle, offset, size));
                        }
                    }
                    at += whole * FILE_RECORD;
                    *stage = Stage::Files(left - whole as u32);
                }
                Stage::Done => break,
            }
        }
        pending.drain(..at);
        Ok(())
    }

    fn done(&self) -> bool {
        self.stage == Stage::Done
    }

    /// The files found, with the names of their bundles.
    fn finish(self) -> Result<HashMap<u64, Location>> {
        let mut found = HashMap::with_capacity(self.found.len());
        for (hash, (bundle, offset, size)) in self.found {
            let index = bundle as usize;
            let start = if index == 0 { Some(0) } else { self.ends.get(index - 1).copied() };
            let name = start.zip(self.ends.get(index).copied()).and_then(|(start, end)| self.names.get(start..end)).ok_or_else(|| Error::new(format!("a file in the index names bundle {bundle}, which isn't there")))?;
            let bundle = String::from_utf8(name.to_vec()).map_err(|_| Error::new(format!("bundle {bundle} has a name that isn't text")))?;
            found.insert(hash, Location { bundle, offset, size });
        }
        Ok(found)
    }
}

/// Decompresses the open index file a batch of blocks at a time and reads its tables; stops after the table of files.
fn scan(file: &mut File, head: &Head, wanted: &HashSet<u64, Hashes>, threads: usize) -> Result<HashMap<u64, Location>> {
    let mut tables = Tables { wanted, stage: Stage::BundleCount, pending: Vec::new(), names: Vec::new(), ends: Vec::new(), found: HashMap::default() };
    file.seek(SeekFrom::Start(head.data_start)).map_err(|e| Error::new(format!("can't read the game's index: {e}")))?;
    let mut compressed = Vec::new();
    let mut output = Vec::new();
    let mut block = 0;
    while block < head.blocks.len() && !tables.done() {
        // Blocks up to BATCH bytes decompressed, and at least one
        let mut end = block + 1;
        while end < head.blocks.len() && (end + 1 - block) as u64 * head.granularity <= BATCH {
            end += 1;
        }
        let blocks = block..end;
        let (_, packed) = head.compressed_extent(&blocks)?;
        let (first_start, _) = head.block_extent(blocks.start);
        let (last_start, last_len) = head.block_extent(blocks.end - 1);
        // Bounded by the file (read_head checked every block lies in it) and by BATCH or one block
        compressed.resize(packed as usize, 0);
        file.read_exact(&mut compressed).map_err(|e| Error::new(format!("can't read the game's index: {e}")))?;
        output.resize((last_start + last_len - first_start) as usize, 0);
        head.decompress(blocks.start, &compressed, &mut output, threads)?;
        tables.feed(&output)?;
        block = end;
    }
    if !tables.done() {
        return Err(Error::new("the game's index ends before its table of files does"));
    }
    tables.finish()
}

/// One pass over the index at `path`, keeping the files whose path hashes are `wanted`.
pub(crate) fn look_up(path: &Path, wanted: &[u64], threads: usize) -> Result<HashMap<u64, Location>> {
    let wanted: HashSet<u64, Hashes> = wanted.iter().copied().collect();
    let mut file = File::open(path).map_err(|e| Error::new(format!("can't open the game's index {}: {e}", path.display())))?;
    let len = file.metadata().map_err(|e| Error::new(format!("can't read the game's index {}: {e}", path.display())))?.len();
    let head = bundle::read_head(&mut file, len)?;
    scan(&mut file, &head, &wanted, threads)
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::bundle::tests::stored_bundle;

    /// An index's tables as the game writes them, before compression.
    pub(crate) fn index_tables(bundles: &[&str], files: &[(u64, u32, u32, u32)]) -> Vec<u8> {
        let mut bytes = Vec::new();
        bytes.extend((bundles.len() as u32).to_le_bytes());
        for name in bundles {
            bytes.extend((name.len() as u32).to_le_bytes());
            bytes.extend(name.as_bytes());
            bytes.extend(1234u32.to_le_bytes());
        }
        bytes.extend((files.len() as u32).to_le_bytes());
        for (hash, bundle, offset, size) in files {
            bytes.extend(hash.to_le_bytes());
            bytes.extend(bundle.to_le_bytes());
            bytes.extend(offset.to_le_bytes());
            bytes.extend(size.to_le_bytes());
        }
        // The directories and paths, which the pass never reaches
        bytes.extend(0xdead_beef_u32.to_le_bytes());
        bytes
    }

    fn wanted(hashes: &[u64]) -> HashSet<u64, Hashes> {
        hashes.iter().copied().collect()
    }

    fn parser(wanted: &HashSet<u64, Hashes>) -> Tables<'_> {
        Tables { wanted, stage: Stage::BundleCount, pending: Vec::new(), names: Vec::new(), ends: Vec::new(), found: HashMap::default() }
    }

    #[test]
    fn finds_files_by_hash_in_pieces_of_any_size() {
        let tables = index_tables(&["Tiny.V2", "Streaming/Folders/art/2ditems/rings"], &[(11, 0, 0, 5), (22, 1, 100, 7), (33, 1, 7, 3), (22, 0, 9, 9)]);
        for piece in [1, 3, 7, 20, tables.len()] {
            let set = wanted(&[22, 33, 44]);
            let mut parser = parser(&set);
            for chunk in tables.chunks(piece) {
                parser.feed(chunk).unwrap();
            }
            assert!(parser.done());
            assert_eq!(parser.ends.len(), 2);
            let found = parser.finish().unwrap();
            assert_eq!(found.len(), 2, "pieces of {piece}");
            // The first record of a hash counts
            assert_eq!(found[&22], Location { bundle: "Streaming/Folders/art/2ditems/rings".into(), offset: 100, size: 7 });
            assert_eq!(found[&33].offset, 7);
        }
    }

    #[test]
    fn damaged_tables_are_errors() {
        let set = wanted(&[1]);
        let fresh = || parser(&set);
        // Absurd counts and name lengths
        assert!(fresh().feed(&u32::MAX.to_le_bytes()).is_err());
        let mut parser = fresh();
        assert!(parser.feed(&[1, 0, 0, 0, 0xff, 0xff, 0, 0]).is_err());
        let mut parser = fresh();
        assert!(parser.feed(&[0, 0, 0, 0, 0xff, 0xff, 0xff, 0xff]).is_err());
        // Bundle names far longer together than the game's: each is allowed, the whole isn't
        let mut parser = fresh();
        parser.feed(&MOST_BUNDLES.to_le_bytes()).unwrap();
        let mut bundle = LONGEST_NAME.to_le_bytes().to_vec();
        bundle.extend(vec![b'a'; LONGEST_NAME as usize]);
        bundle.extend(1234u32.to_le_bytes());
        let fed = (0..=MOST_NAME_BYTES / LONGEST_NAME as usize).position(|_| parser.feed(&bundle).is_err());
        assert_eq!(fed, Some(MOST_NAME_BYTES / LONGEST_NAME as usize));
        // A file in a bundle that isn't there
        let mut parser = fresh();
        parser.feed(&index_tables(&["a"], &[(1, 5, 0, 1)])).unwrap();
        assert!(parser.finish().is_err());
        // Cut short: never done
        let tables = index_tables(&["a"], &[(1, 0, 0, 1)]);
        for len in 0..tables.len() - 4 {
            let mut parser = fresh();
            parser.feed(&tables[..len]).unwrap();
            assert!(!parser.done(), "cut at {len}");
        }
    }

    #[test]
    fn a_whole_index_file() {
        let files: Vec<(u64, u32, u32, u32)> = (0..5000u64).map(|n| (n * 7919, (n % 3) as u32, n as u32, 10)).collect();
        let tables = index_tables(&["one", "two", "three"], &files);
        let dir = crate::tests::scratch("index-file");
        let path = dir.join("_.index.bin");
        std::fs::write(&path, stored_bundle(&tables, 4096)).unwrap();
        for threads in [1, 4] {
            let found = look_up(&path, &[7919 * 10, 7919 * 4999, 3], threads).unwrap();
            assert_eq!(found.len(), 2);
            assert_eq!(found[&(7919 * 10)], Location { bundle: "two".into(), offset: 10, size: 10 });
            assert_eq!(found[&(7919 * 4999)].bundle, "two");
        }
        // An index cut short in its file table
        let short = stored_bundle(&tables[..tables.len() / 2], 4096);
        std::fs::write(&path, short).unwrap();
        assert!(look_up(&path, &[1], 1).is_err());
        assert!(look_up(&dir.join("missing.bin"), &[1], 1).is_err());
    }
}
