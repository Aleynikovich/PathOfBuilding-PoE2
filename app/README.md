# app/: the fork's own app

Fork-only code. Upstream never touches this folder, so it can't cause merge conflicts.

So far it holds one piece: **`engine/`**, a Rust program and library that runs Path of Building's
calculations on every CPU core at once. A new user interface (Tauri) is planned on top of it.

## Why it exists

PoB works out "node power" (which passive nodes add the most DPS, life or defence, and how much per point)
by recalculating the whole build once per node, one after another, on one core. For the level 61 test build
that is 3 seconds for the combined offence/defence view and almost 9 seconds for a single stat with
per-point values.

The calculation code is not rewritten. It stays upstream's Lua, so every upstream fix and new game mechanic
arrives with the nightly sync. The speed comes from running several copies of PoB side by side, each taking
a share of the passive tree. The results are the same numbers PoB itself produces; tests check that.

## Using it

Build it once (needs Rust: `winget install Rustlang.Rustup`):

```
cd app
cargo build --release
```

List the nodes that give the most of a stat per passive point:

```
app\target\release\pob-engine.exe power <build.xml> --stat CombinedDPS
```

```
8 engines, one per core started in 2.40 s; power of 3722 nodes for CombinedDPS in 2.37 s

  #  Node                     Type      Points   Node alone   Whole path    Per point
  1  Breath of Fire           Notable        1        +74.5        +74.5       +74.46
  2  Potent Incantation       Notable        1        +46.2        +46.2       +46.22
  3  Blackflame Covenant      Keystone       3       +116.6       +116.6       +38.88
```

- `<build.xml>` is a build saved by PoB (its Builds folder), or `spec/System/fixtures/Engine/witch61.xml`.
- `--stat` takes the stats of PoB's power report: `Life`, `CombinedDPS`, `FullDPS`, `EnergyShield`,
  `TotalEHP`, `Mana`, `Spirit` and so on (the `stat` names in `data.powerStatList`, `src/Modules/Data.lua`).
  Without `--stat` you get PoB's combined offence/defence view.
- `--sort power` ranks by the single best node instead of the best gain per point.
- `--json` prints every node instead of a table.
- `pob-engine bench <build.xml>` times node power with different numbers of engines.
- `pob-engine --help` lists the rest.

## Measured

Ryzen 7 5800X (8 cores, 16 threads), 32 GB, Windows 11, PoB's own LuaJIT, 2026-12-09. Build: the level 61
Infernalist in `spec/System/fixtures/Engine/witch61.xml`, whole tree (3722 nodes with a power). Times are the
median of repeated runs in a pool that is already running.

| Engines | Offence/defence view | One stat, with per-point | Memory |
|---|---|---|---|
| 1 (what PoB does today) | 3.12 s | 8.72 s | 0.13 GB |
| 4 | 0.78 s | not measured | 0.5 GB |
| 8, one per core (the default) | 0.62 s | 1.73 s | 1.0 GB |
| 16, one per thread | 0.55 s | 1.50 s | 2.0 GB |

- Starting 8 engines takes 2.4 s, once. Loading a build into all of them takes 0.3 s.
- The first run after starting is slower (0.7 s instead of 0.6 s) while LuaJIT warms up.
- Every row gave exactly the same numbers as one engine.

What decides the speed, each measured:

- **One engine per physical core, pinned.** Two engines on the two threads of one core get in each other's
  way. Windows did that on its own with only two engines running.
- **Engines as separate processes, not threads.** Eight engines inside one process took 0.74 s; as eight
  processes, 0.62 s. Engines in one process compete for that process's memory bookkeeping.
- **Garbage collection while idle.** One whole-tree run produces about 560 MB of garbage. The pool tells
  the engines to collect it after a run, while nobody waits, so the collector doesn't step in during the next.
- **It doesn't scale to 8 times.** With all 8 cores busy each engine runs at about 60% of its solo speed:
  PoB's calculation is limited by memory and cache, which the cores share.

## How it works

Lua side (`src/Ext/Engine/`, runs inside each engine):

- `Boot.lua` starts PoB without a window (through upstream's `HeadlessWrapper.lua`) in any LuaJIT host.
- `Engine.lua` answers JSON requests: `load` a build's XML, `summary`, `power.plan`, `power.run`, `gc`.
- `NodePower.lua` splits node power into slices. It runs upstream's `CalcsTab:PowerBuilder` unchanged and
  only hides the nodes of the other slices from it. Nodes with the same modifiers stay in one slice, because
  PowerBuilder calculates each distinct set of modifiers once.
- `Stdio.lua` runs an engine as a plain `luajit` process with JSON lines on stdin and stdout, for hosts
  that aren't this Rust program.

Rust side (`app/engine/`):

- `lua.rs` loads LuaJIT at run time from PoB's own `runtime/lua51.dll`, so an engine is the same LuaJIT build
  with the same native modules as PoB itself. Nothing is compiled or linked against Lua.
- `pool.rs` starts the engines, sends requests, and runs node power: one engine makes the plan, every engine
  works on its slice at the same time, the answers are merged.
- `worker.rs` is the engine process. The pool starts its own program again with `engine-worker` as the first
  argument, so a program that uses a pool must call `pob_engine::run_worker_if_requested()` first in `main`.
- `cores.rs` finds the physical cores and pins threads (Windows only so far).
- `main.rs` is the `pob-engine` command line.

## Tests

- `spec/System/TestEngineNodePower_spec.lua` (runs with the other specs, also in the fork's CI): sliced node
  power equals upstream's PowerBuilder, node by node, for the combined view and for single stats.
- `cargo test --release` in `app/` (Windows, not in CI yet): three engine processes give the numbers of
  one engine, over real pipes.

## Limits

- After any change to the build, every engine has to load the build's XML again (0.3 s). There are no
  requests yet for single edits such as "allocate this node".
- Only node power is split across engines. Item and gem comparisons are not.
- Pinning, and using PoB's bundled LuaJIT, are Windows only. On Linux the engines use the system's LuaJIT
  (or the library named in `POB_LUAJIT`) and need the `luautf8` module installed; that path is untested.
- If upstream changes how PowerBuilder walks the tree, the slicing may stop matching. The spec catches
  that, and the nightly sync then leaves `main` alone and opens an issue.
