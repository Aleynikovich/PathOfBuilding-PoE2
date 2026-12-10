//! One PoB engine: a LuaJIT state that has loaded PoB headless.
//!
//! LuaJIT 2.1 and the `lua-utf8` module are compiled into the program (see build.rs), so nothing
//! is loaded at run time and the engine needs no LuaJIT on the PC. Only the handful of C
//! functions below are needed, because requests and answers are plain JSON text.

use crate::{Error, Result};
use std::ffi::{c_char, c_int, c_void};

type State = *mut c_void;

/// Pseudo-index of the globals table in Lua 5.1 and LuaJIT.
const LUA_GLOBALSINDEX: c_int = -10002;

// LuaJIT's C API, linked statically by build.rs; `luaopen_utf8` is starwing/luautf8's.
extern "C" {
    fn luaL_newstate() -> State;
    fn lua_close(state: State);
    fn luaL_openlibs(state: State);
    fn luaL_loadbuffer(state: State, buffer: *const c_char, size: usize, name: *const c_char) -> c_int;
    fn lua_pcall(state: State, args: c_int, results: c_int, handler: c_int) -> c_int;
    fn lua_getfield(state: State, index: c_int, key: *const c_char);
    fn lua_pushlstring(state: State, text: *const c_char, length: usize);
    fn lua_tolstring(state: State, index: c_int, length: *mut usize) -> *const c_char;
    fn lua_settop(state: State, index: c_int);
    fn lua_pushcclosure(state: State, function: unsafe extern "C" fn(State) -> c_int, upvalues: c_int);
    fn lua_setfield(state: State, index: c_int, key: *const c_char);
    fn luaopen_utf8(state: State) -> c_int;
}

/// PoB's `require('lua-utf8')` finds the module here, so no `lua-utf8.dll` is needed.
fn register_utf8(state: State) {
    // SAFETY: `package.preload` is a plain table of a state that has just opened its libraries.
    unsafe {
        lua_getfield(state, LUA_GLOBALSINDEX, c"package".as_ptr());
        lua_getfield(state, -1, c"preload".as_ptr());
        lua_pushcclosure(state, luaopen_utf8, 0);
        lua_setfield(state, -2, c"lua-utf8".as_ptr());
        lua_settop(state, 0);
    }
}

/// A LuaJIT state with PoB loaded. It belongs to the thread that made it.
pub struct Engine {
    state: State,
}

impl Engine {
    /// Starts PoB. The working directory must already be PoB's `src/` folder.
    pub fn boot() -> Result<Engine> {
        // SAFETY: a fresh state, used only through this Engine.
        let state = unsafe { luaL_newstate() };
        if state.is_null() {
            return Err(Error::new("LuaJIT couldn't create a state (out of memory)"));
        }
        unsafe { luaL_openlibs(state) };
        register_utf8(state);
        let engine = Engine { state };
        engine.run("PobEngine = dofile(\"Ext/Engine/Boot.lua\")\nPobEngineHandle = PobEngine.Handle")?;
        Ok(engine)
    }

    /// Runs a chunk of Lua code.
    pub fn run(&self, chunk: &str) -> Result<()> {
        // SAFETY: the buffer and its name outlive the call; errors are caught by pcall.
        unsafe {
            let name = b"=pob-engine\0";
            if luaL_loadbuffer(self.state, chunk.as_ptr().cast(), chunk.len(), name.as_ptr().cast()) != 0
                || lua_pcall(self.state, 0, 0, 0) != 0
            {
                return Err(self.take_error());
            }
            lua_settop(self.state, 0);
        }
        Ok(())
    }

    /// Sends one JSON request to `Engine.Handle` and returns its JSON answer.
    pub fn handle(&self, request: &str) -> Result<String> {
        // SAFETY: reading a plain global can't raise; the call itself runs under pcall.
        unsafe {
            lua_getfield(self.state, LUA_GLOBALSINDEX, c"PobEngineHandle".as_ptr());
            lua_pushlstring(self.state, request.as_ptr().cast(), request.len());
            if lua_pcall(self.state, 1, 1, 0) != 0 {
                return Err(self.take_error());
            }
            let answer = self.top_string();
            lua_settop(self.state, 0);
            answer.ok_or_else(|| Error::new("the engine answered with something that isn't text"))
        }
    }

    unsafe fn top_string(&self) -> Option<String> {
        let mut length = 0usize;
        let text = lua_tolstring(self.state, -1, &mut length);
        if text.is_null() {
            return None;
        }
        Some(String::from_utf8_lossy(std::slice::from_raw_parts(text.cast::<u8>(), length)).into_owned())
    }

    unsafe fn take_error(&self) -> Error {
        let message = self.top_string().unwrap_or_else(|| "Lua raised an error that isn't text".to_string());
        lua_settop(self.state, 0);
        Error::new(message)
    }
}

impl Drop for Engine {
    fn drop(&mut self) {
        // SAFETY: the state was created by this library and isn't used after this.
        unsafe { lua_close(self.state) }
    }
}
