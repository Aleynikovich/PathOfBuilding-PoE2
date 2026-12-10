//! The game's bundles: files packed together and compressed in blocks of 256 KB, `Bundles2/<name>.bundle.bin`.
//!
//! A bundle starts with three u32 (its size decompressed, its size compressed, the length of the header that
//! follows), then the header: u32 encoding, u32 unknown, u64 size decompressed, u64 size compressed, u32 number
//! of blocks, u32 bytes per block once decompressed, 16 unknown bytes, and the compressed size of each block.
//! The blocks follow, each compressed on its own, so a file inside can be read without the rest.

use crate::oodle;
use crate::read::Reader;
use crate::{Error, Result};
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::ops::Range;
use std::path::Path;

/// Bytes before the header proper.
const PREFIX: usize = 12;
/// The header without its table of block sizes.
const FIXED_HEADER: usize = 48;
/// Blocks are 256 KB in every bundle seen; anything far from that is a damaged file.
const LARGEST_BLOCK: u64 = 16 * 1024 * 1024;
/// A header is 4 bytes per block: 64 MB of it would describe a bundle of 4 TB.
const LARGEST_HEADER: u64 = 64 * 1024 * 1024;

/// What a bundle's header says.
#[derive(Debug)]
pub(crate) struct Head {
    /// Size of the whole bundle decompressed.
    pub size: u64,
    /// Bytes per block once decompressed; the last block may be shorter.
    pub granularity: u64,
    /// Compressed size of each block.
    pub blocks: Vec<u32>,
    /// Where the first block starts in the bundle file.
    pub data_start: u64,
}

/// How many bytes the header after the prefix has, from the prefix.
pub(crate) fn header_len(prefix: &[u8]) -> Result<u64> {
    let mut reader = Reader::new(prefix);
    reader.skip(8, "the bundle's prefix")?;
    Ok(u64::from(reader.u32("the bundle's prefix")?))
}

impl Head {
    /// Reads the prefix and the header, `bytes` holding both and nothing else is needed.
    pub(crate) fn parse(bytes: &[u8]) -> Result<Head> {
        let mut reader = Reader::new(bytes);
        reader.skip(8, "the bundle's prefix")?;
        let header_len = u64::from(reader.u32("the bundle's prefix")?);
        let _encoding = reader.u32("the bundle's header")?;
        let _unknown = reader.u32("the bundle's header")?;
        let size = reader.u64("the bundle's header")?;
        let _compressed = reader.u64("the bundle's header")?;
        let count = reader.u32("the bundle's header")?;
        let granularity = u64::from(reader.u32("the bundle's header")?);
        reader.skip(16, "the bundle's header")?;
        if granularity == 0 || granularity > LARGEST_BLOCK {
            return Err(Error::new(format!("a bundle says its blocks are {granularity} bytes")));
        }
        if header_len != FIXED_HEADER as u64 + 4 * u64::from(count) {
            return Err(Error::new(format!("a bundle's header is {header_len} bytes for {count} blocks")));
        }
        if size.div_ceil(granularity) != u64::from(count) {
            return Err(Error::new(format!("a bundle of {size} bytes says it has {count} blocks of {granularity}")));
        }
        // The table is read from bytes that are there, so its size is checked by the reader before anything is kept
        let table_len = (count as usize).checked_mul(4).ok_or_else(|| Error::new(format!("a bundle says it has {count} blocks")))?;
        let table = reader.take(table_len, "the bundle's block table")?;
        let blocks: Vec<u32> = table.as_chunks::<4>().0.iter().map(|bytes| u32::from_le_bytes(*bytes)).collect();
        // Oodle stores a block it can't shrink as it is, with a few bytes of header: a block far larger than that is
        // a damaged header, and would make the reads below large
        if let Some(packed) = blocks.iter().find(|packed| u64::from(**packed) > 2 * granularity + 4096) {
            return Err(Error::new(format!("a bundle says a block of {granularity} bytes takes {packed} compressed")));
        }
        Ok(Head { size, granularity, blocks, data_start: PREFIX as u64 + header_len })
    }

    /// The blocks that hold `len` bytes from `offset`, in the bundle decompressed.
    pub(crate) fn blocks_for(&self, offset: u64, len: u64) -> Result<Range<usize>> {
        let end = offset.checked_add(len).filter(|end| *end <= self.size).ok_or_else(|| Error::new(format!("{len} bytes at {offset} are past the end of a bundle of {}", self.size)))?;
        if len == 0 {
            return Ok(0..0);
        }
        Ok((offset / self.granularity) as usize..end.div_ceil(self.granularity) as usize)
    }

    /// Where block `index` starts in the bundle decompressed, and how long it is there.
    pub(crate) fn block_extent(&self, index: usize) -> (u64, u64) {
        let start = index as u64 * self.granularity;
        (start, self.granularity.min(self.size.saturating_sub(start)))
    }

    /// Where the compressed `blocks` start in the bundle file, and how many bytes they take.
    pub(crate) fn compressed_extent(&self, blocks: &Range<usize>) -> Result<(u64, u64)> {
        let before: u64 = self.blocks.get(..blocks.start).ok_or_else(|| Error::new("a bundle has fewer blocks than its files need"))?.iter().map(|size| u64::from(*size)).sum();
        let within: u64 = self.blocks.get(blocks.clone()).ok_or_else(|| Error::new("a bundle has fewer blocks than its files need"))?.iter().map(|size| u64::from(*size)).sum();
        Ok((self.data_start + before, within))
    }

    /// Decompresses consecutive blocks from `first`, given their compressed bytes, into `output`, which is exactly
    /// as long as they are decompressed. Several blocks are shared out over up to `threads` threads.
    pub(crate) fn decompress(&self, first: usize, compressed: &[u8], output: &mut [u8], threads: usize) -> Result<()> {
        let mut jobs: Vec<(&[u8], &mut [u8])> = Vec::new();
        let mut input = compressed;
        let mut rest = output;
        let mut index = first;
        while !rest.is_empty() {
            let packed = *self.blocks.get(index).ok_or_else(|| Error::new("a bundle has fewer blocks than its files need"))? as usize;
            let (_, unpacked) = self.block_extent(index);
            let (block, after) = input.split_at_checked(packed).ok_or_else(|| Error::new("a bundle ends inside a block"))?;
            let (target, others) = rest.split_at_mut_checked(unpacked as usize).ok_or_else(|| Error::new("a bundle's blocks don't add up to its size"))?;
            jobs.push((block, target));
            input = after;
            rest = others;
            index += 1;
        }
        let threads = threads.clamp(1, jobs.len().max(1));
        if threads == 1 {
            return jobs.into_iter().try_for_each(|(block, target)| oodle::decompress(block, target));
        }
        let share = jobs.len().div_ceil(threads);
        std::thread::scope(|scope| {
            let mut workers = Vec::new();
            while !jobs.is_empty() {
                let part: Vec<_> = jobs.drain(..share.min(jobs.len())).collect();
                workers.push(scope.spawn(move || part.into_iter().try_for_each(|(block, target)| oodle::decompress(block, target))));
            }
            workers.into_iter().try_for_each(|worker| worker.join().unwrap_or_else(|_| Err(Error::new("a decompression thread failed"))))
        })
    }
}

/// Reads the prefix and header of an open bundle file `len` bytes long.
pub(crate) fn read_head(file: &mut File, len: u64) -> Result<Head> {
    let mut prefix = [0u8; PREFIX];
    file.read_exact(&mut prefix).map_err(|e| Error::new(format!("can't read a bundle's header: {e}")))?;
    let header_len = header_len(&prefix)?;
    if header_len > LARGEST_HEADER || PREFIX as u64 + header_len > len {
        return Err(Error::new(format!("a bundle of {len} bytes says its header is {header_len} bytes")));
    }
    let mut header = vec![0u8; header_len as usize];
    file.read_exact(&mut header).map_err(|e| Error::new(format!("can't read a bundle's header: {e}")))?;
    let mut bytes = prefix.to_vec();
    bytes.append(&mut header);
    let head = Head::parse(&bytes)?;
    let (start, packed) = head.compressed_extent(&(0..head.blocks.len()))?;
    if start + packed > len {
        return Err(Error::new(format!("a bundle of {len} bytes says its blocks end at {}", start + packed)));
    }
    Ok(head)
}

/// One file out of a bundle: `size` bytes at `offset` in the bundle decompressed. Only the blocks that hold it are
/// read and decompressed. A file larger than `largest` is refused before anything is allocated for it.
pub(crate) fn read_file(path: &Path, offset: u32, size: u32, largest: u64, threads: usize) -> Result<Vec<u8>> {
    let size = u64::from(size);
    if size > largest {
        return Err(Error::new(format!("a file of {size} bytes is larger than the {largest} allowed")));
    }
    let mut file = File::open(path).map_err(|e| Error::new(format!("can't open {}: {e}", path.display())))?;
    let len = file.metadata().map_err(|e| Error::new(format!("can't read {}: {e}", path.display())))?.len();
    let head = read_head(&mut file, len)?;
    let blocks = head.blocks_for(u64::from(offset), size)?;
    if blocks.is_empty() {
        return Ok(Vec::new());
    }
    let (start, packed) = head.compressed_extent(&blocks)?;
    file.seek(SeekFrom::Start(start)).map_err(|e| Error::new(format!("can't read {}: {e}", path.display())))?;
    // Both sizes are checked: the compressed bytes lie inside the file, the decompressed ones span the file wanted
    // and at most a block on each side
    let mut compressed = vec![0u8; packed as usize];
    file.read_exact(&mut compressed).map_err(|e| Error::new(format!("can't read {}: {e}", path.display())))?;
    let (first_start, _) = head.block_extent(blocks.start);
    let (last_start, last_len) = head.block_extent(blocks.end - 1);
    let mut output = vec![0u8; (last_start + last_len - first_start) as usize];
    head.decompress(blocks.start, &compressed, &mut output, threads)?;
    drop(compressed);
    let skip = (u64::from(offset) - first_start) as usize;
    output.drain(..skip);
    output.truncate(size as usize);
    Ok(output)
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    /// A bundle of stored (uncompressed) blocks holding `data`, as the game writes one.
    pub(crate) fn stored_bundle(data: &[u8], granularity: usize) -> Vec<u8> {
        let blocks: Vec<Vec<u8>> = data
            .chunks(granularity)
            .map(|chunk| {
                let mut block = vec![0x4C, 0x0C];
                block.extend_from_slice(chunk);
                block
            })
            .collect();
        let packed: usize = blocks.iter().map(Vec::len).sum();
        let header_len = FIXED_HEADER + 4 * blocks.len();
        let mut bundle = Vec::new();
        bundle.extend((data.len() as u32).to_le_bytes());
        bundle.extend((packed as u32).to_le_bytes());
        bundle.extend((header_len as u32).to_le_bytes());
        bundle.extend(13u32.to_le_bytes());
        bundle.extend(1u32.to_le_bytes());
        bundle.extend((data.len() as u64).to_le_bytes());
        bundle.extend((packed as u64).to_le_bytes());
        bundle.extend((blocks.len() as u32).to_le_bytes());
        bundle.extend((granularity as u32).to_le_bytes());
        bundle.extend([0u8; 16]);
        for block in &blocks {
            bundle.extend((block.len() as u32).to_le_bytes());
        }
        for block in &blocks {
            bundle.extend(block);
        }
        bundle
    }

    fn sample(len: usize) -> Vec<u8> {
        (0..len).map(|n| (n * 31 % 251) as u8).collect()
    }

    #[test]
    fn reads_a_header() {
        let bundle = stored_bundle(&sample(1000), 256);
        let head = Head::parse(&bundle).unwrap();
        assert_eq!(head.size, 1000);
        assert_eq!(head.granularity, 256);
        assert_eq!(head.blocks, vec![258, 258, 258, 234]);
        assert_eq!(head.data_start, 12 + 48 + 16);
        assert_eq!(head.blocks_for(0, 1000).unwrap(), 0..4);
        assert_eq!(head.blocks_for(255, 2).unwrap(), 0..2);
        assert_eq!(head.blocks_for(256, 256).unwrap(), 1..2);
        assert_eq!(head.blocks_for(999, 1).unwrap(), 3..4);
        assert_eq!(head.blocks_for(10, 0).unwrap(), 0..0);
        assert!(head.blocks_for(999, 2).is_err());
        assert!(head.blocks_for(u64::MAX, 2).is_err());
        assert_eq!(head.compressed_extent(&(1..3)).unwrap(), (76 + 258, 516));
    }

    #[test]
    fn reads_files_out_of_a_bundle() {
        let data = sample(5000);
        let bundle = stored_bundle(&data, 512);
        let dir = crate::tests::scratch("bundle-read");
        let path = dir.join("test.bundle.bin");
        std::fs::write(&path, &bundle).unwrap();
        for (offset, size) in [(0, 5000), (0, 1), (511, 2), (1024, 512), (4999, 1), (1500, 3000), (300, 0)] {
            for threads in [1, 3] {
                let file = read_file(&path, offset, size, 1 << 20, threads).unwrap();
                assert_eq!(file, &data[offset as usize..(offset + size) as usize], "{offset}+{size} on {threads} threads");
            }
        }
        assert!(read_file(&path, 4990, 11, 1 << 20, 1).is_err());
        assert!(read_file(&path, 0, 5000, 4000, 1).is_err());
    }

    #[test]
    fn damaged_headers_are_errors() {
        let bundle = stored_bundle(&sample(1000), 256);
        // Cut anywhere in the header
        for len in 0..76 {
            assert!(Head::parse(&bundle[..len]).is_err(), "cut at {len}");
        }
        let with = |at: usize, value: u32| {
            let mut bytes = bundle.clone();
            bytes[at..at + 4].copy_from_slice(&value.to_le_bytes());
            bytes
        };
        // Header length, block count and granularity that disagree, or are absurd
        assert!(Head::parse(&with(8, 52)).is_err());
        assert!(Head::parse(&with(8, u32::MAX)).is_err());
        assert!(Head::parse(&with(36, 5)).is_err());
        assert!(Head::parse(&with(36, u32::MAX)).is_err());
        assert!(Head::parse(&with(40, 0)).is_err());
        assert!(Head::parse(&with(40, u32::MAX)).is_err());
        assert!(Head::parse(&with(40, 512)).is_err());
        assert!(Head::parse(&with(60, 256 * 2 + 4097)).is_err());

        // A file whose blocks are said to go past its end
        let dir = crate::tests::scratch("bundle-damaged");
        for (name, bytes) in [("short", bundle[..bundle.len() - 1].to_vec()), ("huge-block", with(60, u32::MAX)), ("huge-header", with(8, 0x7fff_fff0)), ("empty", Vec::new())] {
            let path = dir.join(format!("{name}.bundle.bin"));
            std::fs::write(&path, &bytes).unwrap();
            assert!(read_file(&path, 0, 10, 1 << 20, 1).is_err(), "{name}");
        }
        // Noise in a block is an error, not a panic
        let mut noisy = bundle.clone();
        noisy[76] = 0x8C;
        for (n, byte) in noisy.iter_mut().skip(78).take(200).enumerate() {
            *byte = (n * 97 % 256) as u8;
        }
        let path = dir.join("noisy.bundle.bin");
        std::fs::write(&path, &noisy).unwrap();
        assert!(read_file(&path, 0, 100, 1 << 20, 1).is_err());
    }
}
