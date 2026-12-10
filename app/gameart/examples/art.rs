//! Tries the game-art crate on this PC's install, with timings.
//!
//!   cargo run --release -p pob-gameart --example art -- locate
//!   ... --example art -- picture <game path> <out.png> [--raw]   one picture, made twice: from the game, then from the cache
//!   ... --example art -- tables <out folder> <name>...           data tables, such as baseitemtypes
//!   ... --example art -- resolve <file of paths>                  looks many paths up in one pass over the index
//!   ... --example art -- pictures <file of paths> <out folder>    every picture in the list, as PNG
//! All take [--cache <folder>] (default: a folder in the system's temporary folder) and [--fresh] (empty it first).

use pob_gameart::{find_install, hash_path, Library};
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::time::Instant;

fn ms(since: Instant) -> String {
    format!("{:.1} ms", since.elapsed().as_secs_f64() * 1000.0)
}

fn lines(path: &str) -> Result<Vec<String>, String> {
    let text = std::fs::read_to_string(path).map_err(|e| format!("{path}: {e}"))?;
    Ok(text.lines().map(str::trim).filter(|line| !line.is_empty()).map(str::to_string).collect())
}

fn run(args: &[String]) -> Result<(), String> {
    let mut words: Vec<&str> = Vec::new();
    let mut cache = std::env::temp_dir().join("pob-gameart-example");
    let mut fresh = false;
    let mut raw = false;
    let mut rest = args.iter();
    while let Some(arg) = rest.next() {
        match arg.as_str() {
            "--cache" => cache = PathBuf::from(rest.next().ok_or("--cache needs a folder")?),
            "--fresh" => fresh = true,
            "--raw" => raw = true,
            word => words.push(word),
        }
    }
    let Some((&command, words)) = words.split_first() else {
        return Err("usage: art locate | picture <path> <out.png> [--raw] | tables <out> <name>... | resolve <file> | pictures <file> <out> [--cache <folder>] [--fresh]".into());
    };
    if fresh {
        let _ = std::fs::remove_dir_all(&cache);
    }

    let start = Instant::now();
    let install = find_install().map_err(|e| e.to_string())?;
    println!("install: {} (found by {}) in {}", install.dir.display(), install.found_by, ms(start));
    let start = Instant::now();
    let library = Library::open(&install.dir, &cache).map_err(|e| e.to_string())?;
    println!("version key {}, cache {}, {} paths known; opened in {}", library.key(), library.folder().display(), library.known(), ms(start));

    match command {
        "locate" => {}
        "picture" => {
            let [path, out] = words else { return Err("picture <game path> <out.png>".into()) };
            let start = Instant::now();
            let found = library.resolve(&[path]).map_err(|e| e.to_string())?;
            println!("looked up in {} (found: {})", ms(start), found == [true]);
            let start = Instant::now();
            let bytes = library.read(path).map_err(|e| e.to_string())?.ok_or("the game hasn't that file")?;
            println!("read {} bytes out of its bundle in {}", bytes.len(), ms(start));
            if raw {
                let start = Instant::now();
                let picture = library.picture(path).map_err(|e| e.to_string())?.ok_or("not found")?;
                println!("decoded {} x {} in {} (put together as the window gets it)", picture.width, picture.height, ms(start));
                std::fs::write(out, picture.png().map_err(|e| e.to_string())?).map_err(|e| format!("{out}: {e}"))?;
                std::fs::write(format!("{out}.dds"), &bytes).map_err(|e| format!("{out}: {e}"))?;
                return Ok(());
            }
            let start = Instant::now();
            let png = library.picture_png(path).map_err(|e| e.to_string())?.ok_or("not found")?;
            println!("first picture: {} bytes of PNG in {} (bundle read, DDS decoded, PNG made and cached)", png.len(), ms(start));
            let start = Instant::now();
            let again = library.picture_png(path).map_err(|e| e.to_string())?.ok_or("not found")?;
            println!("the same picture again, from the cache: {} bytes in {}", again.len(), ms(start));
            std::fs::write(out, &png).map_err(|e| format!("{out}: {e}"))?;
            println!("hash {:016x}; written to {out}", hash_path(path));
        }
        "tables" => {
            let [out, names @ ..] = words else { return Err("tables <out folder> <name>...".into()) };
            let start = Instant::now();
            let tables = library.extract_tables(names).map_err(|e| e.to_string())?;
            println!("tables extracted to {} in {}; missing: {:?}", tables.dir.display(), ms(start), tables.missing);
            std::fs::create_dir_all(out).map_err(|e| format!("{out}: {e}"))?;
            for name in names.iter().filter(|name| !tables.missing.iter().any(|missing| missing == *name)) {
                let file = tables.dir.join(format!("{name}.datc64"));
                let bytes = std::fs::read(&file).map_err(|e| format!("{}: {e}", file.display()))?;
                let rows = bytes.get(..4).map(|b| u32::from_le_bytes([b[0], b[1], b[2], b[3]])).unwrap_or(0);
                println!("  {name}: {} bytes, {rows} rows", bytes.len());
                std::fs::write(Path::new(out).join(format!("{name}.datc64")), &bytes).map_err(|e| format!("{out}: {e}"))?;
            }
        }
        "resolve" => {
            let [file] = words else { return Err("resolve <file of paths>".into()) };
            let paths = lines(file)?;
            let start = Instant::now();
            let found = library.resolve(&paths).map_err(|e| e.to_string())?;
            println!("{} paths looked up in {} ({} passes over the index): the game has {}", paths.len(), ms(start), library.passes(), found.iter().filter(|has| **has).count());
            for (path, _) in paths.iter().zip(&found).filter(|(_, has)| !**has).take(12) {
                println!("  not in the game: {path}");
            }
            let start = Instant::now();
            let again = library.resolve(&paths).map_err(|e| e.to_string())?;
            println!("again, already known: {} in {} ({} passes in all)", again.iter().filter(|has| **has).count(), ms(start), library.passes());
            if let Some(seconds) = std::env::var("ART_HOLD").ok().and_then(|text| text.parse::<u64>().ok()) {
                println!("holding for {seconds} s");
                std::thread::sleep(std::time::Duration::from_secs(seconds));
            }
        }
        "pictures" => {
            let [file, out] = words else { return Err("pictures <file of paths> <out folder>".into()) };
            let paths = lines(file)?;
            std::fs::create_dir_all(out).map_err(|e| format!("{out}: {e}"))?;
            let start = Instant::now();
            library.resolve(&paths).map_err(|e| e.to_string())?;
            println!("{} paths looked up in {}", paths.len(), ms(start));
            let start = Instant::now();
            let (mut made, mut absent, mut failed) = (0, 0, 0);
            for path in &paths {
                match library.picture(path) {
                    Ok(Some(picture)) => {
                        made += 1;
                        let name = path.rsplit('/').next().unwrap_or(path).replace(".dds", ".png");
                        println!("  {path}: {} x {}", picture.width, picture.height);
                        let png = picture.png().map_err(|e| e.to_string())?;
                        std::fs::write(Path::new(out).join(name), png).map_err(|e| format!("{out}: {e}"))?;
                    }
                    Ok(None) => {
                        absent += 1;
                        println!("  {path}: not in the game");
                    }
                    Err(error) => {
                        failed += 1;
                        println!("  {path}: {error}");
                    }
                }
            }
            println!("{made} pictures made, {absent} not in the game, {failed} failed, in {}", ms(start));
        }
        other => return Err(format!("unknown command '{other}'")),
    }
    Ok(())
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match run(&args) {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("art: {error}");
            ExitCode::FAILURE
        }
    }
}
