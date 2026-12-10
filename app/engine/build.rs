//! Builds LuaJIT 2.1 (vendor/luajit-2.1, the commit PoB's own lua51.dll is built from) and the `lua-utf8` module
//! (vendor/luautf8) and links both into the program, so the engines need no LuaJIT or luautf8 on the PC.
//!
//! LuaJIT is built the way the `luajit-src` crate does it: `make` on Linux and macOS, `msvcbuild.bat` with
//! MSVC. The source is copied to the build folder first, because LuaJIT's build writes next to it.

use std::path::{Path, PathBuf};
use std::process::Command;
use std::{env, fs};

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-changed=vendor");

    let out = PathBuf::from(env::var_os("OUT_DIR").expect("OUT_DIR"));
    let target = env::var("TARGET").expect("TARGET");
    let build = out.join("luajit-build");
    if build.exists() {
        fs::remove_dir_all(&build).expect("can't clean the LuaJIT build folder");
    }
    copy_dir(Path::new("vendor/luajit-2.1"), &build);
    let src = build.join("src");

    let library = if target.contains("msvc") {
        build_msvc(&src, &target);
        "lua51"
    } else {
        build_unix(&src, &target);
        "luajit"
    };
    println!("cargo:rustc-link-search=native={}", src.display());
    println!("cargo:rustc-link-lib=static={library}");
    // LuaJIT is a static library, so its system libraries come after it
    if cfg!(target_family = "unix") {
        println!("cargo:rustc-link-lib=m");
        println!("cargo:rustc-link-lib=dl");
    }

    cc::Build::new().file("vendor/luautf8/lutf8lib.c").include("vendor/luautf8").include(&src).warnings(false).opt_level(2).compile("lua_utf8");
}

fn build_unix(src: &Path, target: &str) {
    let compiler = cc::Build::new().warnings(false).get_compiler();
    let command = format!("{} {}", compiler.path().display(), compiler.cflags_env().to_string_lossy());
    let bsd = target.contains("freebsd") || target.contains("dragonfly");
    let mut make = Command::new(if bsd { "gmake" } else { "make" });
    make.current_dir(src).arg("-e");
    make.env("STATIC_CC", &command).env("TARGET_LD", &command).env("BUILDMODE", "static").env("XCFLAGS", "-fPIC");
    if target.contains("linux") {
        make.env("TARGET_SYS", "Linux");
    } else if target.contains("apple") && env::var_os("MACOSX_DEPLOYMENT_TARGET").is_none() {
        make.env("MACOSX_DEPLOYMENT_TARGET", if target.starts_with("aarch64") { "11.0" } else { "10.14" });
    }
    run(&mut make, &src.join("libluajit.a"));
}

fn build_msvc(src: &Path, target: &str) {
    let mut bat = Command::new(src.join("msvcbuild.bat"));
    bat.current_dir(src).arg("static");
    let cl = cc::windows_registry::find_tool(target, "cl.exe").expect("can't find the MSVC compiler (cl.exe)");
    for (key, value) in cl.get_envs() {
        bat.env(key, value);
    }
    // With this set, cmd won't run the minilua that msvcbuild.bat has just built, and the batch file still exits with 0
    bat.env_remove("NoDefaultCurrentDirectoryInExePath");
    run(&mut bat, &src.join("lua51.lib"));
}

/// Runs the command and stops the build, showing the command's output, if it fails or doesn't leave the library
/// behind (msvcbuild.bat prints "Build FAILED" and still exits with 0).
fn run(command: &mut Command, library: &Path) {
    let output = command.output().unwrap_or_else(|e| panic!("can't run {command:?}: {e}"));
    if output.status.success() && library.exists() {
        print!("{}", String::from_utf8_lossy(&output.stdout));
        eprint!("{}", String::from_utf8_lossy(&output.stderr));
        return;
    }
    panic!(
        "building LuaJIT failed: {command:?} ended with {} and {} was {}.\n--- stdout ---\n{}\n--- stderr ---\n{}",
        output.status,
        library.display(),
        if library.exists() { "built" } else { "not built" },
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
}

fn copy_dir(from: &Path, to: &Path) {
    fs::create_dir_all(to).expect("can't create a folder");
    for entry in fs::read_dir(from).expect("can't read the vendored LuaJIT") {
        let entry = entry.expect("can't read the vendored LuaJIT");
        let target = to.join(entry.file_name());
        if entry.file_type().expect("file type").is_dir() {
            copy_dir(&entry.path(), &target);
        } else {
            fs::copy(entry.path(), &target).expect("can't copy a LuaJIT file");
        }
    }
}
