//! How much memory a process uses, as the system counts it: the same measure on every system, so that
//! numbers from different PCs can be compared.
//!
//! - Linux: `Private_Dirty` and `Pss` from `/proc/self/smaps_rollup` (memory only this process holds, and its
//!   fair share of shared memory), and `Rss`.
//! - Windows: `PrivateUsage` (the private commit; what Task Manager calls "Commit size") and the working set,
//!   from `GetProcessMemoryInfo`.
//! - macOS: `phys_footprint` (what Activity Monitor calls "Memory") and the resident size, from `proc_pid_rusage`.
//!
//! "Private" is what is left when the process ends, so it is the number to add up over engines.

use serde::Serialize;

#[derive(Debug, Clone, Copy, Default, Serialize)]
pub struct ProcessMemory {
    /// Memory only this process holds, in MB: Private_Dirty (Linux), PrivateUsage (Windows), phys_footprint (macOS).
    pub private_mb: f64,
    /// Everything of the process that is in RAM, shared libraries included, in MB.
    pub resident_mb: f64,
    /// Linux only: Pss in MB, resident memory with each shared page split between the processes that map it.
    pub proportional_mb: Option<f64>,
}

const MB: f64 = 1024.0 * 1024.0;

/// The memory of the calling process, or None when the system doesn't say.
pub fn current() -> Option<ProcessMemory> {
    imp::current()
}

/// What the private-memory number is called on this system.
pub const PRIVATE_NAME: &str = imp::PRIVATE_NAME;

#[cfg(target_os = "linux")]
mod imp {
    use super::*;
    pub const PRIVATE_NAME: &str = "Private_Dirty";

    pub fn current() -> Option<ProcessMemory> {
        parse(&std::fs::read_to_string("/proc/self/smaps_rollup").ok()?)
    }

    pub(super) fn parse(text: &str) -> Option<ProcessMemory> {
        let kb = |name: &str| -> Option<f64> {
            let line = text.lines().find(|line| line.starts_with(name))?;
            line[name.len()..].trim_start_matches(':').split_whitespace().next()?.parse::<f64>().ok()
        };
        Some(ProcessMemory {
            private_mb: kb("Private_Dirty")? * 1024.0 / MB,
            resident_mb: kb("Rss")? * 1024.0 / MB,
            proportional_mb: kb("Pss").map(|pss| pss * 1024.0 / MB),
        })
    }
}

#[cfg(windows)]
mod imp {
    use super::*;
    use std::ffi::c_void;
    pub const PRIVATE_NAME: &str = "PrivateUsage";

    #[repr(C)]
    struct Counters {
        cb: u32,
        page_fault_count: u32,
        peak_working_set_size: usize,
        working_set_size: usize,
        quota_peak_paged_pool_usage: usize,
        quota_paged_pool_usage: usize,
        quota_peak_non_paged_pool_usage: usize,
        quota_non_paged_pool_usage: usize,
        pagefile_usage: usize,
        peak_pagefile_usage: usize,
        private_usage: usize,
    }

    #[link(name = "kernel32")]
    extern "system" {
        fn GetCurrentProcess() -> *mut c_void;
        fn K32GetProcessMemoryInfo(process: *mut c_void, counters: *mut Counters, size: u32) -> i32;
    }

    pub fn current() -> Option<ProcessMemory> {
        // SAFETY: a plain struct filled in by the system, for the current process.
        unsafe {
            let mut counters: Counters = std::mem::zeroed();
            counters.cb = std::mem::size_of::<Counters>() as u32;
            if K32GetProcessMemoryInfo(GetCurrentProcess(), &mut counters, counters.cb) == 0 {
                return None;
            }
            Some(ProcessMemory { private_mb: counters.private_usage as f64 / MB, resident_mb: counters.working_set_size as f64 / MB, proportional_mb: None })
        }
    }
}

#[cfg(target_os = "macos")]
mod imp {
    use super::*;
    pub const PRIVATE_NAME: &str = "phys_footprint";

    extern "C" {
        fn proc_pid_rusage(pid: i32, flavor: i32, buffer: *mut u8) -> i32;
    }

    pub fn current() -> Option<ProcessMemory> {
        // rusage_info_v2: a 16 byte uuid, then u64 counters; the resident size is the 7th, phys_footprint the 8th.
        let mut buffer = [0u8; 512];
        // SAFETY: the buffer is larger than rusage_info_v2.
        let status = unsafe { proc_pid_rusage(std::process::id() as i32, 2, buffer.as_mut_ptr()) };
        if status != 0 {
            return None;
        }
        let at = |offset: usize| u64::from_ne_bytes(buffer[offset..offset + 8].try_into().unwrap()) as f64 / MB;
        Some(ProcessMemory { private_mb: at(72), resident_mb: at(64), proportional_mb: None })
    }
}

#[cfg(not(any(target_os = "linux", windows, target_os = "macos")))]
mod imp {
    use super::*;
    pub const PRIVATE_NAME: &str = "private";
    pub fn current() -> Option<ProcessMemory> {
        None
    }
}

#[cfg(all(test, target_os = "linux"))]
mod tests {
    #[test]
    fn reads_this_process() {
        let memory = super::current().expect("smaps_rollup");
        assert!(memory.resident_mb > 0.5 && memory.private_mb > 0.0 && memory.private_mb <= memory.resident_mb);
        assert!(memory.proportional_mb.is_some());
    }

    #[test]
    fn parses_rollup_lines() {
        let text = "Rss:               2048 kB\nPss:               1024 kB\nPrivate_Dirty:      512 kB\n";
        let memory = super::imp::parse(text).unwrap();
        assert_eq!((memory.resident_mb, memory.private_mb, memory.proportional_mb), (2.0, 0.5, Some(1.0)));
    }
}
