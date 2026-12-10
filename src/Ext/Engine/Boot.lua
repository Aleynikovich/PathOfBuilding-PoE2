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
-- Native modules: LuaJIT and `lua-utf8` are built into the host program, which registers `lua-utf8` in
-- package.preload, so nothing is loaded from ../runtime.

-- PoB's files start with a "#@" line (a marker for its own launcher). Recent LuaJIT skips only a "#!" first line,
-- so loadfile and dofile blank the line out (keeping the line numbers) when the file starts with "#".
local realLoadfile = loadfile
function loadfile(fileName, mode, env)
	local file = fileName and io.open(fileName, "rb")
	if not file then
		return realLoadfile(fileName, mode, env)
	end
	local text = file:read("*a")
	file:close()
	if text:sub(1, 1) ~= "#" or text:sub(2, 2) == "!" then
		return realLoadfile(fileName, mode, env)
	end
	local func, err = loadstring("--" .. text:sub(2), "@" .. fileName)
	if func and env then
		setfenv(func, env)
	end
	return func, err
end
local function loadAndRun(fileName, ...)
	local func, err = loadfile(fileName)
	if not func then
		error(err, 0)
	end
	return func(...)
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

-- Without a window PoB's image handles say every image is 1 by 1 pixel, and the passive tree works the size of
-- its artwork into the connecting lines and the nodes. Give the handles the real sizes, so that the tree this
-- engine describes (Ext/Engine/Tree) is the tree PoB draws. Texture files carry their size in the name
-- ("skills_128_128_BC1.dds.zst"); PNG files in their header.
local function imageSize(fileName)
	local width, height = fileName:match("_(%d+)_(%d+)_%w+%.dds%.zst$")
	if width then
		return tonumber(width), tonumber(height)
	end
	if fileName:lower():match("%.png$") then
		local file = io.open(fileName, "rb")
		if file then
			local header = file:read(24)
			file:close()
			if header and #header == 24 and header:sub(2, 4) == "PNG" then
				local a, b, c, d, e, f, g, h = header:byte(17, 24)
				return ((a * 256 + b) * 256 + c) * 256 + d, ((e * 256 + f) * 256 + g) * 256 + h
			end
		end
	end
	return 1, 1
end
local function giveImagesTheirSize()
	local handleClass = getmetatable(NewImageHandle()).__index
	function handleClass:Load(fileName)
		self.valid = true
		self.fileName = fileName
		self.width, self.height = imageSize(fileName)
	end
	function handleClass:ImageSize()
		return self.width or 1, self.height or 1
	end
end

-- HeadlessWrapper defines the image handles itself (_SimpleGraphic.def.lua) and then loads PoB, tree included,
-- so the sizes go in between the two.
local realDofile = loadAndRun
function dofile(fileName, ...)
	local results = { realDofile(fileName, ...) }
	if fileName == "_SimpleGraphic.def.lua" then
		giveImagesTheirSize()
	end
	return unpack(results)
end

-- When PoB fails to start, HeadlessWrapper prints the error and waits for Enter. Nobody is there to press it.
local realRead = io.read
io.read = function()
	return nil
end
local ok, err = pcall(realDofile, "HeadlessWrapper.lua")
io.read = realRead
dofile = realDofile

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
