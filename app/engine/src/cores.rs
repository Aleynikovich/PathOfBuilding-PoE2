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

/// The number of physical cores on Linux, from the groups of logical processors that share one: a core with
/// two threads is one group. 0 when the system doesn't say.
#[cfg(target_os = "linux")]
fn linux_core_count() -> usize {
    let mut groups = std::collections::HashSet::new();
    let Ok(entries) = std::fs::read_dir("/sys/devices/system/cpu") else { return 0 };
    for entry in entries.flatten() {
        let name = entry.file_name();
        let is_cpu = name.to_str().and_then(|name| name.strip_prefix("cpu")).is_some_and(|rest| !rest.is_empty() && rest.bytes().all(|b| b.is_ascii_digit()));
        if is_cpu {
            if let Ok(siblings) = std::fs::read_to_string(entry.path().join("topology/thread_siblings_list")) {
                groups.insert(siblings.trim().to_string());
            }
        }
    }
    groups.len()
}

#[cfg(not(target_os = "linux"))]
fn linux_core_count() -> usize {
    0
}

/// The number of physical cores (found on Windows and Linux), or half the logical processors when the layout is unknown.
pub fn physical_core_count() -> usize {
    let cores = physical_cores().len();
    if cores > 0 {
        return cores;
    }
    let cores = linux_core_count();
    if cores > 0 {
        return cores;
    }
    let logical = std::thread::available_parallelism().map(|n| n.get()).unwrap_or(2);
    (logical / 2).max(1)
}

/// The most engines the pool starts by default. Measured on an i9-14900HX (24 cores), 8 to 24 engines took
/// 0.47 s down to 0.38 s for three times the memory; see `app/README.md`, Measured.
pub const DEFAULT_ENGINES_MAX: usize = 8;

/// How many engines to run when nobody says: one per physical core, at most [`DEFAULT_ENGINES_MAX`].
pub fn default_engine_count() -> usize {
    physical_core_count().min(DEFAULT_ENGINES_MAX)
}
