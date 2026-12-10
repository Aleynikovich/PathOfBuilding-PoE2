//! Oodle, the compression the game's bundles use (each block is Leviathan in this install).
//!
//! This is the only place that names the decompressor. `oozextract` is pure Rust and labelled MIT, but it is a
//! port of `ooz`, which is GPL-3.0-or-later. So the built program is distributed under the GPL-3.0-or-later
//! (app/licenses/GPL-3.0.txt and the notices made by app/tools/notices.py go into every build); the source stays
//! MIT. Replacing the decoder means replacing this one function and the line in Cargo.toml.

use crate::{Error, Result};
use std::panic::{catch_unwind, AssertUnwindSafe};

/// Decompresses one block of a bundle into `output`, which is exactly as long as the block once decompressed.
pub(crate) fn decompress(input: &[u8], output: &mut [u8]) -> Result<()> {
    let wanted = output.len();
    // The decoder isn't ours: a block it chokes on must not take the window down with it
    let outcome = catch_unwind(AssertUnwindSafe(|| oozextract::Extractor::new().read_from_slice(input, output)));
    match outcome {
        Ok(Ok(written)) if written == wanted => Ok(()),
        Ok(Ok(written)) => Err(Error::new(format!("a block of the game's files gave {written} bytes instead of {wanted}"))),
        Ok(Err(_)) => Err(Error::new("a block of the game's files couldn't be decompressed")),
        Err(_) => Err(Error::new("the decompressor failed on a block of the game's files")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_stored_block_comes_back() {
        // A block the compressor left as it was: the header byte 0x4C says so, 0x0C is Leviathan
        let mut block = vec![0x4C, 0x0C];
        block.extend((0..64u8).map(|n| n.wrapping_mul(7)));
        let mut output = vec![0u8; 64];
        decompress(&block, &mut output).unwrap();
        assert_eq!(output, (0..64u8).map(|n| n.wrapping_mul(7)).collect::<Vec<_>>());
    }

    #[test]
    fn garbage_is_an_error() {
        let mut output = vec![0u8; 4096];
        for input in [&[][..], &[0x8C][..], &[0x8C, 0x0C, 0xFF, 0xFF, 0xFF][..], &[0x12, 0x34, 0x56][..]] {
            assert!(decompress(input, &mut output).is_err(), "{input:?}");
        }
        // Noise after a valid header
        let mut noise = vec![0x8C, 0x0C];
        let mut state = 0x2545_f491_4f6c_dd1du64;
        for _ in 0..2000 {
            state ^= state << 13;
            state ^= state >> 7;
            state ^= state << 17;
            noise.push(state as u8);
        }
        assert!(decompress(&noise, &mut output).is_err());
    }
}
