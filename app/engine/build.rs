//! Builds LuaJIT 2.1 (the `luajit-src` crate carries its source) and the `lua-utf8` module (vendor/luautf8)
//! and links both into the program, so the engines need no LuaJIT or luautf8 on the PC.

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-changed=vendor/luautf8");

    let artifacts = luajit_src::Build::new().build();
    artifacts.print_cargo_metadata();
    // LuaJIT is a static library, so its system libraries come after it
    if cfg!(target_family = "unix") {
        println!("cargo:rustc-link-lib=m");
        println!("cargo:rustc-link-lib=dl");
    }

    let mut utf8 = cc::Build::new();
    utf8.file("vendor/luautf8/lutf8lib.c").include("vendor/luautf8").warnings(false).opt_level(2);
    utf8.include(artifacts.include_dir());
    utf8.compile("lua_utf8");
}
