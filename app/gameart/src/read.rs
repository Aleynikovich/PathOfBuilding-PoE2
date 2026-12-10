//! Reading numbers out of the game's files without trusting them: every read is checked against the bytes there.

use crate::{Error, Result};

pub(crate) struct Reader<'a> {
    bytes: &'a [u8],
    at: usize,
}

impl<'a> Reader<'a> {
    pub(crate) fn new(bytes: &'a [u8]) -> Reader<'a> {
        Reader { bytes, at: 0 }
    }

    /// The next `count` bytes; `what` names the part of the file for the error.
    pub(crate) fn take(&mut self, count: usize, what: &str) -> Result<&'a [u8]> {
        let end = self.at.checked_add(count).filter(|end| *end <= self.bytes.len()).ok_or_else(|| Error::new(format!("the file ends inside {what}")))?;
        let taken = self.bytes.get(self.at..end).ok_or_else(|| Error::new(format!("the file ends inside {what}")))?;
        self.at = end;
        Ok(taken)
    }

    pub(crate) fn skip(&mut self, count: usize, what: &str) -> Result<()> {
        self.take(count, what).map(|_| ())
    }

    pub(crate) fn u32(&mut self, what: &str) -> Result<u32> {
        let bytes = self.take(4, what)?;
        Ok(u32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]))
    }

    pub(crate) fn u64(&mut self, what: &str) -> Result<u64> {
        let low = self.u32(what)?;
        let high = self.u32(what)?;
        Ok(u64::from(low) | u64::from(high) << 32)
    }
}

/// The little-endian u32 at `at`, if the bytes are there.
pub(crate) fn u32_at(bytes: &[u8], at: usize) -> Option<u32> {
    let word: [u8; 4] = bytes.get(at..at.checked_add(4)?)?.try_into().ok()?;
    Some(u32::from_le_bytes(word))
}

/// The little-endian u64 at `at`, if the bytes are there.
pub(crate) fn u64_at(bytes: &[u8], at: usize) -> Option<u64> {
    let word: [u8; 8] = bytes.get(at..at.checked_add(8)?)?.try_into().ok()?;
    Some(u64::from_le_bytes(word))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_only_what_is_there() {
        let bytes = [1, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 9];
        let mut reader = Reader::new(&bytes);
        assert_eq!(reader.u32("a").unwrap(), 1);
        assert_eq!(reader.u64("b").unwrap(), 2);
        assert!(reader.u32("c").unwrap_err().to_string().contains("inside c"));
        assert!(reader.take(usize::MAX, "d").is_err());
        assert_eq!(reader.take(1, "e").unwrap(), &[9]);
        assert_eq!(u32_at(&bytes, 4), Some(2));
        assert_eq!(u32_at(&bytes, 10), None);
        assert_eq!(u32_at(&bytes, usize::MAX), None);
        assert_eq!(u64_at(&bytes, 4), Some(2));
        assert_eq!(u64_at(&bytes, 6), None);
    }
}
