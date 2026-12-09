-- Path of Building (fork)
--
-- Module: Engine / Boot
-- Starts PoB without a window inside any LuaJIT host and returns the Engine module:
--   local Engine = dofile("Ext/Engine/Boot.lua")      -- the working directory must be src/
--
-- It does what the stand-alone luajit program and PoB's own launcher would otherwise have done:
-- module search paths, the `arg` global, and a print() that doesn't write to stdout (hosts may use stdout).
-- PoB's log lines are kept in memory instead; Engine.Log() returns the last ones.
--
local LOG_LINES = 200

package.path = "../runtime/lua/?.lua;../runtime/lua/?/init.lua;" .. package.path
if package.config:sub(1, 1) == "\\" then
	-- Windows: PoB's own native modules (lua-utf8.dll and friends)
	package.cpath = "../runtime/?.dll;" .. package.cpath
end

-- Modules/Main.lua reads the command line
arg = arg or { }

local log = { }
function print(...)
	local parts = { }
	for i = 1, select("#", ...) do
		parts[i] = tostring((select(i, ...)))
	end
	log[#log + 1] = table.concat(parts, "\t")
	if #log > LOG_LINES then
		table.remove(log, 1)
	end
end

-- When PoB fails to start, HeadlessWrapper prints the error and waits for Enter. Nobody is there to press it.
local realRead = io.read
io.read = function()
	return nil
end
local ok, err = pcall(dofile, "HeadlessWrapper.lua")
io.read = realRead

local mainObject = rawget(_G, "__mainObject__")
if not ok or not mainObject or mainObject.promptMsg or not rawget(_G, "build") then
	local reason = not ok and tostring(err) or mainObject and mainObject.promptMsg or "HeadlessWrapper didn't finish"
	error("PoB failed to start: " .. tostring(reason) .. "\n" .. table.concat(log, "\n"), 0)
end

local Engine = LoadModule("Ext/Engine/Engine")
function Engine.Log()
	return table.concat(log, "\n")
end
return Engine
