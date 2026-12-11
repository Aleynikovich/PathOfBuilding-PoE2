//! The passive tree's artwork, as PoB ships it in `src/TreeData/<version>/`.
//!
//! The textures are DDS files compressed with zstd. They go to the window decompressed and
//! otherwise untouched: the graphics card takes their block compression (BC1, BC7) as it is,
//! so nothing is decoded to pixels here. PNG and WebP files (the 1.0 tree has only those) go as
//! they are.

use std::fs::File;
use std::io::{self, BufReader, Read};
use std::path::Path;

use ruzstd::decoding::StreamingDecoder;

/// A decompressed texture of the tree is about 100 MB at most.
const LARGEST: u64 = 512 * 1024 * 1024;

fn plain_name(text: &str) -> bool {
    !text.is_empty() && !text.starts_with('.') && text.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '-' | '.'))
}

/// The bytes of one art file: `version` is a folder of TreeData ("0_5"), `file` a file in it.
pub fn read(pob_root: &Path, version: &str, file: &str) -> io::Result<Vec<u8>> {
    if !plain_name(version) || !plain_name(file) {
        return Err(io::Error::new(io::ErrorKind::InvalidInput, format!("'{version}/{file}' is not a tree art file")));
    }
    let path = pob_root.join("src").join("TreeData").join(version).join(file);
    let source = File::open(&path).map_err(|e| io::Error::new(e.kind(), format!("{}: {e}", path.display())))?;
    let mut bytes = Vec::new();
    if file.ends_with(".zst") {
        let decoder = StreamingDecoder::new(BufReader::new(source)).map_err(|e| io::Error::new(io::ErrorKind::InvalidData, format!("{}: {e}", path.display())))?;
        decoder.take(LARGEST).read_to_end(&mut bytes)?;
    } else {
        source.take(LARGEST).read_to_end(&mut bytes)?;
    }
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn refuses_paths() {
        let root = Path::new(".");
        for (version, file) in [("..", "x.png"), ("0_5", "../tree.lua"), ("0_5", "a/b.png"), ("0_5", ""), ("0_5", ".hidden"), ("C:", "x")] {
            let error = read(root, version, file).unwrap_err();
            assert_eq!(error.kind(), io::ErrorKind::InvalidInput, "{version}/{file}");
        }
    }

    #[test]
    fn decompresses_a_texture() {
        // PoB's own tree art, when this runs inside the repository
        let Ok(root) = pob_engine::find_pob_root(None) else { return };
        let Ok(bytes) = read(&root, "0_5", "skills_64_64_BC1.dds.zst") else { return };
        assert_eq!(&bytes[..4], b"DDS ");
        assert_eq!(&bytes[84..88], b"DX10");
    }
}
