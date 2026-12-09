//! A pool of PoB engines, one per thread, and the work that is split between them.

use crate::cores;
use crate::lua::{Engine, LuaLib};
use crate::{Error, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::cmp::Ordering;
use std::collections::HashSet;
use std::io::{BufRead, BufReader, BufWriter, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::sync::{mpsc, Arc};
use std::thread;
use std::time::{Duration, Instant};

/// PoB's XML and JSON parsers recurse; give them more room than Rust's 2 MB default.
const ENGINE_STACK_BYTES: usize = 16 * 1024 * 1024;

pub struct PoolConfig {
    /// The PoB checkout (the folder that holds `src/` and `runtime/`).
    pub pob_root: PathBuf,
    /// How many engines to start. 0 means one per physical core.
    pub engines: usize,
    /// Keep each engine on its own physical core.
    pub pin: bool,
    /// After a node power run, let every engine collect its garbage while nobody waits.
    pub idle_gc: bool,
    /// false (the default): every engine is a child process. true: every engine is a thread
    /// of this process, which then changes its working directory to PoB's `src/`.
    /// Processes are faster once several engines run at the same time, because engines in
    /// one process compete for its memory bookkeeping. Measured on a Ryzen 7 5800X with 8
    /// engines: 0.54 s per node power run as processes, 0.74 s as threads.
    pub in_process: bool,
    /// The program started for each engine process; it must call
    /// [`crate::run_worker_if_requested`] first thing. Default: this program itself.
    pub worker_exe: Option<PathBuf>,
}

impl PoolConfig {
    pub fn new(pob_root: impl Into<PathBuf>) -> PoolConfig {
        PoolConfig { pob_root: pob_root.into(), engines: 0, pin: true, idle_gc: true, in_process: false, worker_exe: None }
    }
}

enum Job {
    Request(String, mpsc::Sender<(Result<String>, Duration)>),
    Stop,
}

struct Worker {
    jobs: mpsc::Sender<Job>,
    thread: Option<thread::JoinHandle<()>>,
}

/// Where the engines live.
#[derive(Clone)]
enum Backend {
    Threads(Arc<LuaLib>),
    Processes { exe: PathBuf, pob_root: PathBuf },
}

/// One engine, as its worker thread sees it.
enum Link {
    Local(Engine),
    Remote { process: Child, input: Option<BufWriter<ChildStdin>>, output: BufReader<ChildStdout> },
}

impl Link {
    fn open(backend: &Backend, core: Option<usize>) -> Result<Link> {
        match backend {
            Backend::Threads(lib) => {
                if let Some(mask) = core {
                    cores::pin_current_thread(mask);
                }
                Ok(Link::Local(Engine::boot(lib.clone())?))
            }
            Backend::Processes { exe, pob_root } => {
                let mut command = Command::new(exe);
                command.arg(crate::worker::COMMAND).arg("--pob").arg(pob_root);
                if let Some(mask) = core {
                    command.arg("--core-mask").arg(mask.to_string());
                }
                command.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::inherit());
                #[cfg(windows)]
                {
                    use std::os::windows::process::CommandExt;
                    const CREATE_NO_WINDOW: u32 = 0x0800_0000;
                    command.creation_flags(CREATE_NO_WINDOW);
                }
                let mut process = command.spawn().map_err(|e| Error::new(format!("can't start {}: {e}", exe.display())))?;
                let input = process.stdin.take().map(BufWriter::new);
                let output = process.stdout.take().map(BufReader::new).ok_or_else(|| Error::new("the engine process has no output pipe"))?;
                let mut link = Link::Remote { process, input, output };
                // Its first line says whether PoB loaded
                let ready = link.read_line()?;
                let ready: Value = serde_json::from_str(&ready).map_err(|_| Error::new(format!("{} isn't an engine program: it printed '{}'", exe.display(), ready.trim())))?;
                if ready["ok"].as_bool() != Some(true) {
                    return Err(Error::new(ready["error"].as_str().unwrap_or("the engine process failed to start")));
                }
                Ok(link)
            }
        }
    }

    fn read_line(&mut self) -> Result<String> {
        let Link::Remote { output, .. } = self else {
            return Err(Error::new("an engine thread has no pipe to read"));
        };
        let mut line = String::new();
        match output.read_line(&mut line) {
            Ok(0) => Err(Error::new("the engine process exited")),
            Ok(_) => Ok(line),
            Err(e) => Err(Error::new(format!("can't read from the engine process: {e}"))),
        }
    }

    fn ask(&mut self, request: &str) -> Result<String> {
        match self {
            Link::Local(engine) => engine.handle(request),
            Link::Remote { input, .. } => {
                let pipe = input.as_mut().ok_or_else(|| Error::new("the engine process is closed"))?;
                pipe.write_all(request.as_bytes())
                    .and_then(|_| pipe.write_all(b"\n"))
                    .and_then(|_| pipe.flush())
                    .map_err(|e| Error::new(format!("can't write to the engine process: {e}")))?;
                self.read_line()
            }
        }
    }
}

impl Drop for Link {
    fn drop(&mut self) {
        if let Link::Remote { process, input, .. } = self {
            // Closing its input ends the engine process
            drop(input.take());
            let _ = process.wait();
        }
    }
}

/// An answer that an engine is still working on.
pub struct Pending {
    answer: mpsc::Receiver<(Result<String>, Duration)>,
}

impl Pending {
    /// Waits for the answer. A request the engine refused (`ok = false`) is an error.
    pub fn wait(self) -> Result<Value> {
        self.wait_timed().map(|(value, _)| value)
    }

    /// Like [`Pending::wait`], with the time the engine spent on the request.
    pub fn wait_timed(self) -> Result<(Value, Duration)> {
        let (text, spent) = self.answer.recv().map_err(|_| Error::new("an engine thread stopped before it answered"))?;
        let value: Value = serde_json::from_str(&text?).map_err(|e| Error::new(format!("an engine answered with invalid JSON: {e}")))?;
        if value.get("ok").and_then(Value::as_bool) == Some(true) {
            Ok((value, spent))
        } else {
            let message = value.get("error").and_then(Value::as_str).unwrap_or("the engine refused the request without saying why");
            Err(Error::new(message))
        }
    }
}

/// What to work out for every passive node.
#[derive(Debug, Clone, Default)]
pub struct PowerOptions {
    /// A stat of PoB's power report ("Life", "CombinedDPS", "FullDPS"...). None is PoB's
    /// combined offence/defence view.
    pub stat: Option<String>,
    /// Only nodes at most this many points away from the allocated tree.
    pub max_depth: Option<u32>,
}

/// One passive node's power, as PoB's own PowerBuilder worked it out.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PowerNode {
    pub id: Value,
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default, rename = "type")]
    pub kind: Option<String>,
    #[serde(default)]
    pub ascendancy: Option<String>,
    #[serde(default)]
    pub alloc: bool,
    /// Passive points needed to reach the node (1000 when it can't be reached).
    #[serde(default)]
    pub distance: Option<f64>,
    /// Change of the chosen stat from this node alone (or the offence value in the combined view).
    #[serde(default)]
    pub single_stat: Option<f64>,
    /// Change of the chosen stat from allocating the whole path to this node.
    #[serde(default)]
    pub path_power: Option<f64>,
    /// Combined view: DPS gained, as a fraction of current DPS.
    #[serde(default)]
    pub offence: Option<f64>,
    /// Combined view: PoB's defence score.
    #[serde(default)]
    pub defence: Option<f64>,
}

impl PowerNode {
    /// Gain per passive point: the whole path's gain divided by its length, as PoB's power
    /// report shows it. In the combined view, the node's DPS gain divided by the distance.
    pub fn per_point(&self) -> Option<f64> {
        let distance = self.distance.filter(|d| *d >= 1.0)?;
        self.path_power.or(self.offence).map(|gain| gain / distance)
    }
}

/// The largest values over the tree, which PoB uses to scale its heat map.
#[derive(Debug, Clone, Copy, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct PowerMax {
    pub single_stat: f64,
    pub offence: f64,
    pub offence_per_point: f64,
    pub defence: f64,
    pub defence_per_point: f64,
}

impl PowerMax {
    fn merge(&mut self, other: &PowerMax) {
        self.single_stat = self.single_stat.max(other.single_stat);
        self.offence = self.offence.max(other.offence);
        self.offence_per_point = self.offence_per_point.max(other.offence_per_point);
        self.defence = self.defence.max(other.defence);
        self.defence_per_point = self.defence_per_point.max(other.defence_per_point);
    }
}

#[derive(Debug, Clone, Default)]
pub struct PowerTiming {
    /// Dividing the tree between the engines.
    pub plan: Duration,
    /// From sending the slices until the last engine answered.
    pub run: Duration,
    /// What each engine spent on its slice.
    pub engines: Vec<Duration>,
}

#[derive(Debug, Clone)]
pub struct NodePower {
    /// Every node PoB gave a power to, sorted by id.
    pub nodes: Vec<PowerNode>,
    pub power_max: PowerMax,
    pub timing: PowerTiming,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct SliceAnswer {
    nodes: Vec<PowerNode>,
    #[serde(default)]
    power_max: PowerMax,
}

pub struct Pool {
    workers: Vec<Worker>,
    boot_time: Duration,
    pinned: bool,
    idle_gc: bool,
}

impl Pool {
    /// Starts the engines and waits until PoB has loaded in every one of them.
    pub fn start(config: PoolConfig) -> Result<Pool> {
        let started = Instant::now();
        let backend = if config.in_process {
            Backend::Threads(open_pob(&config.pob_root)?)
        } else {
            if !config.pob_root.join("src").join("Ext").join("Engine").join("Boot.lua").is_file() {
                return Err(Error::new(format!("{} has no src/Ext/Engine/Boot.lua", config.pob_root.display())));
            }
            let exe = match &config.worker_exe {
                Some(exe) => exe.clone(),
                None => std::env::current_exe().map_err(|e| Error::new(format!("can't find this program's own path: {e}")))?,
            };
            Backend::Processes { exe, pob_root: config.pob_root.clone() }
        };

        let cores = if config.pin { cores::physical_cores() } else { Vec::new() };
        let count = if config.engines == 0 { cores::physical_core_count() } else { config.engines };
        let (ready_tx, ready_rx) = mpsc::channel::<(usize, Result<()>)>();
        let mut pool = Pool { workers: Vec::with_capacity(count), boot_time: Duration::ZERO, pinned: !cores.is_empty(), idle_gc: config.idle_gc };
        for index in 0..count {
            let (jobs_tx, jobs_rx) = mpsc::channel::<Job>();
            let backend = backend.clone();
            let ready = ready_tx.clone();
            let core = if cores.is_empty() { None } else { Some(cores[index % cores.len()]) };
            let thread = thread::Builder::new()
                .name(format!("pob-engine-{index}"))
                .stack_size(ENGINE_STACK_BYTES)
                .spawn(move || {
                    let mut engine = match Link::open(&backend, core) {
                        Ok(engine) => {
                            let _ = ready.send((index, Ok(())));
                            engine
                        }
                        Err(error) => {
                            let _ = ready.send((index, Err(error)));
                            return;
                        }
                    };
                    drop(ready);
                    for job in jobs_rx {
                        match job {
                            Job::Request(request, reply) => {
                                let began = Instant::now();
                                let answer = engine.ask(&request);
                                let _ = reply.send((answer, began.elapsed()));
                            }
                            Job::Stop => break,
                        }
                    }
                })
                .map_err(|e| Error::new(format!("can't start an engine thread: {e}")))?;
            pool.workers.push(Worker { jobs: jobs_tx, thread: Some(thread) });
        }
        drop(ready_tx);
        for _ in 0..count {
            match ready_rx.recv() {
                Ok((_, Ok(()))) => {}
                Ok((index, Err(error))) => return Err(Error::new(format!("engine {index} failed to start: {error}"))),
                Err(_) => return Err(Error::new("an engine thread died while PoB was loading")),
            }
        }
        pool.boot_time = started.elapsed();
        Ok(pool)
    }

    /// The number of engines.
    pub fn len(&self) -> usize {
        self.workers.len()
    }

    pub fn is_empty(&self) -> bool {
        self.workers.is_empty()
    }

    /// How long it took to start every engine.
    pub fn boot_time(&self) -> Duration {
        self.boot_time
    }

    /// Whether each engine is kept on its own physical core.
    pub fn pinned(&self) -> bool {
        self.pinned
    }

    /// Queues a request for one engine without waiting for the answer.
    pub fn send(&self, engine: usize, request: &Value) -> Pending {
        let (reply, answer) = mpsc::channel();
        let failure = match self.workers.get(engine) {
            Some(worker) => worker.jobs.send(Job::Request(request.to_string(), reply.clone())).err().map(|_| format!("engine {engine} has stopped")),
            None => Some(format!("there is no engine {engine}")),
        };
        if let Some(message) = failure {
            let _ = reply.send((Err(Error::new(message)), Duration::ZERO));
        }
        Pending { answer }
    }

    /// Sends a request to one engine and waits for its answer.
    pub fn request(&self, engine: usize, request: &Value) -> Result<Value> {
        self.send(engine, request).wait()
    }

    /// Sends the same request to every engine at once and waits for all answers.
    pub fn broadcast(&self, request: &Value) -> Result<Vec<Value>> {
        let pending: Vec<Pending> = (0..self.len()).map(|engine| self.send(engine, request)).collect();
        pending.into_iter().map(Pending::wait).collect()
    }

    /// Loads a build from its XML into every engine and returns its summary.
    pub fn load_build(&self, xml: &str, name: &str) -> Result<Value> {
        let answers = self.broadcast(&json!({ "cmd": "load", "xml": xml, "name": name }))?;
        let summary = answers.first().map(|answer| answer["summary"].clone()).ok_or_else(|| Error::new("the pool has no engines"))?;
        for (engine, answer) in answers.iter().enumerate().skip(1) {
            if answer["summary"] != summary {
                return Err(Error::new(format!("engine {engine} loaded the build differently from engine 0")));
            }
        }
        Ok(summary)
    }

    /// Sends an edit of the build (`tree.alloc`, `tree.dealloc`, `tree.undo`, `tree.redo`) to
    /// every engine, so that they keep holding the same build, and returns what the build is
    /// now: `summary` and `state`. An edit PoB refuses is an error and changes nothing.
    pub fn edit(&self, request: &Value) -> Result<Value> {
        let pending: Vec<Pending> = (0..self.len()).map(|engine| self.send(engine, request)).collect();
        let mut answers: Vec<Result<Value>> = pending.into_iter().map(Pending::wait).collect();
        let agree = answers.windows(2).all(|pair| match (&pair[0], &pair[1]) {
            (Ok(a), Ok(b)) => a["summary"] == b["summary"] && a["state"] == b["state"],
            (Err(a), Err(b)) => a == b,
            _ => false,
        });
        if !agree {
            return Err(Error::new("the engines no longer hold the same build: load the build again"));
        }
        if answers.is_empty() {
            return Err(Error::new("the pool has no engines"));
        }
        answers.swap_remove(0)
    }

    /// Loads a build file into every engine.
    pub fn load_build_file(&self, path: &Path) -> Result<Value> {
        let xml = std::fs::read_to_string(path).map_err(|e| Error::new(format!("can't read {}: {e}", path.display())))?;
        let name = path.file_stem().and_then(|stem| stem.to_str()).unwrap_or("Build");
        self.load_build(&xml, name)
    }

    /// Works out the power of every passive node, each engine taking a share of the tree.
    /// Every engine must hold the same build ([`Pool::load_build`]).
    pub fn node_power(&self, options: &PowerOptions) -> Result<NodePower> {
        let began = Instant::now();
        let plan = self.request(0, &json!({ "cmd": "power.plan", "slices": self.len(), "stat": options.stat }))?;
        let slices = plan["slices"].as_array().filter(|slices| slices.len() == self.len()).ok_or_else(|| Error::new("the plan doesn't have one slice per engine"))?;
        let plan_time = began.elapsed();

        let began = Instant::now();
        let pending: Vec<Pending> = slices
            .iter()
            .enumerate()
            .map(|(engine, ids)| self.send(engine, &json!({ "cmd": "power.run", "ids": ids, "stat": options.stat, "maxDepth": options.max_depth, "cluster": engine == 0 })))
            .collect();
        let mut answers = Vec::with_capacity(pending.len());
        for (engine, pending) in pending.into_iter().enumerate() {
            answers.push(pending.wait_timed().map_err(|e| Error::new(format!("engine {engine}: {e}")))?);
        }
        let run_time = began.elapsed();

        let mut nodes = Vec::new();
        let mut seen = HashSet::new();
        let mut power_max = PowerMax::default();
        let mut engine_times = Vec::with_capacity(answers.len());
        for (answer, spent) in answers {
            let slice: SliceAnswer = serde_json::from_value(answer).map_err(|e| Error::new(format!("an engine's node power answer has an unexpected shape: {e}")))?;
            for node in slice.nodes {
                if !seen.insert(node.id.to_string()) {
                    return Err(Error::new(format!("node {} came back from more than one engine", node.id)));
                }
                nodes.push(node);
            }
            power_max.merge(&slice.power_max);
            engine_times.push(spent);
        }
        nodes.sort_by(|a, b| compare_ids(&a.id, &b.id));

        if self.idle_gc {
            self.collect_garbage_later();
        }
        Ok(NodePower { nodes, power_max, timing: PowerTiming { plan: plan_time, run: run_time, engines: engine_times } })
    }

    /// Collects garbage in every engine and waits. Returns the engines' Lua memory in MB.
    pub fn collect_garbage(&self) -> Result<f64> {
        let answers = self.broadcast(&json!({ "cmd": "gc" }))?;
        Ok(answers.iter().filter_map(|answer| answer["heapMB"].as_f64()).sum())
    }

    /// Asks every engine to collect garbage once it has nothing else to do. Doesn't wait;
    /// a request sent right after simply queues behind the collection.
    pub fn collect_garbage_later(&self) {
        for engine in 0..self.len() {
            drop(self.send(engine, &json!({ "cmd": "gc" })));
        }
    }
}

impl Drop for Pool {
    fn drop(&mut self) {
        for worker in &self.workers {
            let _ = worker.jobs.send(Job::Stop);
        }
        for worker in &mut self.workers {
            if let Some(thread) = worker.thread.take() {
                let _ = thread.join();
            }
        }
    }
}

/// Numbers before text, numbers by value.
fn compare_ids(a: &Value, b: &Value) -> Ordering {
    match (a.as_f64(), b.as_f64()) {
        (Some(x), Some(y)) => x.partial_cmp(&y).unwrap_or(Ordering::Equal),
        (Some(_), None) => Ordering::Less,
        (None, Some(_)) => Ordering::Greater,
        (None, None) => a.to_string().cmp(&b.to_string()),
    }
}

/// Makes this process ready to run PoB: enters its `src/` folder (PoB loads its files by
/// relative path) and loads LuaJIT.
pub(crate) fn open_pob(pob_root: &Path) -> Result<Arc<LuaLib>> {
    let src = pob_root.join("src");
    let runtime = pob_root.join("runtime");
    if !src.join("Ext").join("Engine").join("Boot.lua").is_file() {
        return Err(Error::new(format!("{} has no src/Ext/Engine/Boot.lua", pob_root.display())));
    }
    std::env::set_current_dir(&src).map_err(|e| Error::new(format!("can't enter {}: {e}", src.display())))?;
    add_to_library_path(&runtime);
    LuaLib::load(&luajit_library(&runtime))
}

/// PoB's native Lua modules (lua-utf8.dll and friends) sit next to lua51.dll and load more
/// libraries from the same folder.
fn add_to_library_path(runtime: &Path) {
    let variable = if cfg!(windows) { "PATH" } else { "LD_LIBRARY_PATH" };
    let mut paths = vec![runtime.to_path_buf()];
    if let Some(current) = std::env::var_os(variable) {
        paths.extend(std::env::split_paths(&current).filter(|path| path != runtime));
    }
    if let Ok(joined) = std::env::join_paths(paths) {
        std::env::set_var(variable, joined);
    }
}

/// PoB's own LuaJIT on Windows. Elsewhere the system's, or the library named in `POB_LUAJIT`.
fn luajit_library(runtime: &Path) -> PathBuf {
    if let Some(path) = std::env::var_os("POB_LUAJIT") {
        return PathBuf::from(path);
    }
    if cfg!(windows) {
        runtime.join("lua51.dll")
    } else if cfg!(target_os = "macos") {
        PathBuf::from("libluajit-5.1.dylib")
    } else {
        PathBuf::from("libluajit-5.1.so.2")
    }
}
