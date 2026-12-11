local dkjson = require("dkjson")

local FIXTURE_DIR = "../spec/System/fixtures/LiveSync/"

local function loadFixture(name)
	local file = assert(io.open(FIXTURE_DIR .. name, "rb"))
	local text = file:read("*a")
	file:close()
	local decoded, _, err = dkjson.decode(text)
	assert(decoded, err)
	return decoded
end

local function contains(list, value)
	for _, v in ipairs(list) do
		if v == value then
			return true
		end
	end
	return false
end

local function find(list, field, value)
	for _, v in ipairs(list) do
		if v[field] == value then
			return v
		end
	end
end

describe("LiveSync Diff", function()
	local CharModel = LoadModule("Ext/LiveSync/CharModel")
	local Diff = LoadModule("Ext/LiveSync/Diff")
	local models = { }
	local opts

	setup(function()
		for _, name in ipairs({ "base", "noise", "levelup", "gear", "gems" }) do
			models[name] = CharModel.Normalize(loadFixture("char_" .. name .. ".json"))
		end
		-- The fixtures are characters from the 0.x game, whose node ids name other nodes on the 1.0 tree
		local nodes = main:LoadTree("0_5").nodes
		opts = { nodeName = function(id)
			local node = nodes[id]
			return node and node.dn
		end }
	end)

	local function compute(a, b)
		return Diff.Compute(a and models[a], models[b], opts)
	end

	describe("Compute", function()
		it("marks the first snapshot as initial", function()
			local diff = compute(nil, "base")
			assert.is_true(diff.initial)
			assert.is_false(diff.empty)
			assert.are.same({ to = 60 }, diff.level)
			assert.are.same({ to = "Infernalist" }, diff.class)
			assert.are.equal(51, #diff.passivesAdded)
			assert.are.equal(13, #diff.items)
			for _, change in ipairs(diff.items) do
				assert.are.equal("added", change.kind)
			end
			assert.are.equal(3, #diff.skills)
			assert.are.same({ level = 60, class = "Infernalist", passives = 51, items = 12, jewels = 1, skills = 3 }, diff.current)
			-- an attribute node is named with its chosen attribute
			local attribute = find(diff.passivesAdded, "id", 57710)
			assert.are.equal("Attribute (Strength)", attribute.name)
			assert.are.equal("Strength", attribute.attribute)
		end)

		it("finds nothing between two fetches of the same build", function()
			local diff = compute("base", "noise")
			assert.is_false(diff.initial)
			assert.is_true(diff.empty)
			assert.is_nil(diff.level)
			assert.are.equal(0, #diff.items)
			assert.are.equal(0, #diff.skills)
		end)

		it("finds the level and the new passives", function()
			local diff = compute("base", "levelup")
			assert.is_false(diff.empty)
			assert.are.same({ from = 60, to = 61 }, diff.level)
			assert.is_nil(diff.class)
			assert.are.same({ { id = 51335, name = "Affliction Enforcer" }, { id = 58362, name = "Elemental Ailment Chance" } }, diff.passivesAdded)
			assert.are.same({ }, diff.passivesRemoved)
			assert.are.same({ }, diff.items)
			assert.are.same({ }, diff.skills)
		end)

		it("finds a swapped helmet and a modified ring", function()
			local diff = compute("levelup", "gear")
			assert.is_nil(diff.level)
			assert.are.equal(0, #diff.passivesAdded)
			assert.are.equal(2, #diff.items)
			local helmet, ring = diff.items[1], diff.items[2]
			assert.are.equal("Helmet", helmet.slot)
			assert.are.equal("swapped", helmet.kind)
			assert.are.equal("Doom Crown, Jade Tiara", helmet.from)
			assert.are.equal("Gale Crown, Desert Circlet", helmet.to)
			assert.are.equal("Ring 1", ring.slot)
			assert.are.equal("modified", ring.kind)
			assert.are.same({ "+15% to Chaos Resistance" }, ring.modsAdded)
			assert.are.same({ }, ring.modsRemoved)
			assert.are.equal("Woe Loop, Sapphire Ring", ring.from)
		end)

		it("finds the support swap, the gem level and the new skill", function()
			local diff = compute("gear", "gems")
			assert.are.equal(0, #diff.items)
			assert.are.equal(2, #diff.skills)
			local fireball = find(diff.skills, "name", "Fireball")
			assert.are.equal("changed", fireball.kind)
			assert.are.same({ "Fork" }, fireball.supportsAdded)
			assert.are.same({ "Pierce I" }, fireball.supportsRemoved)
			assert.are.equal(14, fireball.levelFrom)
			assert.are.equal(15, fireball.levelTo)
			assert.is_nil(fireball.qualityFrom)
			local solarOrb = find(diff.skills, "name", "Solar Orb")
			assert.are.equal("added", solarOrb.kind)
			assert.are.equal(10, solarOrb.levelTo)
			assert.are.same({ "Rapid Casting I" }, solarOrb.supportsAdded)
		end)

		it("goes backwards too", function()
			local diff = compute("gems", "base")
			assert.are.same({ from = 61, to = 60 }, diff.level)
			assert.are.equal(2, #diff.passivesRemoved)
			assert.are.equal("swapped", diff.items[1].kind)
			assert.are.same({ "+15% to Chaos Resistance" }, diff.items[2].modsRemoved)
			assert.are.equal("removed", find(diff.skills, "name", "Solar Orb").kind)
		end)

		it("falls back to #<id> for unknown node names", function()
			local diff = Diff.Compute(models.base, models.levelup)
			assert.are.equal("#51335", diff.passivesAdded[1].name)
		end)

		it("finds class, attribute, weapon set, quest, rune, quality and corruption changes", function()
			local a = CharModel.Normalize(loadFixture("char_base.json"))
			local fixture = loadFixture("char_base.json")
			local char = fixture.character
			char.class = "Blood Mage"
			char.passives.skill_overrides["57710"].name = "Intelligence"
			char.passives.specialisations.set1 = { 3472 }
			char.passives.specialisations.set2 = { 21560 }
			table.insert(char.passives.quest_stats, "+20 to maximum [Life|Life]")
			for _, item in ipairs(char.equipment) do
				if item.inventoryId == "BodyArmour" then
					item.socketedItems[1].baseType = "Glacial Rune"
				elseif item.inventoryId == "Belt" then
					item.corrupted = true
					item.properties = { { name = "Quality", values = { { "+20%", 1 } } } }
				end
			end
			local diff = Diff.Compute(a, CharModel.Normalize(fixture), opts)
			assert.are.same({ from = "Infernalist", to = "Blood Mage" }, diff.class)
			assert.are.same({ { id = 57710, name = "Attribute", from = "Strength", to = "Intelligence" } }, diff.attributeChanges)
			assert.are.equal(2, #diff.weaponSetChanges)
			assert.are.same({ "+20 to maximum Life" }, diff.questStatsAdded)
			local body = find(diff.items, "slot", "Body Armour")
			assert.are.equal("modified", body.kind)
			assert.are.same({ "Glacial Rune" }, body.runesAdded)
			assert.are.same({ "Desert Rune" }, body.runesRemoved)
			local belt = find(diff.items, "slot", "Belt")
			assert.are.equal(0, belt.qualityFrom)
			assert.are.equal(20, belt.qualityTo)
			assert.is_true(belt.corruptedTo)
			local summary = Diff.Summarize(diff)
			assert.is_truthy(summary.headline:find("Blood Mage", 1, true))
			assert.is_true(contains(summary.lines, "Class: Infernalist -> Blood Mage"))
			assert.is_true(contains(summary.lines, "Attribute: Strength -> Intelligence"))
			assert.is_true(contains(summary.lines, "Quest reward: +20 to maximum Life"))
			assert.is_true(contains(summary.lines, "Body Armour socketed: Glacial Rune"))
			assert.is_true(contains(summary.lines, "Belt quality: 0% -> 20%"))
			assert.is_true(contains(summary.lines, "Belt corrupted"))
			assert.is_true(contains(summary.lines, "Lightning Damage: weapon set 1 -> weapon set 2"))
			assert.is_truthy(summary.headline:find("tree respec", 1, true))
		end)

		it("finds support level and quality changes", function()
			local function arc(quality)
				return { typeLine = "Arc", properties = { { name = "Level", values = { { "5", 0 } } } }, socketedItems = { {
					typeLine = "Fork", support = true, properties = {
						{ name = "Level", values = { { "1", 0 } } },
						{ name = "Quality", values = { { "+" .. quality .. "%", 1 } } },
					},
				} } }
			end
			local diff = Diff.Compute(CharModel.Normalize({ skills = { arc(0) } }), CharModel.Normalize({ skills = { arc(20) } }))
			assert.are.equal(1, #diff.skills)
			assert.are.same({ { name = "Fork", levelFrom = 1, levelTo = 1, qualityFrom = 0, qualityTo = 20,
				corruptLevelFrom = 0, corruptLevelTo = 0, corruptedFrom = false, corruptedTo = false } }, diff.skills[1].supportsChanged)
			local summary = Diff.Summarize(diff)
			assert.are.same({ "Arc: Fork Lv 1/0% -> Lv 1/20%" }, summary.lines)
			assert.are.equal("Arc changed", summary.headline)
		end)

		it("reports gem corruption as a skill change", function()
			local plain = CharModel.Normalize({ skills = { {
				typeLine = "Fireball",
				properties = { { name = "Level", values = { { "16", 0 } } } },
				socketedItems = { { typeLine = "Fork", support = true } },
			} } })
			local corrupted = CharModel.Normalize({ skills = { {
				typeLine = "Fireball",
				corrupted = true,
				properties = {
					{ name = "Level", values = { { "17 (Max)", 0 } } },
					{ name = "", values = { { "16 Levels from Gem", 0 } } },
					{ name = "", values = { { "1 Level from Corruption", 0 } } },
				},
				socketedItems = { { typeLine = "Fork", support = true, corrupted = true } },
			} } })
			local diff = Diff.Compute(plain, corrupted)
			assert.is_false(diff.empty)
			assert.are.equal(1, #diff.skills)
			local change = diff.skills[1]
			assert.are.equal("changed", change.kind)
			assert.is_nil(change.levelFrom)
			assert.are.equal(0, change.corruptLevelFrom)
			assert.are.equal(1, change.corruptLevelTo)
			assert.is_false(change.corruptedFrom)
			assert.is_true(change.corruptedTo)
			assert.is_true(change.supportsChanged[1].corruptedTo)
			local summary = Diff.Summarize(diff)
			assert.are.equal("Fireball changed", summary.headline)
			assert.are.same({ "Fireball: corrupted, +1 level from corruption", "Fireball: Fork corrupted" }, summary.lines)
			-- and an added corrupted gem says so
			local added = Diff.Summarize(Diff.Compute(CharModel.Normalize({ }), corrupted))
			assert.is_true(contains(added.lines, "Skill added: Fireball (Lv 16, corrupted, +1 level from corruption) with Fork"))
		end)

		it("tells duplicate skills apart", function()
			local function fireball(level)
				return { typeLine = "Fireball", properties = { { name = "Level", values = { { tostring(level), 0 } } } } }
			end
			local a = CharModel.Normalize({ skills = { fireball(10) } })
			local b = CharModel.Normalize({ skills = { fireball(10), fireball(12) } })
			local diff = Diff.Compute(a, b)
			assert.are.equal(1, #diff.skills)
			assert.are.equal("added", diff.skills[1].kind)
			assert.are.equal("Fireball #2", diff.skills[1].key)
			assert.are.equal(12, diff.skills[1].levelTo)
		end)
	end)

	describe("Summarize", function()
		it("summarizes the initial snapshot", function()
			local summary = Diff.Summarize(compute(nil, "base"), nil, { DPS = 857.4, Life = 1148, FireResist = 68 })
			assert.are.equal("Initial snapshot: Lv 60 Infernalist, 51 passives, 13 items, 3 skills", summary.headline)
			assert.are.equal(summary.headline, summary.lines[1])
			assert.is_true(contains(summary.lines, "DPS 857.4"))
			assert.is_true(contains(summary.lines, "Life 1,148"))
			assert.is_true(contains(summary.lines, "Fire Resistance 68%"))
		end)

		it("says when nothing changed", function()
			local summary = Diff.Summarize(compute("base", "noise"))
			assert.are.equal("Lv 60 | no changes", summary.headline)
			assert.are.same({ "No build changes" }, summary.lines)
		end)

		it("summarizes a level up", function()
			local summary = Diff.Summarize(compute("base", "levelup"))
			assert.are.equal("Lv 61 | +2 passives", summary.headline)
			assert.are.same({ "Level 60 -> 61", "Passives +2: Affliction Enforcer, Elemental Ailment Chance" }, summary.lines)
		end)

		it("summarizes gear changes", function()
			local summary = Diff.Summarize(compute("levelup", "gear"))
			assert.are.equal("Lv 61 | Helmet swapped | Ring 1 modified", summary.headline)
			assert.are.same({
				"Helmet: Doom Crown, Jade Tiara -> Gale Crown, Desert Circlet",
				"Ring 1 gained: +15% to Chaos Resistance",
			}, summary.lines)
		end)

		it("summarizes gem changes", function()
			local summary = Diff.Summarize(compute("gear", "gems"))
			assert.are.equal("Lv 61 | Fireball changed | +1 skill", summary.headline)
			assert.are.same({
				"Fireball: Lv 14 -> 15",
				"Fireball: support added: Fork",
				"Fireball: support removed: Pierce I",
				"Skill added: Solar Orb (Lv 10) with Rapid Casting I",
			}, summary.lines)
		end)

		it("adds stat deltas to the lines and DPS to the headline", function()
			local prev = { DPS = 857.4, TotalEHP = 3747, Life = 1234, EnergyShield = 1591, FireResist = 75, Mana = 672 }
			local nextStats = { DPS = 977.3, TotalEHP = 4073, Life = 1300, EnergyShield = 1591, FireResist = 70, Mana = 634 }
			local summary = Diff.Summarize(compute("levelup", "gems"), prev, nextStats)
			assert.are.equal("Lv 61 | Helmet swapped | Ring 1 modified | Fireball changed | +1 skill | DPS +14.0%", summary.headline)
			assert.is_true(contains(summary.lines, "DPS 857.4 -> 977.3 (+119.9, +14.0%)"))
			assert.is_true(contains(summary.lines, "Effective Hit Pool 3,747 -> 4,073 (+326, +8.7%)"))
			assert.is_true(contains(summary.lines, "Life 1,234 -> 1,300 (+66)"))
			assert.is_true(contains(summary.lines, "Fire Resistance 75% -> 70% (-5%)"))
			assert.is_true(contains(summary.lines, "Mana 672 -> 634 (-38)"))
			for _, line in ipairs(summary.lines) do
				assert.is_nil(line:find("Energy Shield", 1, true), "unchanged stat listed: " .. line)
			end
			assert.are.equal(5, #summary.deltas)
		end)

		it("lists the stat changes of an otherwise empty diff", function()
			local summary = Diff.Summarize(compute("base", "noise"), { Life = 1148 }, { Life = 1160 })
			assert.are.equal("Lv 60 | stats changed", summary.headline)
			assert.are.same({ "No build changes", "Life 1,148 -> 1,160 (+12)" }, summary.lines)
		end)

		it("counts many item changes in the headline", function()
			local summary = Diff.Summarize(Diff.Compute(CharModel.Normalize({ level = 2 }), models.base, opts))
			assert.is_truthy(summary.headline:find("13 items changed", 1, true))
			assert.is_true(contains(summary.lines, "Helmet added: Doom Crown, Jade Tiara"))
		end)

		it("uses other separators when asked", function()
			local summary = Diff.Summarize(compute("levelup", "gear"), nil, nil, { sep = ", ", arrow = " => " })
			assert.are.equal("Lv 61, Helmet swapped, Ring 1 modified", summary.headline)
			assert.are.equal("Helmet: Doom Crown, Jade Tiara => Gale Crown, Desert Circlet", summary.lines[1])
		end)
	end)
end)

describe("LiveSync Stats", function()
	local Stats = LoadModule("Ext/LiveSync/Stats")

	it("lists the core stats", function()
		local keys = { }
		for _, entry in ipairs(Stats.LIST) do
			keys[entry.key] = entry
		end
		for _, key in ipairs({ "DPS", "TotalEHP", "Life", "EnergyShield", "Mana", "Spirit", "FireResist", "ColdResist",
			"LightningResist", "ChaosResist", "Armour", "Evasion" }) do
			assert.is_table(keys[key], key)
			assert.is_string(keys[key].label)
		end
		assert.is_true(keys.FireResist.percent)
	end)

	it("extracts DPS from FullDPS when there is one, otherwise CombinedDPS", function()
		assert.are.equal(1234.5, Stats.Extract({ FullDPS = 1234.5, CombinedDPS = 99 }).DPS)
		assert.are.equal(99.3, Stats.Extract({ FullDPS = 0, CombinedDPS = 99.34 }).DPS)
		assert.are.equal(99, Stats.Extract({ CombinedDPS = 99 }).DPS)
		local stats = Stats.Extract({ Life = 1148.4, FireResist = 75, Unrelated = 5, Mana = "x" })
		assert.are.equal(1148, stats.Life)
		assert.are.equal(75, stats.FireResist)
		assert.is_nil(stats.Unrelated)
		assert.is_nil(stats.Mana)
		assert.are.same({ }, Stats.Extract(nil))
	end)

	it("formats values", function()
		assert.are.equal("1,234", Stats.Format("Life", 1234))
		assert.are.equal("1,234,567", Stats.Format("Life", 1234567.4))
		assert.are.equal("12,345.6", Stats.Format("DPS", 12345.6))
		assert.are.equal("75%", Stats.Format("FireResist", 75))
		assert.are.equal("-30%", Stats.Format("ChaosResist", -30))
		assert.are.equal("+66", Stats.FormatDelta("Life", 66))
		assert.are.equal("-5%", Stats.FormatDelta("FireResist", -5))
		assert.are.equal("+12.3%", Stats.FormatPct(12.34))
		assert.are.equal("-", Stats.Format("Life", nil))
	end)

	it("lists only changed stats, with relative change and direction", function()
		local deltas = Stats.Deltas({ Life = 1000, Mana = 500, DPS = 0, Spirit = 30 }, { Life = 1100, Mana = 450, DPS = 120.5, Spirit = 30 })
		assert.are.equal(3, #deltas)
		local byKey = { }
		for _, d in ipairs(deltas) do
			byKey[d.key] = d
		end
		assert.are.equal(100, byKey.Life.delta)
		assert.are.equal(10, byKey.Life.pct)
		assert.is_true(byKey.Life.better)
		assert.is_false(byKey.Mana.better)
		assert.is_nil(byKey.DPS.pct)
		assert.is_true(byKey.DPS.better)
		assert.is_nil(byKey.Spirit)
		-- changes below the displayed precision are not changes
		assert.are.same({ }, Stats.Deltas({ Life = 1000.2, DPS = 10.01 }, { Life = 1000.4, DPS = 10.04 }))
		-- stats missing on one side are skipped
		assert.are.same({ }, Stats.Deltas({ Life = 1000 }, { Mana = 10 }))
		assert.are.same({ }, Stats.Deltas(nil, { Life = 1 }))
	end)

	it("respects lowerIsBetter", function()
		local list = { { key = "ManaCost", label = "Mana Cost", fmt = "d", lowerIsBetter = true } }
		local deltas = Stats.Deltas({ ManaCost = 30 }, { ManaCost = 20 }, list)
		assert.are.equal(1, #deltas)
		assert.is_true(deltas[1].better)
		assert.are.equal(-10, deltas[1].delta)
		assert.is_false(Stats.Deltas({ ManaCost = 20 }, { ManaCost = 30 }, list)[1].better)
	end)
end)
