//! The game's own pictures in the window: item art, gem art and skill icons, read from the player's Path of Exile 2
//! install by app/gameart and served as PNG at `gameart://localhost/<key>/<art path>` (on Windows
//! `http://gameart.localhost/...`), in every window of the app, pop-outs included. The game's fonts are served at
//! the same address, as they are.
//!
//! Which picture belongs to an item comes from the game's own tables, read with upstream's code: the engine names
//! the tables it needs (`gameart.tables`), they are extracted from the game, and engine 0 reads them
//! (`gameart.map`). The answer is cached per game version and per state of PoB's data.

use pob_gameart::{find_install, write_whole, Library};
use serde::Serialize;
use serde_json::{json, Map, Value};
use std::hash::{Hash, Hasher};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use tauri::http::header::{HeaderValue, ACCESS_CONTROL_ALLOW_ORIGIN, CACHE_CONTROL, CONTENT_TYPE};
use tauri::http::{Method, Request, Response, StatusCode};
use tauri::{Manager, Runtime, UriSchemeContext, UriSchemeResponder};

/// The URI scheme the pictures are served on.
pub const SCHEME: &str = "gameart";
/// Bumped when the cached map changes shape, so that old ones are made again. 2: the gem maps.
const MAP_FORMAT: u32 = 2;
/// The game's longest art path is under 100 characters.
const LONGEST_PATH: usize = 300;
/// A cached map is a few hundred KB.
const LARGEST_MAP: u64 = 64 * 1024 * 1024;

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// What the window gets from `game_art`.
#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Answer {
    /// Pictures can be loaded: `key` is set.
    pub available: bool,
    /// Why there are no pictures, or why the maps are empty when there are.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reason: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub key: Option<String>,
    /// base id -> [width in cells, height in cells, art path]
    pub bases: Value,
    /// unique name -> [art path, ...]
    pub uniques: Value,
    /// rune or soul core name -> base id
    pub runes: Value,
    /// The tabs of the game's Gemcutting window in its order, as { id, name, icon, background }: the pictures named
    /// as the game's data names them (see `interface_art`), "" for none
    pub tabs: Value,
    /// gem base id -> the tabs it is on, as indexes into `tabs`
    pub gem_tabs: Value,
    /// support gem base id -> its icon in a support socket, an art path
    pub supports: Value,
}

impl Answer {
    /// Pictures load when there is a `key`.
    fn new(key: Option<&str>, reason: Option<String>, maps: Maps) -> Answer {
        Answer {
            available: key.is_some(),
            reason,
            key: key.map(str::to_string),
            bases: Value::Object(maps.bases),
            uniques: Value::Object(maps.uniques),
            runes: Value::Object(maps.runes),
            tabs: Value::Array(maps.tabs),
            gem_tabs: Value::Object(maps.gem_tabs),
            supports: Value::Object(maps.supports),
        }
    }

    fn without_pictures(reason: String) -> Answer {
        Answer::new(None, Some(reason), Maps::default())
    }

    fn without_maps(key: &str, reason: String) -> Answer {
        Answer::new(Some(key), Some(reason), Maps::default())
    }
}

/// Why the engines couldn't answer.
#[derive(Debug, Clone, PartialEq)]
pub enum EngineError {
    /// They are still starting: ask again once they are ready.
    Starting,
    Failed(String),
}

impl EngineError {
    /// Why the engines can't be asked, from their status ("starting", "ready" or "failed", with the reason it
    /// failed); None when they can.
    pub fn of_status(state: &str, error: Option<&str>) -> Option<EngineError> {
        match state {
            "starting" => Some(EngineError::Starting),
            "failed" => Some(EngineError::Failed(format!("the engines failed to start: {}", error.unwrap_or("no reason given")))),
            _ => None,
        }
    }
}

/// Whether text is one of the game's art paths: below `Art/`, a `.dds` file, made of the characters its paths
/// use (letters, digits, `_ - . ' `, spaces), with no empty, `.` or `..` part. Case doesn't matter.
pub fn art_path(path: &str) -> bool {
    let lower = path.to_ascii_lowercase();
    path.len() <= LONGEST_PATH
        && lower.starts_with("art/")
        && lower.ends_with(".dds")
        && path.split('/').all(|part| !part.is_empty() && part != "." && part != "..")
        && path.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '/' | '_' | '-' | '.' | '\'' | ' ' | '(' | ')' | '+'))
}

/// The art path of one of the game's interface pictures, from the name the game's data gives it, as the window's
/// `uiArtPath` (src/api.ts) makes it: "Art/2DArt/UIImages/InGame/Common/Separator" is the file
/// "Art/Textures/Interface/2D/2DArt/UIImages/InGame/Common/Separator.dds". None for a name that gives no art path.
fn interface_art(name: &str) -> Option<String> {
    let bare = if name.to_ascii_lowercase().ends_with(".dds") { &name[..name.len() - 4] } else { name };
    let rest = bare.get(..4).filter(|start| start.eq_ignore_ascii_case("art/")).and(bare.get(4..)).filter(|rest| !rest.is_empty() && !rest.ends_with('/'))?;
    let path = format!("Art/Textures/Interface/2D/{rest}.dds");
    art_path(&path).then_some(path)
}

/// Whether text is one of the game's fonts: a `.ttf` file straight in `Art/2DArt/Fonts/`. Case doesn't matter.
pub fn font_path(path: &str) -> bool {
    let lower = path.to_ascii_lowercase();
    let name = lower.strip_prefix("art/2dart/fonts/").and_then(|file| file.strip_suffix(".ttf"));
    name.is_some_and(|name| !name.is_empty() && name.len() <= 64 && name.bytes().all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_')))
}

/// The maps the engine made, checked: entries that don't have the expected shape are left out and counted.
#[derive(Debug, Default, PartialEq)]
struct Maps {
    bases: Map<String, Value>,
    uniques: Map<String, Value>,
    runes: Map<String, Value>,
    /// Skill icons, if the engine names them: only so that they are looked up in the same pass as the rest. The
    /// window has them from the gems (Gem.icon) and doesn't get this list.
    icons: Vec<String>,
    /// The gem maps (see `Answer`), which a map may lack
    tabs: Vec<Value>,
    gem_tabs: Map<String, Value>,
    supports: Map<String, Value>,
    dropped: usize,
}

fn empty_map() -> &'static Map<String, Value> {
    static EMPTY: OnceLock<Map<String, Value>> = OnceLock::new();
    EMPTY.get_or_init(Map::new)
}

/// A table of the engine's answer: an object, or an empty list where Lua had an empty table.
fn entries(value: &Value) -> Option<&Map<String, Value>> {
    match value {
        Value::Object(map) => Some(map),
        Value::Array(list) if list.is_empty() => Some(empty_map()),
        _ => None,
    }
}

/// A table of the engine's answer that it may leave out: missing is empty.
fn optional_entries(value: &Value) -> Option<&Map<String, Value>> {
    if value.is_null() {
        Some(empty_map())
    } else {
        entries(value)
    }
}

/// A list of the engine's answer that it may leave out: missing is empty, and so is {} where Lua had an empty table.
fn optional_items(value: &Value) -> Option<&[Value]> {
    match value {
        Value::Array(list) => Some(list),
        Value::Null => Some(&[]),
        Value::Object(map) if map.is_empty() => Some(&[]),
        _ => None,
    }
}

/// The Gemcutting window's tabs, checked; None when one of them isn't a tab, as gemTabs counts on their places. A
/// picture that gives no art path is left out ("") and counted in `dropped`.
fn check_tabs(tabs: &[Value], dropped: &mut usize) -> Option<Vec<Value>> {
    let mut checked = Vec::with_capacity(tabs.len());
    for tab in tabs {
        let text = |field: &str| tab.get(field).and_then(Value::as_str);
        let (Some(id), Some(name), Some(icon), Some(background)) = (text("id"), text("name"), text("icon"), text("background")) else {
            return None;
        };
        let mut picture = |art: &str| {
            if art.is_empty() || interface_art(art).is_some() {
                art.to_string()
            } else {
                *dropped += 1;
                String::new()
            }
        };
        let (icon, background) = (picture(icon), picture(background));
        checked.push(json!({ "id": id, "name": name, "icon": icon, "background": background }));
    }
    Some(checked)
}

impl Maps {
    fn check(map: &Value) -> Result<Maps, String> {
        let (Some(bases), Some(uniques), Some(runes)) = (entries(&map["bases"]), entries(&map["uniques"]), entries(&map["runes"])) else {
            return Err("the engine's art map has no bases, uniques and runes".to_string());
        };
        let mut maps = Maps::default();
        for (id, entry) in bases {
            let cells = |value: &Value| value.as_u64().filter(|cells| (1..=8).contains(cells));
            match entry.as_array().map(Vec::as_slice) {
                Some([w, h, Value::String(art)]) if cells(w).is_some() && cells(h).is_some() && art_path(art) => {
                    maps.bases.insert(id.clone(), json!([cells(w), cells(h), art]));
                }
                _ => maps.dropped += 1,
            }
        }
        for (name, entry) in uniques {
            let arts: Vec<&str> = match entry {
                Value::String(art) => vec![art.as_str()],
                Value::Array(arts) => arts.iter().filter_map(Value::as_str).collect(),
                _ => Vec::new(),
            };
            let good: Vec<&str> = arts.into_iter().filter(|art| art_path(art)).collect();
            if good.is_empty() {
                maps.dropped += 1;
            } else {
                maps.uniques.insert(name.clone(), json!(good));
            }
        }
        for (name, entry) in runes {
            match entry.as_str() {
                Some(base) if !base.is_empty() => {
                    maps.runes.insert(name.clone(), json!(base));
                }
                _ => maps.dropped += 1,
            }
        }
        // The icons only save passes over the index, so a wrong list is left out like any other entry
        let icons = optional_items(&map["icons"]).unwrap_or_else(|| {
            maps.dropped += 1;
            &[]
        });
        for icon in icons {
            match icon.as_str() {
                Some(art) if art_path(art) => maps.icons.push(art.to_string()),
                _ => maps.dropped += 1,
            }
        }
        // The gem maps. gemTabs points into the tabs by place: tabs that aren't a list of tabs cost gemTabs too.
        match optional_items(&map["tabs"]).and_then(|tabs| check_tabs(tabs, &mut maps.dropped)) {
            Some(tabs) => maps.tabs = tabs,
            None => maps.dropped += 1,
        }
        let places = maps.tabs.len() as u64;
        match optional_entries(&map["gemTabs"]) {
            Some(gem_tabs) => {
                for (id, entry) in gem_tabs {
                    match entry.as_array() {
                        Some(list) if !list.is_empty() && list.iter().all(|place| place.as_u64().is_some_and(|place| place < places)) => {
                            maps.gem_tabs.insert(id.clone(), entry.clone());
                        }
                        _ => maps.dropped += 1,
                    }
                }
            }
            None => maps.dropped += 1,
        }
        match optional_entries(&map["supports"]) {
            Some(supports) => {
                for (id, entry) in supports {
                    match entry.as_str() {
                        Some(art) if art_path(art) => {
                            maps.supports.insert(id.clone(), json!(art));
                        }
                        _ => maps.dropped += 1,
                    }
                }
            }
            None => maps.dropped += 1,
        }
        Ok(maps)
    }

    /// Every picture the maps name, to look up in one pass.
    fn arts(&self) -> Vec<String> {
        let bases = self.bases.values().filter_map(|entry| entry.get(2)?.as_str());
        let uniques = self.uniques.values().filter_map(Value::as_array).flatten().filter_map(Value::as_str);
        let supports = self.supports.values().filter_map(Value::as_str);
        let mut arts: Vec<String> = bases.chain(uniques).chain(supports).chain(self.icons.iter().map(String::as_str)).map(str::to_string).collect();
        let pictures = self.tabs.iter().flat_map(|tab| [&tab["icon"], &tab["background"]]).filter_map(Value::as_str);
        arts.extend(pictures.filter_map(interface_art));
        arts.sort_unstable();
        arts.dedup();
        arts
    }

    fn to_json(&self) -> Value {
        json!({
            "bases": self.bases, "uniques": self.uniques, "runes": self.runes, "icons": self.icons,
            "tabs": self.tabs, "gemTabs": self.gem_tabs, "supports": self.supports,
        })
    }
}

/// Something that changes whenever PoB's data does (`src/Data`, `src/Export/spec.lua`, and the engine's Lua code
/// that reads the tables): the names, sizes and times of those files. Cheap: a few hundred file times.
fn pob_stamp(root: &Path) -> String {
    fn walk(dir: &Path, root: &Path, depth: usize, files: &mut Vec<(String, u64, u128)>) {
        let Ok(entries) = std::fs::read_dir(dir) else { return };
        for entry in entries.flatten() {
            let path = entry.path();
            let Ok(meta) = entry.metadata() else { continue };
            if meta.is_dir() {
                if depth < 8 && files.len() < 50_000 {
                    walk(&path, root, depth + 1, files);
                }
            } else {
                let modified = meta.modified().ok().and_then(|time| time.duration_since(std::time::UNIX_EPOCH).ok()).map_or(0, |since| since.as_nanos());
                let name = path.strip_prefix(root).unwrap_or(&path).to_string_lossy().into_owned();
                files.push((name, meta.len(), modified));
            }
        }
    }
    let mut files = Vec::new();
    let src = root.join("src");
    walk(&src.join("Data"), root, 0, &mut files);
    walk(&src.join("Ext").join("Engine"), root, 0, &mut files);
    if let Ok(meta) = std::fs::metadata(src.join("Export").join("spec.lua")) {
        let modified = meta.modified().ok().and_then(|time| time.duration_since(std::time::UNIX_EPOCH).ok()).map_or(0, |since| since.as_nanos());
        files.push(("spec.lua".to_string(), meta.len(), modified));
    }
    files.sort_unstable();
    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    (MAP_FORMAT, files).hash(&mut hasher);
    format!("{:016x}", hasher.finish())
}

/// The map cached for a stamp, checked again as it is read.
fn read_map(path: &Path) -> Option<Maps> {
    if std::fs::metadata(path).ok()?.len() > LARGEST_MAP {
        return None;
    }
    let value: Value = serde_json::from_slice(&std::fs::read(path).ok()?).ok()?;
    Maps::check(&value).ok()
}

/// The art for the window, shared by the `game_art` command and the URI scheme.
pub struct GameArt {
    cache_root: PathBuf,
    library: Mutex<Option<Arc<Library>>>,
    /// Held while a map is made: one at a time.
    making: Mutex<()>,
    /// The last answer, by version key and PoB stamp. A map that couldn't be made is remembered too: made again it
    /// would fail the same way, holding the engines while it does. A patch of the game or a new start tries again.
    answered: Mutex<Option<(String, String, Answer)>>,
    stamp: OnceLock<String>,
}

impl GameArt {
    pub fn new(cache_root: PathBuf) -> GameArt {
        GameArt { cache_root, library: Mutex::new(None), making: Mutex::new(()), answered: Mutex::new(None), stamp: OnceLock::new() }
    }

    /// The install, opened for its current version: opened again after the game was patched.
    fn library(&self) -> Result<Arc<Library>, String> {
        let mut open = lock(&self.library);
        if let Some(library) = open.as_ref().filter(|library| library.is_current()) {
            return Ok(library.clone());
        }
        *open = None;
        let install = find_install().map_err(|e| e.to_string())?;
        let library = Arc::new(Library::open(&install.dir, &self.cache_root).map_err(|e| format!("Path of Exile 2's files couldn't be read: {e}"))?);
        *open = Some(library.clone());
        Ok(library)
    }

    fn pob_stamp(&self, pob_root: Option<&Path>) -> String {
        match pob_root {
            Some(root) => self.stamp.get_or_init(|| pob_stamp(root)).clone(),
            None => "nopob".to_string(),
        }
    }

    /// The answer to `game_art`. `ask` sends a request to engine 0. Errs only while the engines are starting and
    /// nothing is cached yet: the window asks again once they are ready.
    pub fn answer(&self, pob_root: Option<&Path>, ask: &dyn Fn(&Value) -> Result<Value, EngineError>) -> Result<Answer, String> {
        let library = match self.library() {
            Ok(library) => library,
            Err(reason) => return Ok(Answer::without_pictures(reason)),
        };
        let key = library.key().to_string();
        let stamp = self.pob_stamp(pob_root);
        let remembered = || lock(&self.answered).as_ref().filter(|(k, s, _)| *k == key && *s == stamp).map(|(_, _, answer)| answer.clone());
        if let Some(answer) = remembered() {
            return Ok(answer);
        }
        let _making = lock(&self.making);
        // Another call may have made it while this one waited
        if let Some(answer) = remembered() {
            return Ok(answer);
        }
        let file = library.folder().join(format!("map-{stamp}.json"));
        let maps = match read_map(&file) {
            Some(maps) => maps,
            None => match make_maps(&library, ask) {
                Ok(maps) => {
                    let written = serde_json::to_vec(&maps.to_json()).map_err(|e| e.to_string()).and_then(|bytes| write_whole(&file, &bytes).map_err(|e| e.to_string()));
                    if let Err(error) = written {
                        eprintln!("path-of-slop: the art map couldn't be cached: {error}");
                    }
                    remove_other_maps(library.folder(), &file);
                    maps
                }
                Err(EngineError::Starting) => return Err("the engines are still starting".to_string()),
                Err(EngineError::Failed(reason)) => {
                    let answer = Answer::without_maps(&key, format!("the game's pictures of items couldn't be matched to PoB's items: {reason}"));
                    *lock(&self.answered) = Some((key, stamp, answer.clone()));
                    return Ok(answer);
                }
            },
        };
        // The pictures the window is about to ask for, found in the index in one pass, off this thread
        let arts = maps.arts();
        let looking = library.clone();
        let _ = std::thread::Builder::new().name("gameart-lookup".to_string()).spawn(move || {
            if let Err(error) = looking.resolve(&arts) {
                eprintln!("path-of-slop: the game's pictures couldn't be looked up: {error}");
            }
        });
        let answer = Answer::new(Some(&key), None, maps);
        *lock(&self.answered) = Some((key, stamp, answer.clone()));
        Ok(answer)
    }
}

/// Maps made for an older state of PoB's data.
fn remove_other_maps(folder: &Path, keep: &Path) {
    let Ok(entries) = std::fs::read_dir(folder) else { return };
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.starts_with("map-") && name.ends_with(".json") && entry.path() != keep {
            let _ = std::fs::remove_file(entry.path());
        }
    }
}

/// Asks the engine which tables it needs, extracts them from the game, and asks it for the map.
fn make_maps(library: &Library, ask: &dyn Fn(&Value) -> Result<Value, EngineError>) -> Result<Maps, EngineError> {
    let needed = ask(&json!({ "cmd": "gameart.tables" }))?;
    let names: Vec<&str> = needed["tables"].as_array().map(|names| names.iter().filter_map(Value::as_str).collect()).unwrap_or_default();
    if names.is_empty() {
        return Err(EngineError::Failed("the engine named no tables to read".to_string()));
    }
    let tables = library.extract_tables(&names).map_err(|e| EngineError::Failed(format!("the game's tables couldn't be read: {e}")))?;
    if !tables.missing.is_empty() {
        eprintln!("path-of-slop: the game has no table {}", tables.missing.join(", "));
    }
    let made = ask(&json!({ "cmd": "gameart.map", "dir": tables.dir.to_string_lossy() })).and_then(|answer| Maps::check(&answer["map"]).map(|maps| (maps, answer)).map_err(EngineError::Failed));
    let (maps, answer) = match made {
        Ok(made) => made,
        Err(error) => {
            // The tables are kept for the game's version on the strength of being there: one that is damaged would
            // fail every map made from it, so the next try extracts them again
            if matches!(error, EngineError::Failed(_)) {
                let _ = std::fs::remove_dir_all(&tables.dir);
            }
            return Err(error);
        }
    };
    let problems: Vec<String> = answer["map"]["problems"].as_array().map(|problems| problems.iter().take(5).map(|problem| problem.to_string()).collect()).unwrap_or_default();
    eprintln!(
        "path-of-slop: art map made: {} bases, {} uniques, {} runes, {} skill icons, {} gemcutting tabs, {} gems on a tab, {} support icons; {} entries left out; the engine's counts {}, problems {}",
        maps.bases.len(),
        maps.uniques.len(),
        maps.runes.len(),
        maps.icons.len(),
        maps.tabs.len(),
        maps.gem_tabs.len(),
        maps.supports.len(),
        maps.dropped,
        answer["map"]["counts"],
        problems.join("; ")
    );
    Ok(maps)
}

/// Where the URI scheme gets its pictures and fonts: the game, or a stand-in in tests.
pub trait Pictures {
    /// The version key of the game as it is now.
    fn key(&self) -> Result<String, String>;
    /// A picture as PNG; None when the game hasn't it.
    fn png(&self, path: &str) -> Result<Option<Vec<u8>>, String>;
    /// A font file as it is; None when the game hasn't it.
    fn font(&self, path: &str) -> Result<Option<Vec<u8>>, String>;
}

impl Pictures for GameArt {
    fn key(&self) -> Result<String, String> {
        Ok(self.library()?.key().to_string())
    }

    fn png(&self, path: &str) -> Result<Option<Vec<u8>>, String> {
        self.library()?.picture_png(path).map_err(|e| e.to_string())
    }

    fn font(&self, path: &str) -> Result<Option<Vec<u8>>, String> {
        let Some(bytes) = self.library()?.read(path).map_err(|e| e.to_string())? else { return Ok(None) };
        // TrueType, OpenType with its own outlines, or a collection of either
        if matches!(bytes.get(..4), Some(b"\x00\x01\x00\x00" | b"OTTO" | b"true" | b"ttcf")) {
            Ok(Some(bytes))
        } else {
            Err("that file of the game isn't a font".to_string())
        }
    }
}

fn reply(status: StatusCode, content_type: &'static str, body: Vec<u8>) -> Response<Vec<u8>> {
    let mut response = Response::new(body);
    *response.status_mut() = status;
    let headers = response.headers_mut();
    headers.insert(CONTENT_TYPE, HeaderValue::from_static(content_type));
    // A key names one version of the game and of the code that makes its pictures, so they never change; anything
    // else may change any time
    let cache = if status == StatusCode::OK { "public, max-age=31536000, immutable" } else { "no-store" };
    headers.insert(CACHE_CONTROL, HeaderValue::from_static(cache));
    // Lets a canvas draw the pictures (an <img> with crossOrigin) without being tainted, and a page use the fonts
    headers.insert(ACCESS_CONTROL_ALLOW_ORIGIN, HeaderValue::from_static("*"));
    response
}

fn refuse(status: StatusCode, text: &str) -> Response<Vec<u8>> {
    reply(status, "text/plain; charset=utf-8", text.as_bytes().to_vec())
}

/// What a request asks for.
#[derive(Debug, Clone, Copy, PartialEq)]
enum Wanted {
    Picture,
    Font,
}

/// The key and file a request's path asks for: `/<key>/<art or font path>`, percent-encoded as a whole or in parts.
fn asked(path: &str) -> Option<(String, String, Wanted)> {
    let path = path.strip_prefix('/')?;
    let decoded = percent_decode(path)?;
    let (key, file) = decoded.split_once('/')?;
    let plain_key = key.len() == 16 && key.bytes().all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'));
    let wanted = if font_path(file) {
        Wanted::Font
    } else if art_path(file) {
        Wanted::Picture
    } else {
        return None;
    };
    plain_key.then(|| (key.to_string(), file.to_string(), wanted))
}

/// Percent-decoding into text; None for a broken escape or bytes that aren't UTF-8.
fn percent_decode(text: &str) -> Option<String> {
    let mut bytes = Vec::with_capacity(text.len());
    let mut rest = text.bytes();
    while let Some(byte) = rest.next() {
        if byte == b'%' {
            let high = (rest.next()? as char).to_digit(16)?;
            let low = (rest.next()? as char).to_digit(16)?;
            bytes.push((high * 16 + low) as u8);
        } else {
            bytes.push(byte);
        }
    }
    String::from_utf8(bytes).ok()
}

/// The answer to one request of the scheme. Only GET of `/<key>/<art path>` with the game's current key is a
/// picture, and of `/<key>/Art/2DArt/Fonts/<name>.ttf` a font; anything else is a 404 (or 405) with a line of text,
/// and a failure a 500. Never panics.
pub fn respond(pictures: &dyn Pictures, method: &Method, path: &str) -> Response<Vec<u8>> {
    if method != Method::GET {
        return refuse(StatusCode::METHOD_NOT_ALLOWED, "only GET");
    }
    let Some((key, file, wanted)) = asked(path) else {
        return refuse(StatusCode::NOT_FOUND, "not one of the game's pictures or fonts: the address is /<key>/Art/...dds");
    };
    match pictures.key() {
        Ok(current) if current == key => {}
        Ok(_) => return refuse(StatusCode::NOT_FOUND, "the game has changed since this address was made: ask game_art again"),
        Err(reason) => return refuse(StatusCode::NOT_FOUND, &reason),
    }
    let (found, kind, missing) = match wanted {
        Wanted::Picture => (pictures.png(&file), "image/png", "the game has no such picture"),
        Wanted::Font => (pictures.font(&file), "font/ttf", "the game has no such font"),
    };
    match found {
        Ok(Some(body)) => reply(StatusCode::OK, kind, body),
        Ok(None) => refuse(StatusCode::NOT_FOUND, missing),
        Err(reason) => refuse(StatusCode::INTERNAL_SERVER_ERROR, &reason),
    }
}

/// The scheme's handler: the picture is made on a thread of the blocking pool, never on the main thread.
pub fn protocol<R: Runtime>(context: UriSchemeContext<'_, R>, request: Request<Vec<u8>>, responder: UriSchemeResponder) {
    let art = context.app_handle().try_state::<Arc<GameArt>>().map(|state| state.inner().clone());
    let method = request.method().clone();
    let path = request.uri().path().to_string();
    tauri::async_runtime::spawn_blocking(move || {
        let response = match art {
            Some(art) => respond(art.as_ref(), &method, &path),
            None => refuse(StatusCode::SERVICE_UNAVAILABLE, "the game's pictures aren't set up yet"),
        };
        responder.respond(response);
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    const KEY: &str = "0123456789abcdef";

    /// The game in a box: one ring, and a picture that fails.
    struct StandIn;

    impl Pictures for StandIn {
        fn key(&self) -> Result<String, String> {
            Ok(KEY.to_string())
        }

        fn png(&self, path: &str) -> Result<Option<Vec<u8>>, String> {
            match path.to_lowercase().as_str() {
                "art/2ditems/rings/ring1.dds" | "art/2ditems/rings/it's a ring (1).dds" => Ok(Some(b"\x89PNG ring".to_vec())),
                "art/2ditems/broken.dds" => Err("the bundle is damaged".to_string()),
                _ => Ok(None),
            }
        }

        fn font(&self, path: &str) -> Result<Option<Vec<u8>>, String> {
            Ok((path.to_lowercase() == "art/2dart/fonts/fontin-smallcaps.ttf").then(|| b"\x00\x01\x00\x00 font".to_vec()))
        }
    }

    fn get(path: &str) -> Response<Vec<u8>> {
        respond(&StandIn, &Method::GET, path)
    }

    #[test]
    fn serves_a_picture_in_every_spelling() {
        for path in [
            "/0123456789abcdef/Art/2DItems/Rings/Ring1.dds",
            "/0123456789abcdef/art/2ditems/rings/ring1.dds",
            "/0123456789abcdef/ART/2DITEMS/RINGS/RING1.DDS",
            // convertFileSrc encodes the whole path, slashes included
            "/0123456789abcdef%2FArt%2F2DItems%2FRings%2FRing1.dds",
            "/0123456789abcdef/Art/2DItems/Rings/Ring%31.dds",
            "/0123456789abcdef/Art/2DItems/Rings/It's%20a%20ring%20(1).dds",
        ] {
            let response = get(path);
            assert_eq!(response.status(), StatusCode::OK, "{path}");
            assert_eq!(response.headers()[CONTENT_TYPE], "image/png");
            assert!(response.headers()[CACHE_CONTROL].to_str().unwrap().contains("immutable"));
            assert_eq!(response.body(), b"\x89PNG ring");
        }
    }

    #[test]
    fn serves_the_games_fonts() {
        for path in ["/0123456789abcdef/Art/2DArt/Fonts/Fontin-SmallCaps.ttf", "/0123456789abcdef%2Fart%2F2dart%2Ffonts%2Ffontin-smallcaps.ttf"] {
            let response = get(path);
            assert_eq!(response.status(), StatusCode::OK, "{path}");
            assert_eq!(response.headers()[CONTENT_TYPE], "font/ttf");
            assert_eq!(response.headers()[ACCESS_CONTROL_ALLOW_ORIGIN], "*");
            assert!(response.headers()[CACHE_CONTROL].to_str().unwrap().contains("immutable"));
            assert_eq!(response.body(), b"\x00\x01\x00\x00 font");
        }
        // Only .ttf files, and only straight in the fonts folder
        for path in [
            "/0123456789abcdef/Art/2DArt/Fonts/Nothing.ttf",
            "/0123456789abcdef/Art/2DArt/Fonts/sub/fontin-smallcaps.ttf",
            "/0123456789abcdef/Art/2DArt/Fonts/../Fonts/fontin-smallcaps.ttf",
            "/0123456789abcdef/Art/2DArt/Fonts/..%2F..%2F..%2Fdata%2Fx.ttf",
            "/0123456789abcdef/Art/2DItems/fontin-smallcaps.ttf",
            "/0123456789abcdef/Data/fontin-smallcaps.ttf",
            "/0123456789abcdef/Art/2DArt/Fonts/.ttf",
            "/0123456789abcdef/Art/2DArt/Fonts/fontin smallcaps.ttf",
            "/0123456789abcdef/Art/2DArt/Fonts/fontin-smallcaps.otf",
            "/0123456789abcdef/Art/2DArt/Fonts/fontin-smallcaps.ttf.dds",
            "/fedcba9876543210/Art/2DArt/Fonts/Fontin-SmallCaps.ttf",
        ] {
            assert_eq!(get(path).status(), StatusCode::NOT_FOUND, "{path:?}");
        }
        assert!(font_path("Art/2DArt/Fonts/fontin-smallcaps.ttf") && font_path("art/2dart/fonts/FrizQuadrataITC.TTF"));
        assert!(!font_path("Art/2DArt/Fonts/fontin-smallcaps.dds") && !art_path("Art/2DArt/Fonts/fontin-smallcaps.ttf"));
    }

    #[test]
    fn refuses_everything_else() {
        for path in [
            "",
            "/",
            "/0123456789abcdef",
            "/0123456789abcdef/",
            // Another version of the game, or no key at all
            "/fedcba9876543210/Art/2DItems/Rings/Ring1.dds",
            "/Art/2DItems/Rings/Ring1.dds",
            "/0123456789ABCDEF/Art/2DItems/Rings/Ring1.dds",
            "/0123456789abcdef0/Art/2DItems/Rings/Ring1.dds",
            // Not art, not a picture
            "/0123456789abcdef/Data/Balance/Words.datc64",
            "/0123456789abcdef/Art/2DItems/Rings/Ring1.png",
            "/0123456789abcdef/Art/2DItems/Rings/Ring1.dds.header",
            // Out of art/, in every disguise
            "/0123456789abcdef/Art/../Data/x.dds",
            "/0123456789abcdef/Art/%2E%2E/x.dds",
            "/0123456789abcdef%2F..%2FArt%2Fx.dds",
            "/0123456789abcdef/Art/./x.dds",
            "/0123456789abcdef/Art//x.dds",
            "/0123456789abcdef/Art\\2DItems\\x.dds",
            "/0123456789abcdef/Art%5C2DItems%5Cx.dds",
            "/0123456789abcdef/C:/Art/x.dds",
            // Odd characters and broken escapes
            "/0123456789abcdef/Art/x%00.dds",
            "/0123456789abcdef/Art/x%.dds",
            "/0123456789abcdef/Art/x%zz.dds",
            "/0123456789abcdef/Art/x%FF.dds",
            "/0123456789abcdef/Art/x%3F.dds",
            "/0123456789abcdef/Art/%E2%98%83.dds",
            "/0123456789abcdef/Art/x<y>.dds",
        ] {
            assert_eq!(get(path).status(), StatusCode::NOT_FOUND, "{path:?}");
        }
        let long = format!("/{KEY}/Art/{}.dds", "a".repeat(400));
        assert_eq!(get(&long).status(), StatusCode::NOT_FOUND);
        // In the game's shape but not in the game
        let missing = get("/0123456789abcdef/Art/2DItems/Rings/Nothing.dds");
        assert_eq!(missing.status(), StatusCode::NOT_FOUND);
        assert_eq!(missing.headers()[CONTENT_TYPE], "text/plain; charset=utf-8");
        assert_eq!(missing.headers()[CACHE_CONTROL], "no-store");
        assert!(!missing.body().is_empty());
        // A failure says what failed
        let broken = get("/0123456789abcdef/Art/2DItems/Broken.dds");
        assert_eq!(broken.status(), StatusCode::INTERNAL_SERVER_ERROR);
        assert_eq!(broken.body(), b"the bundle is damaged");
        assert_eq!(respond(&StandIn, &Method::POST, "/0123456789abcdef/Art/2DItems/Rings/Ring1.dds").status(), StatusCode::METHOD_NOT_ALLOWED);
    }

    #[test]
    fn checks_the_engines_map() {
        let map = json!({
            "bases": {
                "Metadata/Items/Wand": [1, 3, "Art/2DItems/Weapons/OneHandWeapons/Wands/Basetypes/Wand03.dds"],
                "Metadata/Items/Bad1": [1, 3],
                "Metadata/Items/Bad2": [0, 3, "Art/x.dds"],
                "Metadata/Items/Bad3": [1, 3, "../x.dds"],
                "Metadata/Items/Bad4": "Art/x.dds",
            },
            "uniques": { "Ashrend": ["Art/2DItems/Armours/BodyArmours/Uniques/Ashrend.dds"], "One": "Art/one.dds", "None": [], "Bad": [5] },
            "runes": [],
            "icons": ["Art/2DArt/SkillIcons/SorceressArc.dds", "Art/one.dds", "../x.dds", 5],
            "counts": { "bases": 5 },
        });
        let maps = Maps::check(&map).unwrap();
        assert_eq!(maps.bases.len(), 1);
        assert_eq!(maps.bases["Metadata/Items/Wand"], json!([1, 3, "Art/2DItems/Weapons/OneHandWeapons/Wands/Basetypes/Wand03.dds"]));
        assert_eq!(maps.uniques["One"], json!(["Art/one.dds"]));
        assert_eq!((maps.uniques.len(), maps.runes.len(), maps.icons.len(), maps.dropped), (2, 0, 2, 8));
        // Every picture once, skill icons included, for the one pass
        assert_eq!(
            maps.arts(),
            vec!["Art/2DArt/SkillIcons/SorceressArc.dds", "Art/2DItems/Armours/BodyArmours/Uniques/Ashrend.dds", "Art/2DItems/Weapons/OneHandWeapons/Wands/Basetypes/Wand03.dds", "Art/one.dds"]
        );
        // The map cached on disk is the same map, icons too
        let again = Maps::check(&maps.to_json()).unwrap();
        assert_eq!((again.bases, again.uniques, again.runes, again.icons, again.dropped), (maps.bases, maps.uniques, maps.runes, maps.icons, 0));
        // Icons are optional, and a wrong list costs only the icons
        for icons in [json!(null), json!({}), json!([])] {
            assert_eq!(Maps::check(&json!({ "bases": {}, "uniques": {}, "runes": {}, "icons": icons })).unwrap(), Maps::default());
        }
        let odd = Maps::check(&json!({ "bases": {}, "uniques": {}, "runes": {}, "icons": "Art/x.dds" })).unwrap();
        assert_eq!((odd.icons.len(), odd.dropped), (0, 1));
        assert!(Maps::check(&json!({ "bases": {} })).is_err());
        assert!(Maps::check(&json!({ "bases": 5, "uniques": {}, "runes": {} })).is_err());
    }

    #[test]
    fn checks_the_gem_maps() {
        let edge = json!({ "id": "Edge", "name": "Edge", "icon": "Art/2DArt/UIImages/InGame/GemcuttingNew/GemcuttingIconEdge", "background": "Art/2DArt/UIImages/InGame/GemcuttingNew/GemcuttingListEdge" });
        let map = json!({
            "bases": {}, "uniques": {}, "runes": {},
            "tabs": [
                edge,
                { "id": "Odd", "name": "Odd", "icon": "Textures/odd.png", "background": "" },
            ],
            "gemTabs": {
                "Metadata/Items/Gems/SkillGemSpark": [1, 0],
                "Metadata/Items/Gems/Past": [2],
                "Metadata/Items/Gems/Empty": [],
                "Metadata/Items/Gems/Negative": [-1],
                "Metadata/Items/Gems/NotAList": 1,
            },
            "supports": {
                "Metadata/Items/Gems/SupportGemEcho": "Art/2DArt/SkillIcons/Support/Echo.dds",
                "Metadata/Items/Gems/Bad1": "../x.dds",
                "Metadata/Items/Gems/Bad2": 5,
            },
        });
        let maps = Maps::check(&map).unwrap();
        // Every tab stays where it is; a picture that gives no art path is left out
        assert_eq!(maps.tabs, vec![edge.clone(), json!({ "id": "Odd", "name": "Odd", "icon": "", "background": "" })]);
        assert_eq!(maps.gem_tabs, json!({ "Metadata/Items/Gems/SkillGemSpark": [1, 0] }).as_object().unwrap().clone());
        assert_eq!(maps.supports, json!({ "Metadata/Items/Gems/SupportGemEcho": "Art/2DArt/SkillIcons/Support/Echo.dds" }).as_object().unwrap().clone());
        assert_eq!(maps.dropped, 1 + 4 + 2);
        // The support icons and the tabs' pictures are looked up in the one pass too
        assert_eq!(
            maps.arts(),
            vec![
                "Art/2DArt/SkillIcons/Support/Echo.dds",
                "Art/Textures/Interface/2D/2DArt/UIImages/InGame/GemcuttingNew/GemcuttingIconEdge.dds",
                "Art/Textures/Interface/2D/2DArt/UIImages/InGame/GemcuttingNew/GemcuttingListEdge.dds",
            ]
        );
        // The map cached on disk is the same map
        let again = Maps::check(&maps.to_json()).unwrap();
        assert_eq!((&again.tabs, &again.gem_tabs, &again.supports, again.dropped), (&maps.tabs, &maps.gem_tabs, &maps.supports, 0));
        // A tab that isn't one costs the tabs, and gemTabs with them, as its places would be wrong
        let broken = Maps::check(&json!({ "bases": {}, "uniques": {}, "runes": {}, "tabs": [edge, { "id": "NoName" }], "gemTabs": { "Metadata/Items/Gems/SkillGemSpark": [0] } })).unwrap();
        assert_eq!((broken.tabs.len(), broken.gem_tabs.len(), broken.dropped), (0, 0, 2));
        // Wrong shapes cost only the gem maps; missing or empty they are empty
        let wrong = Maps::check(&json!({ "bases": {}, "uniques": {}, "runes": {}, "tabs": "x", "gemTabs": [1], "supports": "x" })).unwrap();
        assert_eq!(wrong.dropped, 3);
        for empty in [json!({ "bases": {}, "uniques": {}, "runes": {} }), json!({ "bases": {}, "uniques": {}, "runes": {}, "tabs": {}, "gemTabs": [], "supports": [] })] {
            assert_eq!(Maps::check(&empty).unwrap(), Maps::default());
        }
        // The window always gets all three
        let without = serde_json::to_value(Answer::without_pictures("no game".to_string())).unwrap();
        assert_eq!((&without["tabs"], &without["gemTabs"], &without["supports"]), (&json!([]), &json!({}), &json!({})));
    }

    #[test]
    fn interface_pictures() {
        let separator = Some("Art/Textures/Interface/2D/2DArt/UIImages/InGame/Common/Separator.dds".to_string());
        assert_eq!(interface_art("Art/2DArt/UIImages/InGame/Common/Separator"), separator);
        assert_eq!(interface_art("art/2DArt/UIImages/InGame/Common/Separator.DDS"), separator);
        for name in ["", "Art/", "Textures/x", "Art/../x", "Art/x/", "Art\\x", "Art/x\u{0}"] {
            assert_eq!(interface_art(name), None, "{name:?}");
        }
    }

    #[test]
    fn the_stamp_follows_pobs_data() {
        let root = std::env::temp_dir().join(format!("path-of-slop-stamp-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(root.join("src/Data/Bases")).unwrap();
        std::fs::create_dir_all(root.join("src/Export")).unwrap();
        std::fs::write(root.join("src/Data/Bases/wand.lua"), "a").unwrap();
        std::fs::write(root.join("src/Export/spec.lua"), "b").unwrap();
        let first = pob_stamp(&root);
        assert_eq!(pob_stamp(&root), first);
        std::fs::write(root.join("src/Data/Bases/wand.lua"), "aa").unwrap();
        let second = pob_stamp(&root);
        assert_ne!(second, first);
        std::fs::write(root.join("src/Export/spec.lua"), "bb").unwrap();
        assert_ne!(pob_stamp(&root), second);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// A stand-in for engine 0, counting what it was asked.
    fn engine(asked: &Cell<u32>, map: Value) -> impl Fn(&Value) -> Result<Value, EngineError> + '_ {
        move |request: &Value| {
            asked.set(asked.get() + 1);
            match request["cmd"].as_str() {
                Some("gameart.tables") => Ok(json!({ "tables": ["baseitemtypes"] })),
                Some("gameart.map") => {
                    // The tables it named are there to read
                    let dir = PathBuf::from(request["dir"].as_str().unwrap());
                    assert!(dir.join("baseitemtypes.datc64").is_file());
                    Ok(json!({ "map": map.clone() }))
                }
                _ => Err(EngineError::Failed("unknown request".to_string())),
            }
        }
    }

    #[test]
    fn game_art_with_a_stand_in_engine() {
        let cache = std::env::temp_dir().join(format!("path-of-slop-gameart-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&cache);
        let art = GameArt::new(cache.clone());
        let tab = json!({ "id": "Edge", "name": "Edge", "icon": "Art/2DArt/UIImages/InGame/GemcuttingNew/GemcuttingIconEdge", "background": "" });
        let map = json!({
            "bases": { "Metadata/Items/Rings/Ring1": [1, 1, "Art/2DItems/Rings/Basetypes/AmethystRing.dds"] },
            "uniques": {},
            "runes": { "Cold Rune": "Metadata/Items/Runes/ColdRune" },
            "tabs": [tab],
            "gemTabs": { "Metadata/Items/Gems/SkillGemSpark": [0] },
            "supports": { "Metadata/Items/Gems/SupportGemEcho": "Art/2DArt/SkillIcons/Support/Echo.dds" },
        });
        let asked = Cell::new(0);
        let pob = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("..").join("..");
        let answer = art.answer(Some(&pob), &engine(&asked, map.clone())).unwrap();
        let Some(key) = answer.key.clone() else {
            // No install on this PC: the reason says what to do, and the engine isn't bothered
            assert!(!answer.available && answer.reason.unwrap().contains("POE2_PATH"));
            assert_eq!(asked.get(), 0);
            return;
        };
        assert!(answer.available && answer.reason.is_none(), "{answer:?}");
        assert_eq!(asked.get(), 2);
        assert_eq!(answer.bases["Metadata/Items/Rings/Ring1"][2], "Art/2DItems/Rings/Basetypes/AmethystRing.dds");
        assert_eq!(answer.uniques, json!({}));
        assert_eq!(answer.runes["Cold Rune"], "Metadata/Items/Runes/ColdRune");
        assert_eq!((&answer.tabs, &answer.gem_tabs["Metadata/Items/Gems/SkillGemSpark"]), (&json!([tab]), &json!([0])));
        assert_eq!(answer.supports["Metadata/Items/Gems/SupportGemEcho"], "Art/2DArt/SkillIcons/Support/Echo.dds");
        // Asked again: from memory, then from the disk in a fresh start, without the engine
        assert_eq!(art.answer(Some(&pob), &engine(&asked, map.clone())).unwrap(), answer);
        let restarted = GameArt::new(cache.clone());
        let starting = |_: &Value| Err(EngineError::Starting);
        assert_eq!(restarted.answer(Some(&pob), &starting).unwrap(), answer);
        assert_eq!(asked.get(), 2);
        // The ring's picture is served under the key
        let ring = respond(&restarted, &Method::GET, &format!("/{key}/Art/2DItems/Rings/Basetypes/AmethystRing.dds"));
        assert_eq!(ring.status(), StatusCode::OK);
        assert!(ring.body().starts_with(b"\x89PNG"));
        // So is one of the game's fonts, as it is
        let font = respond(&restarted, &Method::GET, &format!("/{key}/Art/2DArt/Fonts/fontin-smallcaps.ttf"));
        assert_eq!((font.status(), &font.headers()[CONTENT_TYPE]), (StatusCode::OK, &HeaderValue::from_static("font/ttf")));
        assert!(font.body().len() > 10_000 && font.body().starts_with(b"\x00\x01\x00\x00"));
        assert_eq!(respond(&restarted, &Method::GET, &format!("/{key}/Art/2DArt/Fonts/no-such-font.ttf")).status(), StatusCode::NOT_FOUND);

        // Once PoB's data changes, the map is made again: while the engines start, that waits
        let changed = GameArt::new(cache.clone());
        changed.stamp.set("changed".to_string()).unwrap();
        assert_eq!(changed.answer(Some(&pob), &starting), Err("the engines are still starting".to_string()));
        // An engine that can't make it: pictures still load, the maps are empty, the reason says why
        let failing = |_: &Value| Err(EngineError::Failed("unknown command gameart.tables".to_string()));
        let without = changed.answer(Some(&pob), &failing).unwrap();
        assert!(without.available && without.key.as_deref() == Some(key.as_str()) && without.bases == json!({}));
        assert!(without.tabs == json!([]) && without.gem_tabs == json!({}) && without.supports == json!({}));
        assert!(without.reason.as_deref().unwrap().contains("unknown command"));
        // The failure is remembered: asked again, it answers at once, without the engines
        assert_eq!(changed.answer(Some(&pob), &engine(&asked, map.clone())).unwrap(), without);
        assert_eq!(asked.get(), 2);
        // A map the engine got wrong is the same, and the tables it was made from are extracted again next time
        let tables = cache.join(&key).join("tables");
        assert!(tables.join("baseitemtypes.datc64").is_file());
        let other = GameArt::new(cache.clone());
        other.stamp.set("other".to_string()).unwrap();
        let wrong = other.answer(Some(&pob), &|request: &Value| if request["cmd"] == "gameart.tables" { Ok(json!({ "tables": ["baseitemtypes"] })) } else { Ok(json!({ "map": 5 })) }).unwrap();
        assert!(wrong.available && wrong.reason.is_some());
        assert!(!tables.exists());
        let _ = std::fs::remove_dir_all(&cache);
    }

    #[test]
    fn engines_that_failed_to_start_say_why() {
        assert_eq!(EngineError::of_status("starting", None), Some(EngineError::Starting));
        assert_eq!(EngineError::of_status("failed", Some("no PoB here")), Some(EngineError::Failed("the engines failed to start: no PoB here".to_string())));
        assert_eq!(EngineError::of_status("ready", None), None);
    }

    #[test]
    fn art_paths() {
        assert!(art_path("Art/2DItems/Amulets/Ahn Artifact.dds"));
        assert!(art_path("art/2dart/skillicons/sorceressarc.DDS"));
        for path in ["Art/x.png", "Data/x.dds", "Art", "Art/.dds/..", "Art\\x.dds", "/Art/x.dds", "Art/x.dds/", "Art/x\u{0}.dds"] {
            assert!(!art_path(path), "{path:?}");
        }
    }
}
