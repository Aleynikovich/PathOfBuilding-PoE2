//! An engine as a child process: one JSON request per line on stdin, one JSON answer per
//! line on stdout. The first line it prints says whether PoB loaded.

use crate::lua::Engine;
use crate::{cores, pool, Error, Result};
use serde_json::json;
use std::io::{BufRead, Write};
use std::path::PathBuf;

/// The first argument that turns a program into an engine process.
pub(crate) const COMMAND: &str = "engine-worker";

/// Call this first thing in `main` of any program that uses a [`crate::Pool`] of processes.
/// When the program was started as an engine (by a pool), it serves requests until its
/// input closes and then exits; otherwise it returns at once.
pub fn run_worker_if_requested() {
    let args: Vec<String> = std::env::args().collect();
    if args.get(1).map(String::as_str) != Some(COMMAND) {
        return;
    }
    std::process::exit(serve(&args[2..]));
}

fn boot(args: &[String]) -> Result<Engine> {
    let mut pob_root = None;
    let mut core = None;
    let mut args = args.iter();
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--pob" => pob_root = args.next().map(PathBuf::from),
            "--core-mask" => core = args.next().and_then(|mask| mask.parse::<usize>().ok()),
            other => return Err(Error::new(format!("unknown engine option '{other}'"))),
        }
    }
    let pob_root = pob_root.ok_or_else(|| Error::new("the engine process needs --pob <folder>"))?;
    if let Some(mask) = core {
        cores::pin_current_thread(mask);
    }
    pool::open_pob(&pob_root)?;
    Engine::boot()
}

/// The request that asks the process itself, not PoB, how much memory it uses (see [`crate::memory`]).
pub(crate) const MEMORY_REQUEST: &str = "{\"cmd\":\"proc.mem\"";

/// This process's memory as the system counts it, with the Lua heap from `Engine.lua`'s `mem`.
fn memory_answer(engine: &Engine) -> Result<String> {
    let heap: serde_json::Value = serde_json::from_str(&engine.handle("{\"cmd\":\"mem\"}")?).map_err(|e| Error::new(e.to_string()))?;
    let memory = crate::memory::current().ok_or_else(|| Error::new("this system doesn't say how much memory a process uses"))?;
    Ok(json!({ "ok": true, "pid": std::process::id(), "heapMB": heap["heapMB"], "memory": memory, "privateName": crate::memory::PRIVATE_NAME }).to_string())
}

fn serve(args: &[String]) -> i32 {
    let mut output = std::io::stdout().lock();
    let mut say = |line: &str| output.write_all(line.as_bytes()).and_then(|_| output.write_all(b"\n")).and_then(|_| output.flush()).is_ok();
    let engine = match boot(args) {
        Ok(engine) => engine,
        Err(error) => {
            say(&json!({ "ok": false, "error": error.to_string() }).to_string());
            return 1;
        }
    };
    if !say(&json!({ "ok": true }).to_string()) {
        return 1;
    }
    for line in std::io::stdin().lock().lines() {
        let Ok(request) = line else { break };
        if request.trim().is_empty() {
            continue;
        }
        let answer = if request.starts_with(MEMORY_REQUEST) { memory_answer(&engine) } else { engine.handle(&request) };
        let answer = answer.unwrap_or_else(|error| json!({ "ok": false, "error": error.to_string() }).to_string());
        if !say(&answer) {
            break;
        }
    }
    0
}
