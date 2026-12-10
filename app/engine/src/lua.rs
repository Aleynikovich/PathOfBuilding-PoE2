//! One PoB engine: a LuaJIT state that has loaded PoB headless.
//!
//! LuaJIT is loaded at run time from PoB's own `runtime/lua51.dll`, so the engine runs the
//! same LuaJIT build, with the same native modules, as PoB itself. Only the handful of C
//! functions below are needed, because requests and answers are plain JSON text.

use crate::{Error, Result};
use libloading::Library;
use std::ffi::{c_char, c_int, c_void};
use std::path::Path;
use std::sync::Arc;

type State = *mut c_void;

/// Pseudo-index of the globals table in Lua 5.1 and LuaJIT.
const LUA_GLOBALSINDEX: c_int = -10002;

type NewState = unsafe extern "C" fn() -> State;
type Close = unsafe extern "C" fn(State);
type OpenLibs = unsafe extern "C" fn(State);
type LoadBuffer = unsafe extern "C" fn(State, *const c_char, usize, *const c_char) -> c_int;
type PCall = unsafe extern "C" fn(State, c_int, c_int, c_int) -> c_int;
type GetField = unsafe extern "C" fn(State, c_int, *const c_char);
type PushLString = unsafe extern "C" fn(State, *const c_char, usize);
type ToLString = unsafe extern "C" fn(State, c_int, *mut usize) -> *const c_char;
type SetTop = unsafe extern "C" fn(State, c_int);

/// The LuaJIT library, shared by every engine of the process.
pub struct LuaLib {
    new_state: NewState,
    close: Close,
    open_libs: OpenLibs,
    load_buffer: LoadBuffer,
    pcall: PCall,
    get_field: GetField,
    push_lstring: PushLString,
    to_lstring: ToLString,
    set_top: SetTop,
    /// Keeps the library loaded for as long as the function pointers above are in use.
    _library: Library,
}

impl LuaLib {
    pub fn load(path: &Path) -> Result<Arc<LuaLib>> {
        // SAFETY: loading LuaJIT runs no code of ours, and each symbol is read with the
        // signature the Lua 5.1 C API documents for it.
        unsafe {
            let library = open_library(path).map_err(|e| Error::new(format!("can't load LuaJIT from {}: {e}", path.display())))?;
            macro_rules! symbol {
                ($kind:ty, $name:literal) => {{
                    let found: $kind = *library
                        .get::<$kind>(concat!($name, "\0").as_bytes())
                        .map_err(|e| Error::new(format!("{} has no function {}: {e}", path.display(), $name)))?;
                    found
                }};
            }
            let new_state = symbol!(NewState, "luaL_newstate");
            let close = symbol!(Close, "lua_close");
            let open_libs = symbol!(OpenLibs, "luaL_openlibs");
            let load_buffer = symbol!(LoadBuffer, "luaL_loadbuffer");
            let pcall = symbol!(PCall, "lua_pcall");
            let get_field = symbol!(GetField, "lua_getfield");
            let push_lstring = symbol!(PushLString, "lua_pushlstring");
            let to_lstring = symbol!(ToLString, "lua_tolstring");
            let set_top = symbol!(SetTop, "lua_settop");
            Ok(Arc::new(LuaLib { new_state, close, open_libs, load_buffer, pcall, get_field, push_lstring, to_lstring, set_top, _library: library }))
        }
    }
}

/// Opens LuaJIT. On Linux and macOS a native Lua module (lua-utf8.so) isn't linked against LuaJIT: it
/// expects the program that loads it to provide the Lua C API, as the `luajit` program does. So LuaJIT's
/// functions are made visible to the libraries opened after it. Windows DLLs name lua51.dll themselves.
unsafe fn open_library(path: &Path) -> std::result::Result<Library, libloading::Error> {
    #[cfg(unix)]
    {
        use libloading::os::unix::{Library as UnixLibrary, RTLD_GLOBAL, RTLD_LAZY};
        UnixLibrary::open(Some(path), RTLD_LAZY | RTLD_GLOBAL).map(Library::from)
    }
    #[cfg(not(unix))]
    {
        Library::new(path)
    }
}

/// A LuaJIT state with PoB loaded. It belongs to the thread that made it.
pub struct Engine {
    lib: Arc<LuaLib>,
    state: State,
}

impl Engine {
    /// Starts PoB. The working directory must already be PoB's `src/` folder.
    pub fn boot(lib: Arc<LuaLib>) -> Result<Engine> {
        // SAFETY: a fresh state, used only through this Engine.
        let state = unsafe { (lib.new_state)() };
        if state.is_null() {
            return Err(Error::new("LuaJIT couldn't create a state (out of memory)"));
        }
        unsafe { (lib.open_libs)(state) };
        let engine = Engine { lib, state };
        engine.run("PobEngine = dofile(\"Ext/Engine/Boot.lua\")\nPobEngineHandle = PobEngine.Handle")?;
        Ok(engine)
    }

    /// Runs a chunk of Lua code.
    pub fn run(&self, chunk: &str) -> Result<()> {
        // SAFETY: the buffer and its name outlive the call; errors are caught by pcall.
        unsafe {
            let name = b"=pob-engine\0";
            if (self.lib.load_buffer)(self.state, chunk.as_ptr().cast(), chunk.len(), name.as_ptr().cast()) != 0
                || (self.lib.pcall)(self.state, 0, 0, 0) != 0
            {
                return Err(self.take_error());
            }
            (self.lib.set_top)(self.state, 0);
        }
        Ok(())
    }

    /// Sends one JSON request to `Engine.Handle` and returns its JSON answer.
    pub fn handle(&self, request: &str) -> Result<String> {
        // SAFETY: reading a plain global can't raise; the call itself runs under pcall.
        unsafe {
            (self.lib.get_field)(self.state, LUA_GLOBALSINDEX, c"PobEngineHandle".as_ptr());
            (self.lib.push_lstring)(self.state, request.as_ptr().cast(), request.len());
            if (self.lib.pcall)(self.state, 1, 1, 0) != 0 {
                return Err(self.take_error());
            }
            let answer = self.top_string();
            (self.lib.set_top)(self.state, 0);
            answer.ok_or_else(|| Error::new("the engine answered with something that isn't text"))
        }
    }

    unsafe fn top_string(&self) -> Option<String> {
        let mut length = 0usize;
        let text = (self.lib.to_lstring)(self.state, -1, &mut length);
        if text.is_null() {
            return None;
        }
        Some(String::from_utf8_lossy(std::slice::from_raw_parts(text.cast::<u8>(), length)).into_owned())
    }

    unsafe fn take_error(&self) -> Error {
        let message = self.top_string().unwrap_or_else(|| "Lua raised an error that isn't text".to_string());
        (self.lib.set_top)(self.state, 0);
        Error::new(message)
    }
}

impl Drop for Engine {
    fn drop(&mut self) {
        // SAFETY: the state was created by this library and isn't used after this.
        unsafe { (self.lib.close)(self.state) }
    }
}
