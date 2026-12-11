local dkjson = require("dkjson")

local FIXTURE_DIR = "../spec/System/fixtures/LiveSync/"
local TIMELINE = { "char_base.json", "char_levelup.json", "char_gear.json", "char_gems.json" }

local function readFixture(name)
	local file = assert(io.open(FIXTURE_DIR .. name, "rb"))
	local text = file:read("*a")
	file:close()
	return text
end

local function loadFixture(name)
	local decoded, _, err = dkjson.decode(readFixture(name))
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

describe("LiveSync CharModel", function()
	local CharModel = LoadModule("Ext/LiveSync/CharModel")

	describe("hash", function()
		it("is the same for a fetch that only differs in volatile data", function()
			local base = CharModel.Hash(CharModel.Normalize(loadFixture("char_base.json")))
			local noise = CharModel.Hash(CharModel.Normalize(loadFixture("char_noise.json")))
			assert.are.equal(40, #base)
			assert.are.equal(base, noise)
		end)

		it("changes at every timeline step", function()
			local seen = { }
			for _, name in ipairs(TIMELINE) do
				local hash = CharModel.Hash(CharModel.Normalize(loadFixture(name)))
				assert.is_nil(seen[hash], name .. " hashes like " .. tostring(seen[hash]))
				seen[hash] = name
			end
		end)

		it("accepts the response wrapper and the bare character alike", function()
			local wrapped = loadFixture("char_base.json")
			assert.are.equal(CharModel.Serialize(CharModel.Normalize(wrapped)), CharModel.Serialize(CharModel.Normalize(wrapped.character)))
		end)

		it("ignores name, league, realm, experience and metadata", function()
			local fixture = loadFixture("char_base.json")
			local before = CharModel.Hash(CharModel.Normalize(fixture))
			local char = fixture.character
			char.name = "Renamed"
			char.league = "Another League"
			char.realm = "pc"
			char.experience = 1
			char.current = true
			char.metadata = { version = "9.9.9" }
			char.id = string.rep("0", 64)
			assert.are.equal(before, CharModel.Hash(CharModel.Normalize(fixture)))
		end)

		it("sees a quality, corruption, rune or quest change", function()
			local base = CharModel.Hash(CharModel.Normalize(loadFixture("char_base.json")))
			local function hashWith(mutate)
				local fixture = loadFixture("char_base.json")
				mutate(fixture.character)
				return CharModel.Hash(CharModel.Normalize(fixture))
			end
			local function findItem(char, inventoryId)
				for _, item in ipairs(char.equipment) do
					if item.inventoryId == inventoryId then
						return item
					end
				end
			end
			assert.are_not.equal(base, hashWith(function(char)
				findItem(char, "Helm").properties[1].values[1][1] = "+20%"
			end))
			assert.are_not.equal(base, hashWith(function(char)
				findItem(char, "Belt").corrupted = true
			end))
			assert.are_not.equal(base, hashWith(function(char)
				findItem(char, "BodyArmour").socketedItems[1].baseType = "Glacial Rune"
			end))
			assert.are_not.equal(base, hashWith(function(char)
				table.insert(char.passives.quest_stats, "+20 to maximum [Life|Life]")
			end))
			assert.are_not.equal(base, hashWith(function(char)
				char.passives.skill_overrides["57710"].name = "Intelligence"
			end))
		end)
	end)

	describe("Normalize", function()
		it("tolerates missing sections", function()
			local inputs = { { }, { character = { } }, { name = "Bare", level = 5 }, "not a table",
				{ character = { level = 3, passives = { } } }, { passives = { hashes = { 1, 2 } }, skills = { { } }, equipment = { { } } } }
			for i = 0, #inputs do
				local model = CharModel.Normalize(inputs[i])
				assert.are.same({ }, model.items)
				assert.are.same({ }, model.jewels)
				assert.is_table(model.passives.hashes)
				assert.is_table(model.passives.weaponSet1)
				assert.is_table(model.passives.attributes)
				assert.is_table(model.passives.questStats)
				assert.are.equal(40, #CharModel.Hash(model))
			end
			local model = CharModel.Normalize({ passives = { hashes = { 5, 3, 3 } } })
			assert.are.same({ 3, 5 }, model.passives.hashes)
		end)

		it("keeps the character header", function()
			local model = CharModel.Normalize(loadFixture("char_base.json"))
			assert.are.equal("LiveSyncWitch", model.name)
			assert.are.equal("poe2", model.realm)
			assert.are.equal("Standard", model.league)
			assert.are.equal("Infernalist", model.class)
			assert.are.equal(60, model.level)
		end)

		it("maps inventory ids to PoB slot names", function()
			local model = CharModel.Normalize(loadFixture("char_base.json"))
			for _, slot in ipairs({ "Weapon 1", "Weapon 2", "Helmet", "Body Armour", "Gloves", "Boots", "Amulet",
				"Ring 1", "Ring 2", "Belt", "Flask 1", "Flask 2" }) do
				assert.is_table(model.items[slot], slot)
				assert.are.equal(slot, model.items[slot].slot)
			end
			assert.is_table(model.jewels["Jewel 14"])
			assert.are.equal("Weapon 1 Swap", CharModel.SlotKey("Weapon2"))
			assert.are.equal("Weapon 2 Swap", CharModel.SlotKey("Offhand2"))
			assert.are.equal("Charm 1", CharModel.SlotKey("Flask", 2))
			assert.are.equal("Chakra 2", CharModel.SlotKey("Chakra", 1))
			assert.is_nil(CharModel.SlotKey("MainInventory"))
			assert.is_nil(CharModel.SlotKey(nil))
		end)

		it("normalizes items with mods in object and string form", function()
			local model = CharModel.Normalize(loadFixture("char_base.json"))
			local items = model.items
			assert.are.equal("Doom Crown, Jade Tiara", items["Helmet"].label)
			assert.are.equal("Doom Crown", items["Helmet"].name)
			assert.are.equal("Jade Tiara", items["Helmet"].baseType)
			assert.are.equal("Rare", items["Helmet"].rarity)
			assert.are.equal(8, items["Helmet"].quality)
			assert.is_false(items["Helmet"].corrupted)
			assert.is_true(contains(items["Helmet"].mods, "+48 to maximum Life"))
			-- plain string mod next to ItemMod objects, and a fractured ItemMod
			assert.is_true(contains(items["Boots"].mods, "+25 to maximum Energy Shield"))
			assert.is_true(contains(items["Boots"].mods, "fractured: 30% increased Movement Speed"))
			assert.are.same({ "fractured" }, items["Boots"].flags)
			assert.is_true(contains(items["Amulet"].mods, "implicit: +12 to Intelligence"))
			assert.is_true(contains(items["Amulet"].mods, "desecrated: 15% increased Fire Damage"))
			assert.is_true(items["Gloves"].corrupted)
			assert.is_true(contains(items["Gloves"].mods, "enchant: 8% increased Cast Speed"))
			assert.are.same({ "Desert Rune" }, items["Body Armour"].runes)
			assert.is_true(contains(items["Body Armour"].mods, "rune: +14% to Fire Resistance"))
			assert.is_true(contains(items["Weapon 1"].mods, "granted: Grants Skill: Level 11 Mana Drain"))
			-- magic and normal items are labelled by their type line
			assert.are.equal("Undiluted Gargantuan Life Flask of the Distiller", items["Flask 1"].label)
			assert.are.equal("Gargantuan Life Flask", items["Flask 1"].baseType)
			assert.are.equal("Gargantuan Mana Flask", items["Flask 2"].label)
			-- mods are sorted
			local mods = items["Helmet"].mods
			for i = 2, #mods do
				assert.is_true(mods[i - 1] <= mods[i])
			end
		end)

		it("normalizes skills and their supports", function()
			local model = CharModel.Normalize(loadFixture("char_base.json"))
			assert.are.equal(3, #model.skills)
			local keys = { }
			for _, skill in ipairs(model.skills) do
				table.insert(keys, skill.key)
			end
			assert.are.same({ "Fireball", "Flame Wall", "Frostbolt" }, keys)
			local fireball = model.skills[1]
			assert.are.equal("Fireball", fireball.name)
			assert.is_false(fireball.support)
			assert.are.equal(14, fireball.level)
			assert.are.equal(10, fireball.quality)
			assert.are.equal(0, fireball.corruptLevel)
			assert.is_false(fireball.corrupted)
			assert.are.same({
				{ name = "Controlled Destruction", level = 1, quality = 0, corruptLevel = 0, corrupted = false },
				{ name = "Fire Penetration I", level = 1, quality = 0, corruptLevel = 0, corrupted = false },
				{ name = "Pierce I", level = 1, quality = 0, corruptLevel = 0, corrupted = false },
			}, fireball.supports)
		end)

		it("sees gem corruption that leaves the gem's own level alone", function()
			local function fireball(levelProps, corrupted)
				return { skills = { { typeLine = "Fireball", corrupted = corrupted, properties = levelProps } } }
			end
			local plain = CharModel.Normalize(fireball({ { name = "Level", values = { { "16", 0 } } } }))
			local corrupted = CharModel.Normalize(fireball({
				{ name = "Level", values = { { "17 (Max)", 0 } } },
				{ name = "", values = { { "16 Levels from Gem", 0 } } },
				{ name = "", values = { { "1 Level from Corruption", 0 } } },
			}, true))
			assert.are.equal(16, plain.skills[1].level)
			assert.are.equal(16, corrupted.skills[1].level)
			assert.are.equal(0, plain.skills[1].corruptLevel)
			assert.are.equal(1, corrupted.skills[1].corruptLevel)
			assert.is_true(corrupted.skills[1].corrupted)
			assert.are_not.equal(CharModel.Hash(plain), CharModel.Hash(corrupted))
			-- the corrupted flag alone, and a corruption level alone, each change the hash
			local flagOnly = CharModel.Normalize(fireball({ { name = "Level", values = { { "16", 0 } } } }, true))
			assert.are_not.equal(CharModel.Hash(plain), CharModel.Hash(flagOnly))
			local levelOnly = CharModel.Normalize(fireball({
				{ name = "Level", values = { { "15", 0 } } },
				{ name = "", values = { { "16 Levels from Gem", 0 } } },
				{ name = "", values = { { "-1 Level from Corruption", 0 } } },
			}))
			assert.are.equal(-1, levelOnly.skills[1].corruptLevel)
			assert.are_not.equal(CharModel.Hash(plain), CharModel.Hash(levelOnly))
			-- corrupted supports too
			local function arc(supportCorrupted)
				return CharModel.Normalize({ skills = { { typeLine = "Arc", socketedItems = { { typeLine = "Fork", support = true, corrupted = supportCorrupted } } } } })
			end
			assert.is_true(arc(true).skills[1].supports[1].corrupted)
			assert.are_not.equal(CharModel.Hash(arc(false)), CharModel.Hash(arc(true)))
		end)

		it("reads the gem's own level when the API lists levels from gem and corruption", function()
			local model = CharModel.Normalize({ skills = { {
				typeLine = "Fireball",
				properties = {
					{ name = "Level", values = { { "17 (Max)", 0 } } },
					{ name = "", values = { { "16 Levels from Gem", 0 } } },
					{ name = "", values = { { "1 Level from Corruption", 0 } } },
					{ name = "Quality", values = { { "+23%", 1 } } },
				},
			} } })
			assert.are.equal(16, model.skills[1].level)
			assert.are.equal(23, model.skills[1].quality)
			assert.are.equal(1, model.skills[1].corruptLevel)
		end)

		it("keys duplicate skills by content, not by API order", function()
			local function fireball(level, support)
				return {
					typeLine = "Fireball",
					properties = { { name = "Level", values = { { tostring(level), 0 } } } },
					socketedItems = { { typeLine = support, support = true } },
				}
			end
			local a = CharModel.Normalize({ skills = { fireball(10, "Pierce I"), fireball(12, "Fork"), { typeLine = "Arc" } } })
			local b = CharModel.Normalize({ skills = { { typeLine = "Arc" }, fireball(12, "Fork"), fireball(10, "Pierce I") } })
			assert.are.equal(CharModel.Serialize(a), CharModel.Serialize(b))
			local keys = { }
			for _, skill in ipairs(a.skills) do
				table.insert(keys, skill.key)
			end
			assert.are.same({ "Arc", "Fireball", "Fireball #2" }, keys)
		end)

		it("normalizes passives", function()
			local passives = CharModel.Normalize(loadFixture("char_base.json")).passives
			assert.are.equal(49, #passives.hashes)
			for i = 2, #passives.hashes do
				assert.is_true(passives.hashes[i - 1] < passives.hashes[i])
			end
			assert.are.same({ 21560 }, passives.weaponSet1)
			assert.are.same({ 3472 }, passives.weaponSet2)
			assert.are.same({ }, passives.weaponSet3)
			assert.are.equal("Strength", passives.attributes["57710"])
			assert.are.equal("Dexterity", passives.attributes["34058"])
			assert.are.equal("Intelligence", passives.attributes["22419"])
			assert.is_true(contains(passives.questStats, "+30 to Spirit"))
			assert.is_true(contains(passives.questStats, "+10% to Cold Resistance"))
			assert.are.equal(5, #passives.questStats)
			assert.is_nil(passives.alternateAscendancy)
		end)

		it("strips GGG markup", function()
			assert.are.equal("+30 to Spirit", CharModel.CleanText("+30 to [Spirit|Spirit]"))
			assert.are.equal("Gain 10 Mana", CharModel.CleanText("Gain 10 [Mana]"))
			assert.are.equal("Doom Crown", CharModel.CleanText("<<set:MS>><<set:M>><<set:S>>Doom Crown"))
		end)
	end)

	describe("fixtures are importable", function()
		local Stats = LoadModule("Ext/LiveSync/Stats")
		for _, name in ipairs({ "char_base.json", "char_noise.json", "char_levelup.json", "char_gear.json", "char_gems.json" }) do
			it(name, function()
				newBuild()
				local char = loadFixture(name).character
				build.importTab.controls.charImportItemsClearItems.state = true
				build.importTab.controls.charImportItemsClearSkills.state = true
				build.importTab.controls.charImportTreeClearJewels.state = true
				build.importTab:ImportItemsAndSkills(char)
				-- PoB imports a character onto the latest tree. The fixtures are characters from the 0.x game, whose
				-- path doesn't reach the same nodes on the 1.0 tree, so they go onto the tree they were saved on.
				-- (busted gives each spec file its own globals, so PoB's are set through _G)
				local latest = _G.latestTreeVersion
				_G.latestTreeVersion = "0_5"
				local ok, err = pcall(build.importTab.ImportPassiveTreeAndJewels, build.importTab, char)
				_G.latestTreeVersion = latest
				assert(ok, err)
				runCallback("OnFrame")
				local output = build.calcsTab.mainOutput
				assert.is_true(output.Life > 0)
				assert.is_true(output.EnergyShield > 0)
				local stats = Stats.Extract(output)
				assert.is_true(stats.DPS > 0)
				assert.are.equal(char.level, build.characterLevel)
				assert.are.equal("Infernalist", build.spec.curAscendClassName)
				assert.is_not_nil(build.itemsTab.items[build.itemsTab.slots["Helmet"].selItemId])
				assert.is_not_nil(build.itemsTab.items[build.itemsTab.slots["Jewel 61419"].selItemId])
				assert.is_true(build.spec.allocNodes[61419] ~= nil)
			end)
		end
	end)
end)
