# Instructions for coding agents

This repository is Path of Slop: a fork of Path of Building 2 (PoB) with a new window in `app/`. Most of the
repository is PoB itself and is merged from upstream every night. Read this file before changing anything;
[.github/CONTRIBUTING.md](.github/CONTRIBUTING.md) has the same rules in more detail for people.

## Your job

- Work on **one issue**, the one you were given. Things worth doing that aren't in it go into a new issue
  (the Task template), not into this change.
- Branch from `main`. Open a **draft** pull request whose description starts with `Closes #<issue>` and
  follows the pull request template. Your human marks it ready after checking it.
- Never push to `main` or `dev`, never merge, never force-push someone else's branch.
- Never touch `dev`: it mirrors upstream exactly.

## Where things live

| Path | What | Language |
|---|---|---|
| `app/src/` | The window: panes (`panels/`), the tree renderer (`tree/`), the gem picker, the look (`look/`) | TypeScript, React, dockview |
| `app/src-tauri/` | The program: commands (`main.rs`), engine session, builds, pop-outs, serving game art | Rust, Tauri 2 |
| `app/engine/` | Runs PoB's Lua engine in several processes and splits work between them | Rust |
| `app/gameart/` | Reads pictures, fonts and data tables from the player's Path of Exile 2 install | Rust |
| `src/Ext/Engine/` | The requests the engines answer; the list is at the top of `Engine.lua` | Lua |
| `src/Ext/LiveSync/` | Live character sync and build history in PoB's classic window; design in `DESIGN.md` | Lua |
| `spec/System/TestEngine*_spec.lua`, `TestLiveSync*_spec.lua` | Specs for the two folders above | Lua, busted |
| everything else | Path of Building as upstream has it | Lua |

How the window works, and what it can't do yet: `app/README.md`. The fork's features: `FORK.md`.

## Rules

1. **New code goes in new files** in the folders above. Upstream files get small hooks at most (a line or two
   calling into `src/Ext/`). Don't reformat, rename or reorganise upstream code: it breaks the nightly merge.
2. **Calculation and data bugs are fixed upstream**, not here. If your issue turns out to be one, stop and say
   so in the pull request.
3. **Never commit files from the game** (pictures, fonts, data tables). The window reads them from the player's
   install at run time.
4. **Don't edit `manifest.xml`.**
5. **Dependencies:** permissive licences only (MIT, Apache-2.0, BSD, ISC, Zlib and the others in
   `app/deny.toml`). CI fails on anything else. No GPL, LGPL or AGPL code. Don't copy code from closed-source
   tools.
6. **The look comes from the game.** When there's a choice of how something should look, copy the game's own
   screen for it (its inventory, Skills panel, Gemcutting window). No generic dashboard styling. The tree is
   drawn as PoB draws it: don't add labels, markers or other things PoB doesn't show unless the issue asks.
7. **Light on the PC.** People run this next to the game. Nothing may use CPU or GPU while the window is idle;
   heavy work runs only when asked for.
8. **Keep the docs true.** When behaviour changes, update `app/README.md` (window, engines, game art) or
   `FORK.md` (fork features) in the same pull request. Plain English, short sentences.

## Commands

Windows, where the window is developed and used. CI also builds and tests it on Linux and on macOS (Apple
silicon). Needs Node.js LTS and Rust (stable; MSVC on Windows, the Xcode Command Line Tools on a Mac). From `app/`:

```
npm install
npm run app                       # the window, in development: reloads on TypeScript changes, restarts on Rust ones
npm run build                     # type check (tsc) and bundle: what CI runs
cargo test --release --workspace  # Rust tests: what CI runs
```

Lua specs, with Docker running, from Git Bash at the repository root (CI runs all of them):

```
MSYS_NO_PATHCONV=1 docker run --rm -v "$(pwd -W):/workdir" -w /workdir \
  ghcr.io/pathofbuildingcommunity/pathofbuilding-tests:latest busted --lua=luajit ../spec/System/TestEngineGems_spec.lua
```

Environment: `POE2_PATH` points at the game if it isn't found in Steam; `POB_ENGINES=4` limits the engines (the
default is one per physical core; on a Mac, one per performance core).
Without the game, the game-art tests pass without doing anything and the window shows text.

## Checking the window

The window has no automated tests, so look at it. Start it with a debugging port and drive it over the
Chrome DevTools Protocol (screenshots, clicks, `Runtime.evaluate`):

```
WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS="--remote-debugging-port=9223" npx tauri dev --release
```

That is Windows' WebView2. A Mac's WebKit has no DevTools protocol: there, Safari's Develop menu opens the Web
Inspector on the window of `npm run app`.

- In development `window.tree` is the tree renderer, for finding nodes and their positions.
- A window size set with `Emulation.setDeviceMetricsOverride` lasts only while that DevTools connection is
  open, so resize, act and take the screenshot in one connection.
- Check wide layouts too (for example 5120 px wide): people run it full screen on ultrawide monitors.
- Saving a Rust file restarts the window, and the connection with it.

Put the screenshots in the pull request.

## Commits and pull requests

- Commit messages: one plain sentence saying what the change does, e.g. "Show the gem's level in the picker",
  with detail below when it helps.
- The pull request says what changed, why, and how it was checked (tests run, what was clicked through), with
  screenshots for anything visible.
