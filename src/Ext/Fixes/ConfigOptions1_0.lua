-- Path of Slop #66
--
-- Module: ConfigOptions1_0
-- Configuration options for conditions of the 1.0 ascendancies' passives that upstream's options don't cover
-- (upstream's 1.0 ones, "Are you in Stealth?" and the like, came with PoB 0.25.0). Modules/ConfigOptions.lua calls
-- this with its list of options; the new ones go into "When In Combat", after upstream's Stealth options.
-- The patterns that use them are in Ext/Fixes/ModParser1_0.lua. Take an option out when upstream adds its own for
-- the same condition, and change the pattern to upstream's name for it.
--
return function(configSettings)
	local options = {
		{ var = "conditionAmbushing", type = "check", label = "Is the Attack Ambushing?", ifCond = "Ambushing", tooltip = "An Attack is Ambushing if you use it while in Stealth and it breaks Stealth.", apply = function(val, modList, enemyModList)
			modList:NewMod("Condition:Ambushing", "FLAG", true, "Config", { type = "Condition", var = "Combat" })
		end },
		{ var = "multiplierKillstreak", type = "count", label = "Killstreak:", ifMult = "Killstreak", tooltip = "Killstreak grows with every enemy you kill in an area, and falls back to its highest milestone\nafter 8 seconds without a kill. The milestones PoB calculates:\n25: 15% more Evasion and Energy Shield\n100: Gain 5 Life on Opening Blow\n250: 8% increased Skill Speed\n400: Intimidate enemies in your Presence on kill (when you have Killed Recently)\n1000: Culling Strike against Unique Enemies, with 100% increased Culling Strike Threshold", apply = function(val, modList, enemyModList)
			modList:NewMod("Multiplier:Killstreak", "BASE", val, "Config", { type = "Condition", var = "Combat" })
		end },
	}

	-- After upstream's Stealth options if they are there, otherwise at the top of "When In Combat"
	local at
	for index, option in ipairs(configSettings) do
		if option.var == "conditionStealthBrokenRecently" then
			at = index + 1
			break
		elseif option.section == "When In Combat" and not at then
			at = index + 1
		end
	end
	at = at or #configSettings + 1
	for offset, option in ipairs(options) do
		table.insert(configSettings, at + offset - 1, option)
	end
end
