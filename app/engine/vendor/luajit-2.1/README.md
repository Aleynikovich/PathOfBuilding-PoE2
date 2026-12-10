LuaJIT 2.1 at commit 2460b3ff93a1c955de3d62cfc825de7d68dc272e (2026-07-20, version 2.1.1784580905), from
https://github.com/LuaJIT/LuaJIT: the same commit PoB's own `runtime/lua51.dll` is built from. Only `src/`,
`dynasm/` and `COPYRIGHT` are kept; `.relver` holds the commit's timestamp, which LuaJIT's build reads in place of git.
`../../build.rs` compiles it. The folder is not called `luajit` because the repository's root .gitignore ignores that name.
