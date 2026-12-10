//! DDS pictures to plain RGBA pixels. Only the full-size picture (the first mip level) is decoded.
//!
//! The game's item art is plain RGBA8, its skill icons are BC1 and some art is BC7 (DX10 headers throughout);
//! the older formats are read as well in case art moves between them.

use crate::read::u32_at;
use crate::{Error, Picture, Result};

/// Largest picture decoded: the game's largest art seen is 1500 x 1500; 4096 x 4096 is 64 MB of pixels.
const MOST_PIXELS: u64 = 4096 * 4096;
const LONGEST_SIDE: u32 = 16384;

#[derive(Debug, Clone, Copy, PartialEq)]
enum Format {
    Rgba,
    Bgra,
    /// BGRA whose alpha byte means nothing.
    Bgrx,
    Bc1,
    Bc2,
    Bc3,
    Bc7,
}

impl Format {
    fn from_dxgi(dxgi: u32) -> Option<Format> {
        Some(match dxgi {
            27..=29 => Format::Rgba,
            87 | 90 | 91 => Format::Bgra,
            88 | 92 | 93 => Format::Bgrx,
            70..=72 => Format::Bc1,
            73..=75 => Format::Bc2,
            76..=78 => Format::Bc3,
            97..=99 => Format::Bc7,
            _ => return None,
        })
    }

    /// Bytes per block of 4 x 4 pixels, for the compressed formats.
    fn block_bytes(self) -> Option<usize> {
        match self {
            Format::Bc1 => Some(8),
            Format::Bc2 | Format::Bc3 | Format::Bc7 => Some(16),
            Format::Rgba | Format::Bgra | Format::Bgrx => None,
        }
    }
}

const MAGIC: &[u8; 4] = b"DDS ";
const HEADER: usize = 128;
const DX10_HEADER: usize = 20;
const PIXEL_FORMAT_FOURCC: u32 = 0x4;
const PIXEL_FORMAT_RGB: u32 = 0x40;

/// The format and where the pixels start, from the header.
fn read_header(bytes: &[u8]) -> Result<(u32, u32, Format, usize)> {
    let field = |at: usize| u32_at(bytes, at).ok_or_else(|| Error::new("the picture ends inside its header"));
    if bytes.get(..4) != Some(MAGIC.as_slice()) {
        return Err(Error::new("not a DDS picture"));
    }
    if field(4)? != 124 {
        return Err(Error::new("a DDS picture with a header of another size"));
    }
    let (height, width) = (field(12)?, field(16)?);
    let flags = field(80)?;
    let fourcc = bytes.get(84..88).ok_or_else(|| Error::new("the picture ends inside its header"))?;
    let (format, start) = if flags & PIXEL_FORMAT_FOURCC != 0 {
        match fourcc {
            b"DX10" => {
                let dxgi = field(HEADER)?;
                (Format::from_dxgi(dxgi).ok_or_else(|| Error::new(format!("a DDS picture in DXGI format {dxgi}, which isn't read")))?, HEADER + DX10_HEADER)
            }
            b"DXT1" => (Format::Bc1, HEADER),
            b"DXT2" | b"DXT3" => (Format::Bc2, HEADER),
            b"DXT4" | b"DXT5" => (Format::Bc3, HEADER),
            other => return Err(Error::new(format!("a DDS picture in format {}, which isn't read", String::from_utf8_lossy(other)))),
        }
    } else if flags & PIXEL_FORMAT_RGB != 0 && field(88)? == 32 {
        let alpha = field(104)?;
        let format = match (field(92)?, field(96)?, field(100)?) {
            (0x00ff_0000, 0x0000_ff00, 0x0000_00ff) if alpha == 0 => Format::Bgrx,
            (0x00ff_0000, 0x0000_ff00, 0x0000_00ff) => Format::Bgra,
            (0x0000_00ff, 0x0000_ff00, 0x00ff_0000) => Format::Rgba,
            _ => return Err(Error::new("a DDS picture with an unusual pixel layout")),
        };
        (format, HEADER)
    } else {
        return Err(Error::new("a DDS picture in a format that isn't read"));
    };
    if width == 0 || height == 0 || width > LONGEST_SIDE || height > LONGEST_SIDE || u64::from(width) * u64::from(height) > MOST_PIXELS {
        return Err(Error::new(format!("a DDS picture of {width} x {height}")));
    }
    Ok((width, height, format, start))
}

/// Decodes the full-size picture of a DDS file.
pub(crate) fn decode(bytes: &[u8]) -> Result<Picture> {
    let (width, height, format, start) = read_header(bytes)?;
    let (w, h) = (width as usize, height as usize);
    let data = bytes.get(start..).unwrap_or_default();
    // The pixels are looked for before anything is allocated for them: at most 8 bytes out for a byte in, and the
    // size is bounded by the checks in read_header
    let needed = match format.block_bytes() {
        None => w * h * 4,
        Some(block_bytes) => w.div_ceil(4) * h.div_ceil(4) * block_bytes,
    };
    let data = data.get(..needed).ok_or_else(|| Error::new("the picture ends before its pixels do"))?;
    let mut rgba = vec![0u8; w * h * 4];
    match format.block_bytes() {
        None => {
            for (target, source) in rgba.as_chunks_mut::<4>().0.iter_mut().zip(data.as_chunks::<4>().0) {
                let [a, b, c, d] = *source;
                let pixel = match format {
                    Format::Bgra => [c, b, a, d],
                    Format::Bgrx => [c, b, a, 255],
                    _ => [a, b, c, d],
                };
                *target = pixel;
            }
        }
        Some(block_bytes) => {
            let across = w.div_ceil(4);
            let mut tile = [0u8; 64];
            for (number, block) in data.chunks_exact(block_bytes).enumerate() {
                match format {
                    Format::Bc1 => bcdec_rs::bc1(block, &mut tile, 16),
                    Format::Bc2 => bcdec_rs::bc2(block, &mut tile, 16),
                    Format::Bc3 => bcdec_rs::bc3(block, &mut tile, 16),
                    _ => bcdec_rs::bc7(block, &mut tile, 16),
                }
                // A block at the right or bottom edge may stick out of the picture
                let (x, y) = (number % across * 4, number / across * 4);
                let columns = (w - x).min(4);
                for (row, line) in tile.as_chunks::<16>().0.iter().enumerate().take(h - y) {
                    let at = ((y + row) * w + x) * 4;
                    if let (Some(target), Some(source)) = (rgba.get_mut(at..at + columns * 4), line.get(..columns * 4)) {
                        target.copy_from_slice(source);
                    }
                }
            }
        }
    }
    Ok(Picture { width, height, rgba })
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    /// A DDS file's bytes with a DX10 header.
    pub(crate) fn dds(width: u32, height: u32, dxgi: u32, data: &[u8]) -> Vec<u8> {
        let mut bytes = vec![0u8; HEADER + DX10_HEADER];
        bytes[..4].copy_from_slice(MAGIC);
        bytes[4..8].copy_from_slice(&124u32.to_le_bytes());
        bytes[12..16].copy_from_slice(&height.to_le_bytes());
        bytes[16..20].copy_from_slice(&width.to_le_bytes());
        bytes[76..80].copy_from_slice(&32u32.to_le_bytes());
        bytes[80..84].copy_from_slice(&PIXEL_FORMAT_FOURCC.to_le_bytes());
        bytes[84..88].copy_from_slice(b"DX10");
        bytes[128..132].copy_from_slice(&dxgi.to_le_bytes());
        bytes.extend_from_slice(data);
        bytes
    }

    #[test]
    fn plain_pixels() {
        let data: Vec<u8> = (0..2 * 3 * 4).map(|n| n as u8).collect();
        let picture = decode(&dds(2, 3, 28, &data)).unwrap();
        assert_eq!((picture.width, picture.height), (2, 3));
        assert_eq!(picture.rgba, data);
        let picture = decode(&dds(2, 3, 87, &data)).unwrap();
        assert_eq!(&picture.rgba[..8], &[2, 1, 0, 3, 6, 5, 4, 7]);
        let picture = decode(&dds(2, 3, 88, &data)).unwrap();
        assert_eq!(&picture.rgba[..4], &[2, 1, 0, 255]);
    }

    #[test]
    fn compressed_blocks_and_edges() {
        // BC1, one colour: 0xF800 is pure red in 5:6:5, every index 0
        let block = [0x00, 0xF8, 0x00, 0x00, 0, 0, 0, 0];
        // 5 x 6 needs 2 x 2 blocks; the right and bottom ones stick out
        let picture = decode(&dds(5, 6, 71, &block.repeat(4))).unwrap();
        assert_eq!(picture.rgba.len(), 5 * 6 * 4);
        assert!(picture.rgba.as_chunks::<4>().0.iter().all(|pixel| *pixel == [255, 0, 0, 255]));
        // BC7 mode 6 block: decodes without trouble
        let mut bc7 = [0u8; 16];
        bc7[0] = 0x40;
        let picture = decode(&dds(4, 4, 98, &bc7)).unwrap();
        assert_eq!(picture.rgba.len(), 64);
    }

    #[test]
    fn noise_in_blocks_never_panics() {
        let mut state = 0x9e37_79b9_7f4a_7c15u64;
        let noise: Vec<u8> = (0..16 * 64 * 4)
            .map(|_| {
                state ^= state << 13;
                state ^= state >> 7;
                state ^= state << 17;
                state as u8
            })
            .collect();
        for dxgi in [71, 74, 77, 98] {
            let picture = decode(&dds(64, 64, dxgi, &noise)).unwrap();
            assert_eq!(picture.rgba.len(), 64 * 64 * 4);
        }
    }

    #[test]
    fn bad_headers_are_errors() {
        let data = vec![0u8; 64];
        assert!(decode(b"").is_err());
        assert!(decode(b"DDS ").is_err());
        assert!(decode(&dds(4, 4, 28, &data)[..100]).is_err());
        // Formats that aren't read, absurd sizes, too few pixels
        assert!(decode(&dds(4, 4, 2, &data)).is_err());
        assert!(decode(&dds(0, 4, 28, &data)).is_err());
        assert!(decode(&dds(u32::MAX, u32::MAX, 28, &data)).is_err());
        assert!(decode(&dds(8192, 8192, 28, &data)).is_err());
        assert!(decode(&dds(5, 4, 28, &data)).is_err());
        assert!(decode(&dds(8, 8, 71, &data[..31])).is_err());
        let mut wrong_size = dds(4, 4, 28, &data);
        wrong_size[4] = 100;
        assert!(decode(&wrong_size).is_err());
    }
}
