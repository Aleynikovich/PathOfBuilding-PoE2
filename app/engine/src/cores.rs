//! Which logical processors belong to which physical core, and pinning a thread to one core.
//!
//! PoB's calculations are limited by memory and cache, so two engines on the two threads of
//! one core get in each other's way. Measured on a Ryzen 7 5800X: 8 engines, one pinned to
//! each core, finish node power in 0.54 s; left to the Windows scheduler they take 0.65 s.

/// One bit mask of logical processors per physical core. Empty when the layout is unknown.
#[cfg(windows)]
pub fn physical_cores() -> Vec<usize> {
    #[repr(C)]
    #[derive(Clone, Copy)]
    struct ProcessorInfo {
        mask: usize,
        relationship: u32,
        _detail: [u64; 2],
    }
    const RELATION_PROCESSOR_CORE: u32 = 0;
    extern "system" {
        fn GetLogicalProcessorInformation(buffer: *mut ProcessorInfo, length: *mut u32) -> i32;
    }

    let mut bytes = 0u32;
    // SAFETY: the first call only asks for the size; the second gets a buffer of that size.
    unsafe {
        GetLogicalProcessorInformation(std::ptr::null_mut(), &mut bytes);
        let size = std::mem::size_of::<ProcessorInfo>();
        if bytes == 0 || !(bytes as usize).is_multiple_of(size) {
            return Vec::new();
        }
        let mut entries = vec![ProcessorInfo { mask: 0, relationship: 0, _detail: [0; 2] }; bytes as usize / size];
        if GetLogicalProcessorInformation(entries.as_mut_ptr(), &mut bytes) == 0 {
            return Vec::new();
        }
        entries.truncate(bytes as usize / size);
        let mut cores: Vec<usize> = entries.iter().filter(|e| e.relationship == RELATION_PROCESSOR_CORE && e.mask != 0).map(|e| e.mask).collect();
        cores.sort_by_key(|mask| mask.trailing_zeros());
        cores
    }
}

#[cfg(not(windows))]
pub fn physical_cores() -> Vec<usize> {
    Vec::new()
}

/// Keeps the calling thread on the logical processors in `mask`. Returns whether it worked.
#[cfg(windows)]
pub fn pin_current_thread(mask: usize) -> bool {
    extern "system" {
        fn GetCurrentThread() -> isize;
        fn SetThreadAffinityMask(thread: isize, mask: usize) -> usize;
    }
    // SAFETY: both calls only affect the calling thread.
    unsafe { SetThreadAffinityMask(GetCurrentThread(), mask) != 0 }
}

#[cfg(not(windows))]
pub fn pin_current_thread(_mask: usize) -> bool {
    false
}

/// The number of physical cores, or half the logical processors when the layout is unknown.
pub fn physical_core_count() -> usize {
    let cores = physical_cores().len();
    if cores > 0 {
        return cores;
    }
    let logical = std::thread::available_parallelism().map(|n| n.get()).unwrap_or(2);
    (logical / 2).max(1)
}
