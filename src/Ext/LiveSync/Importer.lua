-- Live character sync: imports a character object (the API's `character`) into an open build.
-- Usage: local Importer = LoadModule("Ext/LiveSync/Importer", { Stats = Stats })
-- Importer.Apply(build, char) -> stats, xml
local deps = ...
local Stats = deps and deps.Stats or LoadModule("Ext/LiveSync/Stats")

local Importer = { }

-- Import tab options this module forces during an import, and their values.
local FORCED_OPTIONS = {
	{ "charImportTreeClearJewels", true },
	{ "charImportItemsClearSkills", true },
	{ "charImportItemsClearItems", true },
	{ "charImportItemsIgnoreWeaponSwap", false },
}

-- Recalculates the build synchronously, as buildMode:OnFrame does when buildFlag is set.
function Importer.Recalc(build)
	wipeGlobalCache()
	build.outputRevision = build.outputRevision + 1
	build.buildFlag = false
	build.calcsTab:BuildOutput()
	build:RefreshStatList()
	build.configTab.calcFunc, build.configTab.calcBase = build.calcsTab:GetMiscCalculator()
end

-- Replaces the build's items, skills, tree and jewels with the character's. Config and main skill state are kept.
function Importer.Apply(build, char)
	if type(char) == "table" and char.character then
		char = char.character
	end
	local controls = build.importTab.controls
	local saved = { }
	for _, option in ipairs(FORCED_OPTIONS) do
		local control = controls[option[1]]
		saved[option[1]] = control.state
		control.state = option[2]
	end
	local ok, err = pcall(function()
		-- Same order as HeadlessWrapper's loadBuildFromJSON
		build.importTab:ImportItemsAndSkills(char)
		build.importTab:ImportPassiveTreeAndJewels(char)
	end)
	for _, option in ipairs(FORCED_OPTIONS) do
		controls[option[1]].state = saved[option[1]]
	end
	if not ok then
		error(err, 0)
	end
	Importer.Recalc(build)
	local stats = Stats.Extract(build.calcsTab.mainOutput)
	local xml = build:SaveDB("LiveSync")
	return stats, xml
end

return Importer
