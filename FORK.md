# This fork

Personal fork of [PathOfBuildingCommunity/PathOfBuilding-PoE2](https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2).

## Branches

- `main`: the working branch, upstream plus this fork's changes. Default branch.
- `dev`: an exact mirror of upstream `dev`. Never commit to it.

## Staying in sync

`.github/workflows/fork-sync.yml` runs nightly (or by hand from the Actions tab):

1. Mirrors upstream `dev` into `dev`.
2. Merges it into a `sync/upstream` branch and runs the tests.
3. If they pass, fast-forwards `main`. If the merge conflicts or the tests fail,
   `main` is left alone and an issue titled "Upstream sync needs attention" is opened.

Manual sync:

```
git fetch upstream
git checkout main
git merge upstream/dev
git push origin main
```

Local remotes: `origin` is this fork, `upstream` is the community repo (fetch only).

## Fork features

- **Live character sync and build history** (`src/Ext/LiveSync/`). Link a build to a PoE2 character in the
  build's **Live** tab. PoB then polls the character and records a snapshot whenever it changes, with a summary,
  stat deltas, diffs between snapshots and "branch from here". Snapshots are stored in
  `<user data>/LiveSync/characters/`. Design and hook list: `src/Ext/LiveSync/DESIGN.md`.
  Specs: `spec/System/TestLiveSync*_spec.lua`.
- **Engine pool: node power on every core** (`src/Ext/Engine/`, `app/engine/`). Runs one copy of PoB per CPU
  core, each working out a share of the passive tree, with upstream's calculation code unchanged. About 5 times
  faster than PoB's own node power on an 8-core PC. It comes as a command-line program, `pob-engine`, and is
  what the new window below runs on; PoB's own window doesn't use it. Usage, design and measurements:
  `app/README.md`. Specs: `spec/System/TestEngineNodePower_spec.lua`, and `cargo test --release` in `app/`.
- **A new window** (`app/src/`, `app/src-tauri/`, `app/gameart/`). A separate program, `pob-app`, built with
  Tauri. One window for the build, made of seven panes (PoB's stats, gear, the passive tree, skills, the best
  next nodes, calcs and configuration) laid out side by side to fit the window's width. Panes can be dragged
  into other boxes, share a box as tabs, float, or pop out into windows of their own, and the arrangement is
  saved. The tree is drawn with the game's artwork, with the build's ascendancy in the middle circle. Node
  power (a mark on every node for what it would add, and the best next nodes) is off until asked for with the
  Power button or the `P` key. Gear is shown as the game's inventory, and skills as rows in the style of the
  game's Skills panel, with a gem picker in the shape of the game's Gemcutting window that shows what each gem
  would change in its socket. Item art, skill and gem icons, the game's interface frames and its fonts are read
  at run time from your own Path of Exile 2 install (the Steam version; `POE2_PATH` points at it by hand); none
  of it is in the repository, and without the game the panes show text. Tree edits, gem edits and
  configuration changes share one undo history, and the main skill can be changed. How to run it, and what it
  can't do yet: `app/README.md`.
  Specs: `spec/System/TestEngineTree_spec.lua`, `spec/System/TestEngineSheet_spec.lua`,
  `spec/System/TestEngineGameArt_spec.lua`, `spec/System/TestEngineGems_spec.lua`, and
  `cargo test --release` in `app/`.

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
