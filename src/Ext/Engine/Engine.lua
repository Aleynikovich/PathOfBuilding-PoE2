-- Path of Building (fork)
--
-- Module: Engine
-- PoB as a calculation engine without a window: one JSON request in, one JSON answer out.
-- A host (the Rust engine pool in app/engine, or Ext/Engine/Stdio.lua as a child process) loads
-- HeadlessWrapper.lua, then this module, and calls Engine.Handle for every request.
--
-- Requests ("cmd"):
--   ping                                    -> { version }
--   load       { xml | file, name? }        -> { summary }     load a build from its XML
--   summary                                 -> { summary }
--   power.plan { slices, stat? }            -> { slices = { { id, ... }, ... } }
--   power.run  { ids, stat?, maxDepth?, cluster? } -> { nodes, powerMax, cluster? }
--   gc                                      -> { heapMB }      full garbage collection; send it while idle
-- Every answer has ok = true, or ok = false and error = "...".
-- JSON has no NaN or infinity: such numbers are left out of the answer.
--
local dkjson = require("dkjson")
local NodePower = LoadModule("Ext/Engine/NodePower")

local Engine = { NodePower = NodePower }

local SUMMARY_STATS = {
	"Life", "Mana", "EnergyShield", "Spirit", "Armour", "Evasion", "TotalEHP",
	"CombinedDPS", "FullDPS", "TotalDPS", "Str", "Dex", "Int",
}

local function jsonArray(list)
	return setmetatable(list, { __jsontype = "array" })
end

-- Drops NaN and infinities, which JSON can't carry, all the way down
local function finite(value)
	if type(value) == "number" then
		if value ~= value or value == math.huge or value == -math.huge then
			return nil
		end
	elseif type(value) == "table" then
		for key, item in pairs(value) do
			value[key] = finite(item)
		end
	end
	return value
end

local function requireBuild()
	if not build or not build.spec or not build.calcsTab or not build.calcsTab.mainOutput then
		error("no build is loaded", 0)
	end
end

function Engine.Summary()
	requireBuild()
	local output = build.calcsTab.mainOutput
	local stats = { }
	for _, stat in ipairs(SUMMARY_STATS) do
		stats[stat] = output[stat]
	end
	local allocated = 0
	for _ in pairs(build.spec.allocNodes) do
		allocated = allocated + 1
	end
	return {
		name = build.buildName,
		className = build.spec.curClassName,
		ascendancy = build.spec.curAscendClassName,
		level = build.characterLevel,
		allocatedNodes = allocated,
		stats = stats,
	}
end

local handlers = { }

handlers["ping"] = function()
	return { version = launch.versionNumber }
end

handlers["load"] = function(request)
	local xml = request.xml
	if not xml and request.file then
		local file, err = io.open(request.file, "r")
		if not file then
			error("can't read "..tostring(request.file)..": "..tostring(err), 0)
		end
		xml = file:read("*a")
		file:close()
	end
	if type(xml) ~= "string" or not xml:match("<PathOfBuilding2?[%s>]") then
		error("load needs the build's XML in 'xml' or its path in 'file'", 0)
	end
	launch.promptMsg = nil
	loadBuildFromXML(xml, request.name or "Build")
	if launch.promptMsg then
		-- PoB reports a build it can't load as an on-screen prompt
		local message = launch.promptMsg
		launch.promptMsg = nil
		error("PoB couldn't load the build: "..tostring(message), 0)
	end
	return { summary = Engine.Summary() }
end

handlers["summary"] = function()
	return { summary = Engine.Summary() }
end

handlers["power.plan"] = function(request)
	requireBuild()
	local sliceCount = tonumber(request.slices)
	if not sliceCount or sliceCount < 1 or sliceCount ~= math.floor(sliceCount) then
		error("power.plan needs 'slices', a whole number of at least 1", 0)
	end
	local slices = NodePower.Plan(build, sliceCount, request.stat)
	for index, ids in ipairs(slices) do
		slices[index] = jsonArray(ids)
	end
	return { slices = jsonArray(slices) }
end

handlers["power.run"] = function(request)
	requireBuild()
	if type(request.ids) ~= "table" then
		error("power.run needs 'ids', the node ids of one slice from power.plan", 0)
	end
	local result = NodePower.RunSlice(build, request.ids, {
		stat = request.stat,
		maxDepth = tonumber(request.maxDepth),
		cluster = request.cluster and true or false,
	})
	jsonArray(result.nodes)
	if result.cluster then
		jsonArray(result.cluster)
	end
	return result
end

-- A calculation run leaves a lot of garbage behind. Collecting it between runs, while nobody waits,
-- keeps LuaJIT's collector from stepping in during the next run.
handlers["gc"] = function()
	collectgarbage("collect")
	collectgarbage("collect")
	return { heapMB = collectgarbage("count") / 1024 }
end

-- Takes one JSON request, returns one JSON answer (a single line). Never raises.
function Engine.Handle(requestText)
	local ok, answer = xpcall(function()
		local request, _, err = dkjson.decode(requestText)
		if type(request) ~= "table" then
			error("the request isn't a JSON object: "..tostring(err), 0)
		end
		local handler = handlers[request.cmd]
		if not handler then
			error("unknown cmd '"..tostring(request.cmd).."'", 0)
		end
		local result = handler(request) or { }
		result.ok = true
		return result
	end, function(message)
		return tostring(message)
	end)
	if not ok then
		answer = { ok = false, error = answer }
	end
	return dkjson.encode(finite(answer))
end

return Engine
