//! The hash the game files its paths under: MurmurHash64A of the path in lower case.

/// The seed of the game's path hash.
const SEED: u64 = 0x1337_b33f;

/// MurmurHash64A by Austin Appleby, as the game uses it.
pub fn murmur64a(key: &[u8], seed: u64) -> u64 {
    const M: u64 = 0xc6a4_a793_5bd1_e995;
    const R: u32 = 47;
    let mut hash = seed ^ (key.len() as u64).wrapping_mul(M);
    let (words, tail) = key.as_chunks::<8>();
    for word in words {
        let mut k = u64::from_le_bytes(*word).wrapping_mul(M);
        k ^= k >> R;
        k = k.wrapping_mul(M);
        hash ^= k;
        hash = hash.wrapping_mul(M);
    }
    if !tail.is_empty() {
        for (place, byte) in tail.iter().enumerate() {
            hash ^= u64::from(*byte) << (8 * place);
        }
        hash = hash.wrapping_mul(M);
    }
    hash ^= hash >> R;
    hash = hash.wrapping_mul(M);
    hash ^= hash >> R;
    hash
}

/// The name of a file in the game's index: "Art/2DItems/Rings/Ring1.dds" and "art/2ditems/rings/ring1.dds" are one file.
pub fn hash_path(path: &str) -> u64 {
    murmur64a(path.to_lowercase().as_bytes(), SEED)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hashes_as_the_game_does() {
        // The index's first directory is the root, whose path is empty
        assert_eq!(hash_path(""), 0xf42a_94e6_9cff_42fe);
        assert_eq!(hash_path("Art/2DArt/SkillIcons/SorceressArc.dds"), hash_path("art/2dart/skillicons/sorceressarc.dds"));
        assert_ne!(hash_path("art/2dart/skillicons/sorceressarc.dds"), hash_path("art/2dart/skillicons/sorceressarc.dd"));
    }

    #[test]
    fn every_tail_length_counts() {
        // 0 to 7 bytes after the last whole word, and whole words alone
        let text = b"abcdefghijklmnop";
        let hashes: Vec<u64> = (0..=text.len()).map(|n| murmur64a(&text[..n], 0)).collect();
        for (n, hash) in hashes.iter().enumerate() {
            assert_eq!(hashes.iter().filter(|other| *other == hash).count(), 1, "length {n}");
        }
    }
}
