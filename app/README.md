# app/: the fork's own app

Fork-only code. Upstream never touches this folder, so it can't cause merge conflicts.

It holds two pieces:

- **The window** (`src/`, `src-tauri/`): a new user interface for Path of Building, built with Tauri: the
  build's stats, gear, passive tree, skills, calculations and configuration side by side in one window.
- **`engine/`**: a Rust program and library that runs Path of Building's calculations on every CPU core at
  once. The window gets all its numbers from it.

## The window

What it does today:

- **Opens builds** from the folders PoB saves to, from a build file anywhere, or from a pasted build code.
  The build the tests use is always listed as "Sample build".
- **Keeps the build's numbers in view.** The Stats pane is PoB's sidebar of stats, with the main skill above
  it and, for DPS, life, energy shield, mana and effective HP, the change against the build as it was opened.
- **Shows the parts of the build side by side.** The window is a workspace of seven panes: Stats, Gear, Tree,
  Skills, Best next nodes, Calcs and Config. The first arrangement is chosen from the width of the window.
  Stats starts as a column on the left. On the widest screens every other pane has its own column too; with
  less room panes stack (the tree over the skills, the calcs over the config) and then share a box as tabs.
  The tree starts in a box of its own.
- **Lets you arrange the panes.** Drag a tab onto another box's tabs to share that box, or onto the edge of a
  box to split it. Drag the borders between boxes. Each box's header has "+" (add a closed pane as a tab),
  maximise, and a menu to pop the box out into a window of its own, float it over the others, dock it back
  in the main window, or close it. A popped-out window can go to another screen, and its tabs can be dragged
  back to the main window. A box docked back goes back where it was: into its place when it comes from a
  window, beside the box it was next to when it was floating (or to the right edge, when that was between
  two columns of stacked boxes). When a box leaves or comes back, only the tree changes width: the other
  columns keep theirs, and a box that comes back has the width it had. The Layout menu in the top bar shows
  or hides each pane, and "Reset layout" goes back to the arrangement for the window's width. Until you
  change the arrangement it follows the window's width; after that it is saved, pop-outs included, and comes
  back when the app starts.
- **Draws the passive tree with the game's artwork**, the way PoB draws it: node icons and frames, the
  connections, class and ascendancy art, jewels in their sockets. Drag to move, wheel to zoom, `/` to search
  node names and text.
- **Marks every node by what it would add** (PoB's node power) with a ring around it. "Rank by" picks the
  stat; the default is PoB's combined offence/defence view, with an orange ring for the gain in DPS and a
  thinner blue one for the gain in defence. Brighter is more. Zoomed out, the rings become dots and the
  build's own path is drawn in gold, because PoB's art for the connections gets thinner than a pixel there.
- **Shows what a node would change.** Hovering a node shows, besides its text, what PoB says allocating it
  would change: for the node alone and with the whole path to it. For an allocated node it shows what the
  build would lose without it, and without what depends on it. Nothing in the build changes.
- **Lists the best next nodes**, ranked per passive point, by whole path, or by the node alone. The list can be
  narrowed to nodes within a few points, and to small, notable, keystone or ascendancy nodes. The five best
  carry their rank on the tree. Click a row to find the node; hovering shows the path a click would allocate.
- **Edits the tree**: click a node to allocate it with the path to it, click an allocated node to remove it and
  what only it connects. Undo (`Ctrl+Z`), redo (`Ctrl+Y`), and Reset to the build as opened. Str/Dex/Int above
  the tree sets what the "+5 to any Attribute" nodes on a new path become.
- **Skills**: the skill groups with their gems. Any group can be made the main skill; the sidebar and node
  power follow.
- **Gear**: the list of item slots. Hovering an item previews it and clicking pins it. Below the list is PoB's
  own tooltip for the item, and what the build's stats would be without it. Read-only.
- **Calcs**: the sections of PoB's Calcs tab, with a filter and sections that open and close.
- **Config**: the options of PoB's Configuration tab that apply to the build (the enemy, charges, conditions,
  quest rewards), shown by PoB's own rules, with a filter and a switch that shows only the options that were
  changed. Changing one recalculates the build; a gold mark shows what differs from PoB's default.
- **Saves the result** ("Save as...") as a normal build file that PoB opens.

After every change the whole tree is ranked again. On the PC below that takes about 0.75 s for the combined
view and 1.7 to 2.4 s for a single stat with per-point values, with 8 engines.

### Running it

Needs Rust (`winget install Rustlang.Rustup`), Node.js, and WebView2, which Windows 11 has.

```
cd app
npm install
npm run app          # development: opens the window, reloads when the code changes
npm run app:build    # release: builds app\target\release\pob-app.exe
```

The first run compiles for a few minutes. The program has to stay inside this checkout: it finds PoB's `src/`
and `runtime/` by walking up from its own folder (or set `POB_ROOT`). `POB_ENGINES=4` starts four engines
instead of one per core.

### How it is built

- `src-tauri/` (Rust) is the program. `main.rs` holds the commands the window can send; `session.rs` owns the
  engine pool and the open build, and lets one request at the engines at a time (a node preview goes to
  one engine and changes nothing); `builds.rs` finds builds,
  unpacks build codes and writes build files; `art.rs` reads the tree's artwork from `src/TreeData/` and
  unpacks it; `popout.rs` makes the pop-out windows (see below).
- `src/` (TypeScript, React) is the window. `tree/renderer.ts` draws the tree with WebGL and handles the
  pointer; `tree/art.ts` puts PoB's texture files on the graphics card as they are (they are compressed
  textures already); `tree/model.ts` ranks the nodes; `panels/` is everything around the tree, one file for
  each pane; `text/PobText.tsx` colours text that carries PoB's colour codes.
- The workspace is [dockview](https://dockview.dev) (`dockview-react`, pinned to one exact version), themed
  with our own CSS in `panels/dock.css`. `panels/layout.ts` holds the table of first arrangements by width
  and the saved arrangement (local storage, `pob.layout.v1`); `panels/Workspace.tsx` hosts the dock, the box
  headers and the pop-outs. The panes keep running in the main page: a pop-out window is
  `public/popout.html`, an empty page the main page draws into, so the tree keeps its renderer and its
  artwork on the graphics card when it moves to another window.
- Pop-out windows: Tauri only lets a page open a window when the main window is built in code with a handler
  for it (`main.rs`, `popout.rs`), which allows only `popout.html` on the app's own address. Closing is done
  by the app, never by the page: a page's own `window.close()` leaves an empty frame behind. Tauri 2.13 also
  hangs if a window finishes closing while another is being made (both need the same lock, and making a
  window runs Windows' message loop), so `popout.rs` lets a closing pop-out finish before making the next one,
  and puts off a close that arrives while one is being made.
- Everything shown comes from the engines, which got requests for it. `src/Ext/Engine/Tree.lua`: `tree` (every
  node with position, text and artwork, the connections, what is allocated, how to reach the rest),
  `tree.alloc`, `tree.dealloc`, `tree.undo`, `tree.redo`, and `tree.preview` (what allocating or removing one
  node would change, for the tooltip). `src/Ext/Engine/Sheet.lua`: `sheet` (skills, items, configuration,
  calcs), `skills.main`, `config.set`. And `save`. A change goes to every engine, so they keep holding the
  same build and nothing is loaded again; after each change the window takes the summary, the tree state and
  the sheet again.
- The look is deliberately plain: near-black neutral surfaces, hairlines, dense text. The colour comes from
  the game: its artwork in the tree, PoB's own colours for stats, gems and item text.

## The engine pool: why it exists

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
- `pob-engine ask <build.xml> <request>...` sends JSON requests to one engine and prints the answers, for
  working on the engine: `pob-engine ask build.xml "{\"cmd\":\"tree.state\"}"`.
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

- `Boot.lua` starts PoB without a window (through upstream's `HeadlessWrapper.lua`) in any LuaJIT host. It
  tells PoB the real size of each image, which PoB's layout of the tree's connections depends on.
- `Engine.lua` answers JSON requests: `load` a build's XML, `summary`, `save`, `power.plan`, `power.run`,
  `power.stats`, `tree`, the tree edits and `tree.preview`, `sheet` and its edits (`skills.main`,
  `config.set`), `gc`. The list is at the top of the file.
- `Tree.lua` gives the passive tree as plain data, with the artwork PoB draws each part with and where, and
  makes the edits, with upstream's `PassiveSpec` doing the allocating, so the rules are PoB's. It also works
  out what a node would change, from PoB's own node tooltip, without touching the build.
- `Sheet.lua` gives what PoB shows beside the tree: its sidebar, the skill groups, the item tooltips, the
  configuration options and the sections of the Calcs tab, each read from PoB's own controls.
- `NodePower.lua` splits node power into slices. It runs upstream's `CalcsTab:PowerBuilder` unchanged and
  only hides the nodes of the other slices from it. Nodes with the same modifiers stay in one slice, because
  PowerBuilder calculates each distinct set of modifiers once.
- `Stdio.lua` runs an engine as a plain `luajit` process with JSON lines on stdin and stdout, for hosts
  that aren't this Rust program.

Rust side (`app/engine/`):

- `lua.rs` loads LuaJIT at run time from PoB's own `runtime/lua51.dll`, so an engine is the same LuaJIT build
  with the same native modules as PoB itself. Nothing is compiled or linked against Lua.
- `pool.rs` starts the engines, sends requests, and runs node power: one engine makes the plan, every engine
  works on its slice at the same time, the answers are merged. `edit` sends a tree edit to every engine and
  checks that they still agree.
- `worker.rs` is the engine process. The pool starts its own program again with `engine-worker` as the first
  argument, so a program that uses a pool must call `pob_engine::run_worker_if_requested()` first in `main`.
- `cores.rs` finds the physical cores and pins threads (Windows only so far).
- `main.rs` is the `pob-engine` command line.

## Tests

- `spec/System/TestEngineNodePower_spec.lua` (runs with the other specs, also in the fork's CI): sliced node
  power equals upstream's PowerBuilder, node by node, for the combined view and for single stats.
- `spec/System/TestEngineTree_spec.lua` (same): the exported tree is PoB's tree (nodes, paths, connections,
  artwork), edits do what a click in PoB does, a saved build loads again with its edits, and the preview of a
  node is what PoB's tooltip says and changes nothing.
- `spec/System/TestEngineSheet_spec.lua` (same): the sidebar, skills, items, Calcs sections and configuration
  options are the ones PoB shows, and setting the main skill or an option does what PoB's own controls do.
- `cargo test --release` in `app/` (Windows, not in CI yet): three engine processes give the numbers of
  one engine, over real pipes, also after an edit; build codes, build files and the build list; which
  addresses may open a pop-out window, and the bookkeeping that keeps a closing pop-out from hanging the app.
- The window itself has no automated tests. It was checked by hand, driving the real window.

## Limits

- Skills and items can be read but not changed, apart from picking the main skill. Not there yet: the breakdown
  behind each number in the Calcs pane, notes, custom modifiers, importing a character from the game, weapon set passives, changing
  class or ascendancy, and a build's other tree specs. The build is calculated with them as saved.
- Items and gems are shown as text. PoB has no pictures of them.
- Undo and redo cover tree edits. Reset takes back everything.
- A node power run can't be stopped. An edit made while one is running waits for it to finish.
- Only node power is split across engines. Item and gem comparisons are not.
- Pinning, and using PoB's bundled LuaJIT, are Windows only. On Linux the engines use the system's LuaJIT
  (or the library named in `POB_LUAJIT`) and need the `luautf8` module installed; that path is untested.
- If upstream changes how PowerBuilder walks the tree, the slicing may stop matching. The spec catches
  that, and the nightly sync then leaves `main` alone and opens an issue.
