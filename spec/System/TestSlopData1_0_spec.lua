-- Path of Slop #58: Path of Exile 2 1.0's skill gems, skills, stat descriptions and item bases, laid over PoB's own
-- from src/Ext/Data1_0. The 1.0 gems must be in PoB's gem list, and every one of them must go into a build and
-- calculate without an error.
describe("1.0 data", function()
	local NEW_GEMS = {
		"Viper Strike",
		"Shrapnel Trap",
		"Charged Slash",
		"Ethereal Knives",
		"Shroud",
		"Blade of Night",
		"Pestilent Volley",
	}

	local function gemByName(name)
		for gemId, gem in pairs(data.gems) do
			if gem.name == name and not gem.uniqueTriggered then
				return gemId, gem
			end
		end
	end

	before_each(function()
		newBuild()
	end)

	it("has the 1.0 gems", function()
		for _, name in ipairs(NEW_GEMS) do
			local gemId, gem = gemByName(name)
			assert.is_not_nil(gemId, name .. " is not in data.gems")
			assert.is_not_nil(gem.grantedEffect, name .. " has no skill")
			assert.are.equals(gemId, data.gemForBaseName[name:lower()])
		end
	end)

	it("calculates Viper Strike with a dagger", function()
		build.itemsTab:CreateDisplayItemFromRaw("New Item\nGlass Shank")
		build.itemsTab:AddDisplayItem()
		build.skillsTab:PasteSocketGroup("Viper Strike 1/0  1")
		build.mainSocketGroup = 1
		build.buildFlag = true
		runCallback("OnFrame")
		local output = build.calcsTab.mainOutput
		assert.are.equals("ViperStrikePlayer", build.calcsTab.mainEnv.player.mainSkill.activeEffect.grantedEffect.id)
		assert.is_true(output.TotalDPS > 0)
	end)
end)
