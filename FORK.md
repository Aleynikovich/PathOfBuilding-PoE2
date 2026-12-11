# Path of Slop: how the fork is kept

Path of Slop is a fork of [PathOfBuildingCommunity/PathOfBuilding-PoE2](https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2),
built by a few friends. This file is about how the fork is kept. For contributors: the front page is
`.github/README.md` (GitHub shows it instead of upstream's `README.md`), the guide `.github/CONTRIBUTING.md`, and
the instructions for coding agents `AGENTS.md`. Upstream's own `README.md` and `CONTRIBUTING.md` stay as
upstream has them, so they never conflict in the nightly merge.

## Branches

- `main`: the working branch, upstream plus this fork's changes. Default branch.
- `dev`: an exact mirror of upstream `dev`. Never commit to it.

## Staying in sync

`.github/workflows/fork-sync.yml` runs nightly (or by hand from the Actions tab):

1. Mirrors upstream `dev` into `dev`.
2. Merges it into a `sync/upstream` branch and runs the tests.
3. If they pass, fast-forwards `main`. If the merge conflicts or the tests fail,
   `main` is left alone and an issue titled "Upstream sync needs attention" is opened.

`main` takes changes only through pull requests with one approval (the ruleset "main: changes come in through
pull requests"), without force pushes or deletion. Repository admins and deploy keys bypass it. The sync pushes
with a deploy key for that reason: its private half is the secret `SYNC_DEPLOY_KEY` (see the top of
`fork-sync.yml`).

The tests run through `fork-tests.yml`, which keeps a short `known_broken` list of upstream's own specs that
fail upstream too. They still run: a failure is a warning, and a pass prints a notice to take the spec off the
list. Only upstream's specs may go on it, never the fork's own (`TestEngine*`, `TestLiveSync*`, `TestSlopFix*`), and the cause
goes in a comment beside the entry.

Manual sync:

```
git fetch upstream
git checkout main
git merge upstream/dev
git push origin main
```

Local remotes: `origin` is this fork, `upstream` is the community repo (fetch only).

## Fork features

- **More of the 1.0 ascendancies' passives read** (#66, `src/Ext/Fixes/ModParser1_0.lua`). Patterns for lines of
  the Assassin's, Infiltrator's, Master at Arms' and Knight's passives that PoB's mod parser doesn't read yet, and
  two Configuration options they need, "Is the Attack Ambushing?" and "Killstreak:"
  (`src/Ext/Fixes/ConfigOptions1_0.lua`). Each pattern comes out when a nightly merge brings upstream's own for
  the same line. Spec: `spec/System/TestSlopAscendancy1_0_spec.lua`.
- **Live character sync and build history** (`src/Ext/LiveSync/`). Link a build to a PoE2 character in the
  build's **Live** tab. PoB then polls the character and records a snapshot whenever it changes, with a summary,
  stat deltas, diffs between snapshots and "branch from here". Snapshots are stored in
  `<user data>/LiveSync/characters/`. Design and hook list: `src/Ext/LiveSync/DESIGN.md`.
  Specs: `spec/System/TestLiveSync*_spec.lua`.
- **Engine pool: node power on every core** (`src/Ext/Engine/`, `app/engine/`). Runs one copy of PoB per CPU
  core (at most 8 by default), each working out a share of the passive tree, with upstream's calculation code
  unchanged. About 5 times faster than PoB's own node power on an 8-core PC. It comes as a command-line program, `pob-engine`, and is
  what the new window below runs on; PoB's own window doesn't use it. Usage, design and measurements:
  `app/README.md`. Specs: `spec/System/TestEngineNodePower_spec.lua`, and `cargo test --release` in `app/`.
- **A new window** (`app/src/`, `app/src-tauri/`, `app/gameart/`). A separate program, `path-of-slop.exe`,
  built with Tauri. One window for the build, made of seven panes (PoB's stats, gear, the passive tree, skills, the best
  next nodes, calcs and configuration) laid out side by side to fit the window's width. Panes can be dragged
  into other boxes, share a box as tabs, float, or pop out into windows of their own, and the arrangement is
  saved. The tree is drawn with the game's artwork, with the build's ascendancy in the middle circle. Node
  power (a mark on every node for what it would add, and the best next nodes) is off until asked for with the
  Power button or the `P` key. One engine runs the build; the others start when node power or gem power is
  asked for (the work starts at once on the first engine, and the others join it as they come up), and stop
  after 5 minutes without either, so the window stays light next to the game. Gear is shown as the game's inventory, and skills as rows in the style of the
  game's Skills panel, with a gem picker in the shape of the game's Gemcutting window that shows what each gem
  would change in its socket. Item art, skill and gem icons, the game's interface frames and its fonts are read
  at run time from your own Path of Exile 2 install (the Steam version; `POE2_PATH` points at it by hand); none
  of it is in the repository, and without the game the panes show text. Tree edits, gem edits and
  configuration changes share one undo history, and the main skill can be changed. How to run it, and what it
  can't do yet: `app/README.md`.
  Specs: `spec/System/TestEngineTree_spec.lua`, `spec/System/TestEngineSheet_spec.lua`,
  `spec/System/TestEngineGameArt_spec.lua`, `spec/System/TestEngineGems_spec.lua`, and
  `cargo test --release` in `app/`.

- **Path of Exile 2 1.0's data** (`src/Ext/Data1_0/`). PoB 0.25.0 has the 1.0 passive tree but the 0.x skill gems
  and item bases. This folder holds 1.0's gems, skills, stat descriptions and item bases, as upstream's exporter
  wrote them for the 1.0.0.1 client (upstream pull request #2724, which its author closed unmerged). Only the files
  that export changed are there. `Overlay.lua` loads them over PoB's own while PoB starts: an entry with the same
  id replaces PoB's, a new one is added, and PoB's entries that 1.0 dropped stay, so older builds still load. It
  also adds the skill types 1.0 names, and makes `Hit`, `Strike` and `TriggersOtherSkill` stand for PoB's
  `Damage`, `MeleeSingleTarget` and `Triggers`, which 1.0 renamed. Where 1.0 gives one name to several gems (a
  unique item's or an ascendancy's own Withering Presence, Herald of Ash or Leylines, the weapon variants of Parry),
  the name finds the gem itself, the same one on every start; the other versions stay for what grants them. The stat
  describer (gem tooltips) and the trade helpers read 1.0's stat description files where the export has them. The hooks are a few lines marked
  `-- Path of Slop #58` in `src/Modules/Data.lua`, `src/Modules/StatDescriber.lua` and
  `src/Classes/TradeHelpers.lua`.
  - The exported files are never edited by hand, so a fresh export can replace them. Hand-made changes go in
    `src/Ext/Data1_0/Tune/`, one file per 1.0 skill issue, run in a fixed order after the export
    (`Tune/README.md`).
  - When upstream merges its own 1.0 export (its pull request #2725 is the one in progress), take the folder and
    its hooks out, and move what `Tune/` still needs into `src/Ext/Fixes/` or upstream.
  - Spec: `spec/System/TestSlopData1_0_spec.lua`. It puts every 1.0 gem in a build and calculates it, and takes
    about two and a half minutes.
  - **#59: the Shadow's dagger skills** (`Tune/Daggers.lua`). The stats the export left unmapped: both weapons
    hitting while dual wielding, the extra Poison while dual wielding, Necrotic Poison's unlimited stacks, Ethereal
    Knives' 35% more projectiles, Blade of Night's Ambush, Pestilent Volley's wider explosion in a Poisoned target,
    Cobra Lash's chains and Whirling Blades' extra knives when Ambushing, Whispers of the Damned's chaos damage for
    Empowered attacks and Jagged Edge's damage per shard. It also sets Poison's base duration to 1.0's 4 seconds,
    until the 1.0 data brings the game's constants. Spec: `spec/System/TestSlopData1_0_Daggers_spec.lua`. It also
    checks the owner's test build, an Assassin with poison daggers
    (`spec/System/fixtures/Slop1_0/assassin_poison_daggers.xml`).

## Fork fixes

Fixes to PoB's calculations and data that upstream hasn't made (`src/Ext/Fixes/`, AGENTS.md rule 2). Upstream
files call them through `src/Ext/Fixes/Fixes.lua`, one line per place, marked `-- Path of Slop #<issue>`. Each
fix comes out when a nightly merge brings upstream's own fix for the same thing.

- **#68: the game's passive ids on the 1.0 tree** (`PassiveIds.lua`). PoB's 1.0 tree gives every passive its
  name where the game's id belongs ("Shock Chance" instead of `lightning42`). So PoB's export to the game's
  build planner wrote names the game can't find. The fix puts the game's ids on the tree's nodes as the tree
  loads, from `PassiveIds_1_0.lua`. That table comes from the game's own `PassiveSkills` table (game version
  1.0.0), made by `app/gameart/examples/passive_ids.rs`; its header says how to make it again. Take the fix out
  when upstream's `src/TreeData/1_0/tree.lua` has the game's ids; the top of `PassiveIds.lua` says how. Spec:
  `spec/System/TestSlopFix68_spec.lua`.
- **#59: Configuration options for the 1.0 dagger skills** (`Daggers1_0.lua`). The Darkness an Ambush expends
  (2% more damage each; it counts with #66's "Is the Attack Ambushing?"), the number of Jagged Edge shards (the
  maximum when left empty), and "Is the enemy Engulfed in Darkness?" (it is Blinded). Each shows for the skills
  it is for, next to the PoB option it belongs with. `src/Modules/ConfigOptions.lua` calls them through
  `Fixes.ConfigOptions`. They come out with `src/Ext/Data1_0/`. Spec:
  `spec/System/TestSlopData1_0_Daggers_spec.lua`.

## Running the tests locally

With Docker running, from Git Bash at the repo root:

```
MSYS_NO_PATHCONV=1 docker run --rm -v "$(pwd -W):/workdir" -w /workdir \
  ghcr.io/pathofbuildingcommunity/pathofbuilding-tests:latest busted --lua=luajit ../spec/System/TestLiveSyncDiff_spec.lua
```

Leave out the spec path to run the whole suite (slow), or loop over `spec/System/*_spec.lua` the way
`.github/workflows/fork-tests.yml` does.

## Keeping merges painless

- Put new features in new files and folders (for example `src/Ext/`); upstream never touches them.
- Keep edits to upstream files to small hooks, and don't reformat upstream code.
- Leave `manifest.xml` alone: running from a clone is dev mode and never self-updates,
  so the manifest only matters for installers.

## CI

- `fork-tests.yml`: all Lua specs (upstream's and the fork's), on pushes and pull requests to `main`.
- `slop-app.yml`: the window on Windows and Ubuntu 24.04 (type check, bundle, `cargo test --release`) and `cargo deny check
  licenses` against `app/deny.toml`, when `app/` or `src/Ext/` changes.
- Upstream's own workflows are switched off in this repository, except "Run Tests" and "Spell Checker", which
  only run when the nightly sync updates `dev`.

## Releases

Push a tag `slop-vX.Y.Z` (never `vX.Y.Z`: those are upstream's). `slop-release.yml` builds the program twice and
puts each build in a folder with `src/`, `runtime/lua/` (PoB's pure-Lua modules; LuaJIT and lua-utf8 are inside
the program), `manifest.xml`, `LICENSE.md`, `THIRD-PARTY-NOTICES.txt` (from `app/tools/notices.py`, for that
build's own target) and `GPL-3.0.txt`:

- Windows: `path-of-slop.exe`, zipped as `PathOfSlop-<version>-win64.zip`.
- Linux (Ubuntu 24.04, x86_64): `path-of-slop`, packed as `PathOfSlop-<version>-linux-x86_64.tar.gz`. It needs the
  system's WebKitGTK 4.1: `sudo apt install libwebkit2gtk-4.1-0`.

Both go into one draft release. It becomes public when the draft is published. Run the workflow by hand to get the
archives as workflow artifacts instead.

Only the new window is in the archives. PoB's classic window with LiveSync runs from a clone: LiveSync logs in with
PoB's own OAuth client id (`pob`), which shouldn't be handed out in builds.

## Licences

The source is MIT, like upstream. `oozextract` (used in `app/gameart/src/oodle.rs`) is labelled MIT but is a
port of `ooz`, which is GPL-3.0-or-later, so built copies of `path-of-slop.exe` are distributed under the
GPL-3.0-or-later, with the licence text and the source link in every release. Replacing the decoder would make
builds MIT again: it is one function and one line in `app/gameart/Cargo.toml`.
