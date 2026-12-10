-- Fork feature: Ext/Engine. The art map gives each item base, gem, rune and unique PoB knows the picture and size
-- the game's own tables give it, each support gem its icon in a support socket, and gems the tabs of the game's
-- Gemcutting window they are on; it refuses tables that don't match their layout instead of answering rubbish.
-- No game files here: the tables are written by the spec, laid out from the same Export/spec.lua, with made-up
-- names and values, and PoB's lists of bases, gems, skills, runes and uniques are swapped for made-up ones while it
-- runs.
describe("Engine game art", function()
	local dkjson = require("dkjson")
	local Engine
	local dir
	local written = { }
	local saved

	local SIZES = { Bool = 1, Int = 4, UInt16 = 2, UInt = 4, Interval = 8, Float = 4, String = 8, Enum = 4, ShortKey = 8, Key = 16 }
	local MARKER = ("\187"):rep(8)

	local function request(tbl)
		local text = Engine.Handle(dkjson.encode(tbl))
		return dkjson.decode(text), text
	end

	local function ok(tbl)
		local answer, text = request(tbl)
		assert.is_true(answer.ok, answer.error)
		return answer, text
	end

	local function refused(tbl)
		local answer = request(tbl)
		assert.is_false(answer.ok)
		return answer.error
	end

	-- Whether one of the map's problems has `text` in it
	local function says(map, text)
		for _, problem in ipairs(map.problems) do
			if problem:find(text, 1, true) then
				return true
			end
		end
		return false
	end

	local function uint32(value)
		return string.char(value % 256, math.floor(value / 256) % 256, math.floor(value / 65536) % 256, math.floor(value / 16777216) % 256)
	end

	local function uint64(value)
		return uint32(value)..uint32(0)
	end

	-- The columns of a table, as spec.lua lays them out
	local layouts = { }
	local function layout(name)
		if not layouts[name] then
			local chunk = assert(loadfile("Export/spec.lua"))
			setfenv(chunk, { })
			local columns = { }
			for _, column in ipairs(chunk()[name]) do
				table.insert(columns, { name = column.name, type = column.type, list = column.list, size = column.list and 16 or SIZES[column.type] })
			end
			layouts[name] = columns
		end
		return layouts[name]
	end

	local function specWidth(name)
		local width = 0
		for _, column in ipairs(layout(name)) do
			width = width + column.size
		end
		return width
	end

	-- A datc64 table from rows of { column = value }: a string for a String column, a number for an Int, a row number
	-- (from 0) for a key, true or false for a Bool, a list of row numbers (false for no row) for a list of keys, or
	-- { count, at } for a list as the row holds it. `extra` bytes are added to each row, or rows are cut to `width`.
	local function tableBytes(name, rows, options)
		options = options or { }
		local variable = { MARKER }
		local variableSize = #MARKER
		local function addVariable(bytes)
			local offset = variableSize
			table.insert(variable, bytes)
			variableSize = variableSize + #bytes
			return offset
		end
		local function addString(text)
			return addVariable(convertUTF8to16(text).."\0\0\0\0")
		end
		local out = { uint32(#rows) }
		for _, row in ipairs(rows) do
			local parts = { }
			for _, column in ipairs(layout(name)) do
				local value = row[column.name]
				local bytes
				if column.list and value and value.at then
					bytes = uint64(value.count)..uint64(value.at)
				elseif column.list then
					local values = { }
					for index, item in ipairs(value or { }) do
						assert(column.type == "Key" or column.type == "ShortKey", "only lists of keys are written")
						values[index] = item and (uint64(item)..("\0"):rep(SIZES[column.type] - 8)) or ("\254"):rep(SIZES[column.type])
					end
					bytes = uint64(#values)..uint64(addVariable(table.concat(values)))
				elseif column.type == "String" then
					bytes = uint64(addString(value or ""))
				elseif column.type == "Int" or column.type == "UInt" then
					bytes = uint32(value or 0)
				elseif column.type == "Key" or column.type == "ShortKey" then
					bytes = value and (uint64(value)..("\0"):rep(column.size - 8)) or ("\254"):rep(column.size)
				elseif column.type == "Bool" then
					bytes = value and "\1" or "\0"
				else
					bytes = ("\0"):rep(column.size)
				end
				table.insert(parts, bytes)
			end
			local bytes = table.concat(parts)
			if options.width then
				bytes = bytes:sub(1, options.width)
			elseif options.extra then
				-- Columns the game added that spec.lua doesn't know yet, some of them 0xBB like the marker
				bytes = bytes..("\187\187\187\187\187\187\187\1"):rep(math.ceil(options.extra / 8)):sub(1, options.extra)
			end
			table.insert(out, bytes)
		end
		return table.concat(out)..table.concat(variable)
	end

	local function writeFile(name, bytes)
		local path = dir.."/"..name..".datc64"
		local file = assert(io.open(path, "wb"))
		file:write(bytes)
		file:close()
		written[path] = true
	end

	local function writeTable(name, rows, options)
		writeFile(name, tableBytes(name, rows, options))
	end

	-- Made-up game tables: two bases PoB knows and one it doesn't, a gem, two runes (one with an ö and spaces around
	-- its name, like the game has), a unique with two pictures, one with only alternate art and one with both. The
	-- Gemcutting window has three tabs; the active gem is on two of them (its list names one twice and has a key to
	-- no row), a support with an icon and one without on one, and a third gem on none. A gem and a support PoB doesn't
	-- know are in the gem tables too.
	local function writeTables(options)
		options = options or { }
		local wandVisual = options.wandVisual or 2
		if options.wandNoArt then
			wandVisual = nil
		end
		writeTable("itemvisualidentity", {
			{ Id = "MadeUpBody1", DDSFile = "Art/2DItems/MadeUp/Body1.dds" },
			{ Id = "MadeUpGem1", DDSFile = "Art/2DItems/MadeUp/Gems/Spark.dds" },
			{ Id = "MadeUpWand1", DDSFile = options.wandArt or "Art/2DItems/MadeUp/Wand1.dds" },
			{ Id = "MadeUpRune1", DDSFile = "Art/2DItems/MadeUp/Runes/Testing.dds" },
			{ Id = "MadeUpUnique1_a", DDSFile = "Art/2DItems/MadeUp/Uniques/TwofoldA.dds" },
			{ Id = "MadeUpUnique1_b", DDSFile = "Art/2DItems/MadeUp/Uniques/TwofoldB.dds" },
			{ Id = "MadeUpUnique2", DDSFile = "Art/2DItems/MadeUp/Uniques/OnlyAlternate.dds" },
			{ Id = "MadeUpUnique3", DDSFile = "Art/2DItems/MadeUp/Uniques/Plain.dds" },
			{ Id = "MadeUpUnique3Alt", DDSFile = "Art/2DItems/MadeUp/Uniques/PlainAlternate.dds" },
			{ Id = "MadeUpRune2", DDSFile = "Art/2DItems/MadeUp/Runes/Soderberg.dds" },
		}, { extra = options.visualExtra })
		local unusedSize = options.falseMarker and 0xBBBBBBBB or 2
		local baseRows = {
			{ Id = "Metadata/MadeUp/Unused", Name = "Unused Thing", Width = unusedSize, Height = unusedSize, ItemVisualIdentityKey = 0 },
			{ Id = "Metadata/MadeUp/Wand1", Name = "Made-up Wand", Width = options.wandWidth or 1, Height = 3, ItemVisualIdentityKey = wandVisual },
			{ Id = "Metadata/MadeUp/Body1", Name = "Made-up Robe", Width = 2, Height = 3, ItemVisualIdentityKey = 0 },
			{ Id = "Metadata/MadeUp/Gems/Spark", Name = "Made-up Spark", Width = 1, Height = 1, ItemVisualIdentityKey = 1 },
			{ Id = "Metadata/Items/SoulCores/MadeUpRune1", Name = "Rune of Testing", Width = 1, Height = 1, ItemVisualIdentityKey = 3 },
			{ Id = "Metadata/Items/SoulCores/MadeUpRune2", Name = " Rune of S\195\182derberg ", Width = 1, Height = 1, ItemVisualIdentityKey = 9 },
			{ Id = "Metadata/Items/SoulCores/MadeUpRune3DNT", Name = "Rune of Testing DNT", Width = 1, Height = 1, ItemVisualIdentityKey = 0 },
			{ Id = "Metadata/MadeUp/Gems/SupportEcho", Name = "Made-up Echo", Width = 1, Height = 1, ItemVisualIdentityKey = 1 },
			{ Id = "Metadata/MadeUp/Gems/SupportQuiet", Name = "Made-up Quiet", Width = 1, Height = 1, ItemVisualIdentityKey = 1 },
			{ Id = "Metadata/MadeUp/Gems/Untabbed", Name = "Made-up Untabbed", Width = 1, Height = 1, ItemVisualIdentityKey = 1 },
		}
		if options.falseMarker then
			-- 12 rows: the first row's 0xBB bytes are where 12 rows of 2 bytes would end
			table.insert(baseRows, { Id = "Metadata/MadeUp/Filler1", Width = 1, Height = 1 })
			table.insert(baseRows, { Id = "Metadata/MadeUp/Filler2", Width = 1, Height = 1 })
		end
		writeTable("baseitemtypes", baseRows, { extra = options.baseExtra, width = options.baseWidth })
		writeTable("skillcraftingdata", {
			{ Id = "MadeUpClassA", Name = "Made-up Edge", Icon = options.tabIcon or "Art/2DArt/UIImages/MadeUp/TabIconEdge", ListBackground = "Art/2DArt/UIImages/MadeUp/TabListEdge" },
			{ Id = "MadeUpClassB", Name = "Made-up Echoes", Icon = "Art/2DArt/UIImages/MadeUp/TabIconEchoes", ListBackground = "Art/2DArt/UIImages/MadeUp/TabListEchoes" },
			{ Id = "MadeUpClassC", Name = "Made-up Sparks", Icon = "Art/2DArt/UIImages/MadeUp/TabIconSparks", ListBackground = "Art/2DArt/UIImages/MadeUp/TabListSparks" },
		})
		writeTable("skillgems", {
			{ BaseItemType = 0, CraftingTypes = { 1 } },
			{ BaseItemType = 3, CraftingTypes = options.sparkTabs or { 2, false, 0, 2 } },
			{ BaseItemType = 7, CraftingTypes = { 1 } },
			{ BaseItemType = 8, CraftingTypes = { 1 } },
			{ BaseItemType = 9, CraftingTypes = { } },
		}, { extra = options.gemExtra })
		writeTable("supportgems", {
			{ SkillGem = 0, DDS = "Art/2DArt/SkillIcons/Support/MadeUpUnused.dds" },
			{ SkillGem = options.echoGem or 2, DDS = options.echoIcon or "Art/2DArt/SkillIcons/Support/MadeUpEcho.dds" },
			{ SkillGem = 3, DDS = "" },
		})
		writeTable("words", {
			{ Text = "Not this one", Text2 = "Twofold Made-up" },
			{ Text2 = "Alternate Made-up" },
			{ Text2 = "Pl\195\164in Made-up" },
		})
		writeTable("uniquestashlayout", {
			{ WordsKey = 0, ItemVisualIdentity = 4 },
			{ WordsKey = 0, ItemVisualIdentity = 5 },
			{ WordsKey = 1, ItemVisualIdentity = 6, IsAlternateArt = true },
			{ WordsKey = 2, ItemVisualIdentity = 8, IsAlternateArt = true },
			{ WordsKey = 2, ItemVisualIdentity = 7 },
		})
	end

	before_each(function()
		Engine = LoadModule("Ext/Engine/Engine")
		dir = os.tmpname()
		os.remove(dir)
		os.execute('mkdir -p "'..dir..'"')
		saved = { itemBases = data.itemBases, gems = data.gems, skills = data.skills, runes = data.itemMods.Runes, uniques = data.uniques }
		data.itemBases = {
			["Metadata/MadeUp/Wand1"] = { name = "Made-up Wand" },
			["Metadata/MadeUp/Body1"] = { name = "Made-up Robe" },
			["Metadata/MadeUp/NotInTheGame"] = { name = "Made-up Ghost" },
		}
		data.gems = {
			["Metadata/MadeUp/Gems/SparkGem"] = { name = "Made-up Spark", gameId = "Metadata/MadeUp/Gems/Spark", grantedEffect = { } },
			["Metadata/MadeUp/Gems/EchoGem"] = { name = "Made-up Echo", gameId = "Metadata/MadeUp/Gems/SupportEcho", grantedEffect = { support = true } },
			["Metadata/MadeUp/Gems/QuietGem"] = { name = "Made-up Quiet", gameId = "Metadata/MadeUp/Gems/SupportQuiet", grantedEffect = { support = true } },
			["Metadata/MadeUp/Gems/UntabbedGem"] = { name = "Made-up Untabbed", gameId = "Metadata/MadeUp/Gems/Untabbed", grantedEffect = { } },
		}
		-- Two skills share an icon, a support has none
		data.skills = {
			MadeUpSpark = { icon = "Art/2DArt/SkillIcons/MadeUpSpark.dds" },
			MadeUpSparkAgain = { icon = "Art/2DArt/SkillIcons/MadeUpSpark.dds" },
			MadeUpBolt = { icon = "Art/2DArt/SkillIcons/MadeUpBolt.dds" },
			MadeUpEcho = { support = true, icon = "" },
			MadeUpPassive = { },
		}
		data.itemMods.Runes = {
			["Rune of Testing"] = { },
			["Rune of Soderberg"] = { },
		}
		data.uniques = {
			wand = { "Twofold Made-up\nMade-up Wand\n+1 to Testing", "Rarity: Unique\nPl\195\164in Made-up\nMade-up Wand" },
			ring = { "\nAlternate Made-up\nMade-up Ring" },
		}
	end)

	after_each(function()
		data.itemBases, data.gems, data.skills, data.itemMods.Runes, data.uniques = saved.itemBases, saved.gems, saved.skills, saved.runes, saved.uniques
		for path in pairs(written) do
			os.remove(path)
		end
		written = { }
		os.remove(dir)
	end)

	it("names the tables it reads, each of them laid out in spec.lua", function()
		local tables = ok({ cmd = "gameart.tables" }).tables
		assert.are.same({ "baseitemtypes", "itemvisualidentity", "uniquestashlayout", "words", "skillgems", "skillcraftingdata", "supportgems" }, tables)
		for _, name in ipairs(tables) do
			assert.is_true(#layout(name) > 0, name)
		end
	end)

	it("gives each base, gem and rune its size and art, and each unique its pictures", function()
		writeTables()
		local map = ok({ cmd = "gameart.map", dir = dir }).map
		assert.are.same({ 1, 3, "Art/2DItems/MadeUp/Wand1.dds" }, map.bases["Metadata/MadeUp/Wand1"])
		assert.are.same({ 2, 3, "Art/2DItems/MadeUp/Body1.dds" }, map.bases["Metadata/MadeUp/Body1"])
		assert.are.same({ 1, 1, "Art/2DItems/MadeUp/Gems/Spark.dds" }, map.bases["Metadata/MadeUp/Gems/Spark"])
		-- Only what PoB knows: not the base it doesn't have, not the rune marked DNT
		assert.is_nil(map.bases["Metadata/MadeUp/Unused"])
		assert.is_nil(map.bases["Metadata/Items/SoulCores/MadeUpRune3DNT"])
		-- Runes by the name PoB gives them: o for ö, no spaces around it
		assert.are.same({ ["Rune of Testing"] = "Metadata/Items/SoulCores/MadeUpRune1", ["Rune of Soderberg"] = "Metadata/Items/SoulCores/MadeUpRune2" }, map.runes)
		assert.are.same({ 1, 1, "Art/2DItems/MadeUp/Runes/Testing.dds" }, map.bases["Metadata/Items/SoulCores/MadeUpRune1"])
		assert.are.same({ 1, 1, "Art/2DItems/MadeUp/Runes/Soderberg.dds" }, map.bases["Metadata/Items/SoulCores/MadeUpRune2"])
		-- Uniques by Words.Text2, all their pictures in the table's order; alternate art only when there's nothing else
		assert.are.same({ "Art/2DItems/MadeUp/Uniques/TwofoldA.dds", "Art/2DItems/MadeUp/Uniques/TwofoldB.dds" }, map.uniques["Twofold Made-up"])
		assert.are.same({ "Art/2DItems/MadeUp/Uniques/OnlyAlternate.dds" }, map.uniques["Alternate Made-up"])
		assert.are.same({ "Art/2DItems/MadeUp/Uniques/Plain.dds" }, map.uniques["Pl\195\164in Made-up"])
		assert.is_nil(map.uniques["Not this one"])
		assert.are.same({
			bases = { found = 2, missing = 1 },
			gems = { found = 4, missing = 0 },
			runes = { found = 2, missing = 0 },
			uniques = { found = 3, missing = 0 },
			gemTabs = { found = 3, missing = 1 },
			supports = { found = 1, missing = 1 },
		}, map.counts)
		assert.are.equal(1, #map.problems)
		assert.is_truthy(map.problems[1]:find("1 of PoB's item bases are not in baseitemtypes: Metadata/MadeUp/NotInTheGame.", 1, true))
	end)

	it("gives the Gemcutting window's tabs, the tabs each gem is on and each support's icon", function()
		writeTables()
		local map = ok({ cmd = "gameart.map", dir = dir }).map
		-- Every tab in the table's order, its pictures named as the game names them
		assert.are.same({
			{ id = "MadeUpClassA", name = "Made-up Edge", icon = "Art/2DArt/UIImages/MadeUp/TabIconEdge", background = "Art/2DArt/UIImages/MadeUp/TabListEdge" },
			{ id = "MadeUpClassB", name = "Made-up Echoes", icon = "Art/2DArt/UIImages/MadeUp/TabIconEchoes", background = "Art/2DArt/UIImages/MadeUp/TabListEchoes" },
			{ id = "MadeUpClassC", name = "Made-up Sparks", icon = "Art/2DArt/UIImages/MadeUp/TabIconSparks", background = "Art/2DArt/UIImages/MadeUp/TabListSparks" },
		}, map.tabs)
		-- Indexes into the tabs in the order of the gem's list, each once, without the key to no row; not the gem on no
		-- tab, nor the gem PoB doesn't know
		assert.are.same({
			["Metadata/MadeUp/Gems/Spark"] = { 2, 0 },
			["Metadata/MadeUp/Gems/SupportEcho"] = { 1 },
			["Metadata/MadeUp/Gems/SupportQuiet"] = { 1 },
		}, map.gemTabs)
		-- PoB's supports the game gives an icon: not the one with none, nor the support PoB doesn't know
		assert.are.same({ ["Metadata/MadeUp/Gems/SupportEcho"] = "Art/2DArt/SkillIcons/Support/MadeUpEcho.dds" }, map.supports)
		-- The skills' icons, each once
		assert.are.same({ "Art/2DArt/SkillIcons/MadeUpBolt.dds", "Art/2DArt/SkillIcons/MadeUpSpark.dds" }, map.icons)
	end)

	it("says which of PoB's gems the gem tables lack, and leaves out pictures that aren't the game's", function()
		data.gems["Metadata/MadeUp/Gems/RobeGem"] = { name = "Made-up Robe Gem", gameId = "Metadata/MadeUp/Body1", grantedEffect = { } }
		data.skills.MadeUpOdd = { icon = "SkillIcons/MadeUpOdd.png" }
		-- The support with an icon points to another gem's row, which leaves it out of supportgems
		writeTables({ echoGem = 4, tabIcon = "Textures/MadeUp/TabIconEdge.png" })
		local map = ok({ cmd = "gameart.map", dir = dir }).map
		assert.is_true(says(map, "1 of PoB's gems are not in skillgems: Made-up Robe Gem (Metadata/MadeUp/Body1)."))
		assert.is_true(says(map, "1 of PoB's support gems are not in supportgems: Made-up Echo (Metadata/MadeUp/Gems/SupportEcho)."))
		assert.is_true(says(map, "1 pictures of tabs in skillcraftingdata are not an Art/... name and are left out: MadeUpClassA icon ('Textures/MadeUp/TabIconEdge.png')."))
		assert.is_true(says(map, "1 of PoB's skill icons are not an Art/....dds path and are left out: MadeUpOdd ('SkillIcons/MadeUpOdd.png')."))
		-- The tab stays where it is, without the picture
		assert.are.same({ id = "MadeUpClassA", name = "Made-up Edge", icon = "", background = "Art/2DArt/UIImages/MadeUp/TabListEdge" }, map.tabs[1])
		assert.are.equal(3, #map.tabs)
		assert.are.same({ }, map.supports)
		assert.are.same({ found = 3, missing = 2 }, map.counts.gemTabs)
		assert.are.same({ found = 0, missing = 2 }, map.counts.supports)
		assert.are.same({ "Art/2DArt/SkillIcons/MadeUpBolt.dds", "Art/2DArt/SkillIcons/MadeUpSpark.dds" }, map.icons)
		-- An icon in supportgems that isn't an art path
		writeTables({ echoIcon = "Art/2DArt/SkillIcons/../MadeUpEcho.dds" })
		map = ok({ cmd = "gameart.map", dir = dir }).map
		assert.is_true(says(map, "1 icons in supportgems are not an Art/....dds path and are left out: Made-up Echo (Metadata/MadeUp/Gems/SupportEcho) 'Art/2DArt/SkillIcons/../MadeUpEcho.dds'."))
		assert.are.same({ }, map.supports)
	end)

	it("leaves out only the gem maps when a table of theirs is missing or can't be trusted, and says why", function()
		local cases = {
			{ remove = "supportgems", said = "the game table supportgems.datc64 is missing from "..dir },
			{ options = { sparkTabs = { count = 3, at = 1000000 } }, said = "the game table skillgems.datc64 can't be trusted: its column CraftingTypes points outside its variable data" },
			{ options = { sparkTabs = { count = 1, at = 0 } }, said = "the game table skillgems.datc64 can't be trusted: its column CraftingTypes points outside its variable data" },
			{ options = { sparkTabs = { 2, 7 } }, said = "the game table skillcraftingdata.datc64 can't be trusted: a key points to its row 7, but it has 3 rows" },
			{ options = { echoGem = 9 }, said = "the game table skillgems.datc64 can't be trusted: a key points to its row 9, but it has 5 rows" },
			{ cut = "skillgems", said = "the game table skillgems.datc64 can't be trusted: it is only 2 bytes long" },
		}
		for _, case in ipairs(cases) do
			writeTables(case.options)
			if case.remove then
				os.remove(dir.."/"..case.remove..".datc64")
			elseif case.cut then
				writeFile(case.cut, "\1\0")
			end
			local answer, text = ok({ cmd = "gameart.map", dir = dir })
			local map = answer.map
			assert.is_true(says(map, "The Gemcutting window's tabs, the tabs of each gem and the icons of support gems are left out: "..case.said), case.said)
			-- Everything else is there
			assert.are.same({ 1, 3, "Art/2DItems/MadeUp/Wand1.dds" }, map.bases["Metadata/MadeUp/Wand1"])
			assert.are.same({ found = 4, missing = 0 }, map.counts.gems)
			assert.are.equal(2, #map.icons)
			-- The gem maps are empty, in their shapes
			assert.is_truthy(text:find('"tabs":[]', 1, true), case.said)
			assert.is_truthy(text:find('"gemTabs":{}', 1, true), case.said)
			assert.is_truthy(text:find('"supports":{}', 1, true), case.said)
			assert.are.same({ found = 0, missing = 0 }, map.counts.gemTabs)
			assert.are.same({ found = 0, missing = 0 }, map.counts.supports)
		end
	end)

	it("leaves out the gem maps when spec.lua doesn't lay out a column of theirs, and fails without another table", function()
		-- A GameArt of its own, asked directly, pointed at a spec.lua written here
		local gameArt = LoadModule("Ext/Engine/GameArt")
		gameArt.SPEC = dir.."/spec.lua"
		-- spec.lua with only the tables read, after `change`
		local function writeSpec(change)
			local chunk = assert(loadfile("Export/spec.lua"))
			setfenv(chunk, { })
			local spec = chunk()
			change(spec)
			local out = { "return {" }
			for _, name in ipairs(gameArt.TABLES) do
				if spec[name] then
					table.insert(out, name.." = {")
					for _, column in ipairs(spec[name]) do
						table.insert(out, string.format("{ list = %s, name = %q, refTo = %q, type = %q },", tostring(column.list), column.name, column.refTo or "", column.type))
					end
					table.insert(out, "},")
				end
			end
			table.insert(out, "}")
			local file = assert(io.open(gameArt.SPEC, "wb"))
			file:write(table.concat(out, "\n"))
			file:close()
			written[gameArt.SPEC] = true
		end
		writeTables()
		writeSpec(function(spec)
			for index, column in ipairs(spec.skillcraftingdata) do
				if column.name == "Icon" then
					table.remove(spec.skillcraftingdata, index)
					break
				end
			end
		end)
		local map = gameArt.Map(dir)
		assert.is_true(says(map, "are left out: "..gameArt.SPEC.." has no column Icon in the table skillcraftingdata"))
		assert.are.same({ 1, 3, "Art/2DItems/MadeUp/Wand1.dds" }, map.bases["Metadata/MadeUp/Wand1"])
		assert.are.same({ }, map.tabs)
		writeSpec(function(spec)
			spec.words = nil
		end)
		local failed, err = pcall(gameArt.Map, dir)
		assert.is_false(failed)
		assert.are.equal(gameArt.SPEC.." has no layout for the table words", err)
	end)

	it("answers in the shapes the host reads", function()
		data.itemBases["Metadata/MadeUp/NotInTheGame"] = nil
		writeTables()
		local answer, text = ok({ cmd = "gameart.map", dir = dir })
		assert.is_truthy(text:find('"problems":[]', 1, true))
		assert.is_truthy(text:find('"Metadata/MadeUp/Wand1":[1,3,"Art/2DItems/MadeUp/Wand1.dds"]', 1, true))
		assert.is_truthy(text:find('"Twofold Made-up":["Art/2DItems/MadeUp/Uniques/TwofoldA.dds","Art/2DItems/MadeUp/Uniques/TwofoldB.dds"]', 1, true))
		assert.is_truthy(text:find('"tabs":[{', 1, true))
		assert.is_truthy(text:find('"Metadata/MadeUp/Gems/Spark":[2,0]', 1, true))
		assert.is_truthy(text:find('"supports":{"Metadata/MadeUp/Gems/SupportEcho":"Art/2DArt/SkillIcons/Support/MadeUpEcho.dds"}', 1, true))
		assert.is_truthy(text:find('"icons":["Art/2DArt/SkillIcons/MadeUpBolt.dds","Art/2DArt/SkillIcons/MadeUpSpark.dds"]', 1, true))
		-- Maps stay objects when nothing is in them
		data.itemMods.Runes = { }
		data.uniques = { }
		data.gems = { }
		answer, text = ok({ cmd = "gameart.map", dir = dir })
		assert.is_truthy(text:find('"runes":{}', 1, true))
		assert.is_truthy(text:find('"uniques":{', 1, true))
		assert.is_truthy(text:find('"gemTabs":{}', 1, true))
		assert.is_truthy(text:find('"supports":{}', 1, true))
		assert.are.same({ found = 0, missing = 0 }, answer.map.counts.runes)
		assert.are.same({ found = 0, missing = 0 }, answer.map.counts.supports)
	end)

	it("takes the width of the rows from the file, when the game added columns", function()
		writeTables()
		local expected = ok({ cmd = "gameart.map", dir = dir }).map
		writeTables({ visualExtra = 25, baseExtra = 9, gemExtra = 17 })
		assert.are.same(expected, ok({ cmd = "gameart.map", dir = dir }).map)
	end)

	it("doesn't take 0xBB bytes in a row for where the rows end", function()
		writeTables()
		local expected = ok({ cmd = "gameart.map", dir = dir }).map
		-- The Width and Height of a row PoB doesn't read are 0xBB, like the marker after the rows
		writeTables({ falseMarker = true })
		assert.are.same(expected, ok({ cmd = "gameart.map", dir = dir }).map)
	end)

	it("reads rows narrower than spec.lua says while the columns read fit, and says so", function()
		local needs = 0
		local offset = 0
		for _, column in ipairs(layout("baseitemtypes")) do
			if column.name == "ItemVisualIdentityKey" then
				needs = offset + column.size
			end
			offset = offset + column.size
		end
		assert.is_true(needs < specWidth("baseitemtypes"))
		writeTables({ baseWidth = needs })
		local map = ok({ cmd = "gameart.map", dir = dir }).map
		assert.are.same({ 1, 3, "Art/2DItems/MadeUp/Wand1.dds" }, map.bases["Metadata/MadeUp/Wand1"])
		local said = false
		for _, problem in ipairs(map.problems) do
			said = said or problem:find("baseitemtypes.datc64 has rows of "..needs.." bytes", 1, true) ~= nil
		end
		assert.is_true(said)
		-- One byte less and the key to the art doesn't fit
		writeTables({ baseWidth = needs - 1 })
		local err = refused({ cmd = "gameart.map", dir = dir })
		assert.is_truthy(err:find("baseitemtypes.datc64 can't be trusted", 1, true), err)
		assert.is_truthy(err:find("narrower than the "..needs, 1, true), err)
	end)

	it("fails when a table is missing", function()
		writeTables()
		os.remove(dir.."/words.datc64")
		written[dir.."/words.datc64"] = nil
		local err = refused({ cmd = "gameart.map", dir = dir })
		assert.are.equal("the game table words.datc64 is missing from "..dir, err)
		assert.is_truthy(refused({ cmd = "gameart.map" }):find("needs 'dir'", 1, true))
	end)

	it("fails when a table is cut short", function()
		writeTables()
		local whole = tableBytes("baseitemtypes", {
			{ Id = "Metadata/MadeUp/Wand1", Width = 1, Height = 3, ItemVisualIdentityKey = 2 },
			{ Id = "Metadata/MadeUp/Body1", Width = 2, Height = 3, ItemVisualIdentityKey = 0 },
		})
		-- In the rows: the variable data isn't where the rows end
		writeFile("baseitemtypes", whole:sub(1, 4 + specWidth("baseitemtypes") + 100))
		local err = refused({ cmd = "gameart.map", dir = dir })
		assert.is_truthy(err:find("baseitemtypes.datc64 can't be trusted", 1, true), err)
		-- In the strings: the first row's strings come first, so the cut leaves its Id whole and the second row's outside
		local firstId = #convertUTF8to16("Metadata/MadeUp/Wand1") + 4
		writeFile("baseitemtypes", whole:sub(1, 4 + 2 * specWidth("baseitemtypes") + 8 + firstId + 10))
		err = refused({ cmd = "gameart.map", dir = dir })
		assert.is_truthy(err:find("baseitemtypes.datc64 can't be trusted", 1, true), err)
		-- Short of even a row count
		writeTables()
		writeFile("words", "\1\0")
		err = refused({ cmd = "gameart.map", dir = dir })
		assert.is_truthy(err:find("words.datc64 can't be trusted", 1, true), err)
	end)

	it("fails when a key points past the end of another table", function()
		writeTables({ wandVisual = 99 })
		local err = refused({ cmd = "gameart.map", dir = dir })
		assert.is_truthy(err:find("itemvisualidentity.datc64 can't be trusted: a key points to its row 99, but it has 10 rows", 1, true), err)
	end)

	it("fails at once when a row count is too small, without trying every row width the file allows", function()
		writeTables()
		local rows = { }
		for index = 1, 100 do
			rows[index] = { Id = "MadeUpFiller"..index, DDSFile = "Art/2DItems/MadeUp/Filler"..index..".dds" }
		end
		-- 100 rows with a row count of 1: a single row as wide as all of them would fit the file
		writeFile("itemvisualidentity", uint32(1)..tableBytes("itemvisualidentity", rows):sub(5))
		-- itemvisualidentity is read a piece at a time; count the pieces
		local reads = 0
		local open = io.open
		finally(function()
			io.open = open
		end)
		io.open = function(path, mode)
			local file, err = open(path, mode)
			if not file or not path:find("itemvisualidentity", 1, true) then
				return file, err
			end
			return {
				seek = function(_, ...) return file:seek(...) end,
				read = function(_, ...) reads = reads + 1 return file:read(...) end,
				close = function() return file:close() end,
			}
		end
		local err = refused({ cmd = "gameart.map", dir = dir })
		-- A few thousand at most, where trying every width up to the size of the file is about 100,000
		assert.is_true(reads > 0 and reads < 10000, reads.." reads")
		assert.is_truthy(err:find("itemvisualidentity.datc64 can't be trusted: its variable data isn't where 1 rows of up to", 1, true), err)
	end)

	it("leaves out art that isn't an Art/....dds path, and says so", function()
		for _, art in ipairs({ "Textures/MadeUp/Wand1.png", "Art/2DItems/../../MadeUp.dds", "" }) do
			writeTables({ wandArt = art })
			local map = ok({ cmd = "gameart.map", dir = dir }).map
			assert.is_nil(map.bases["Metadata/MadeUp/Wand1"])
			assert.are.same({ 2, 3, "Art/2DItems/MadeUp/Body1.dds" }, map.bases["Metadata/MadeUp/Body1"])
			assert.are.same({ found = 1, missing = 2 }, map.counts.bases)
			local said = false
			for _, problem in ipairs(map.problems) do
				said = said or problem:find("1 pictures in itemvisualidentity are not an Art/....dds path and are left out: Metadata/MadeUp/Wand1", 1, true) ~= nil
			end
			assert.is_true(said, art)
		end
	end)

	it("leaves out a base with no picture or a size that can't be right, and says so", function()
		local cases = {
			{ options = { wandNoArt = true }, said = "1 bases have no picture in baseitemtypes and are left out: Metadata/MadeUp/Wand1." },
			{ options = { wandWidth = 0 }, said = "1 bases have a size in baseitemtypes that can't be right and are left out: Metadata/MadeUp/Wand1 (0 by 3)." },
			{ options = { wandWidth = 40 }, said = "Metadata/MadeUp/Wand1 (40 by 3)" },
			-- The host keeps bases up to 8 cells a side (app/src-tauri/src/gameart.rs)
			{ options = { wandWidth = 9 }, said = "Metadata/MadeUp/Wand1 (9 by 3)" },
		}
		for _, case in ipairs(cases) do
			writeTables(case.options)
			local map = ok({ cmd = "gameart.map", dir = dir }).map
			assert.is_nil(map.bases["Metadata/MadeUp/Wand1"])
			assert.are.same({ found = 1, missing = 2 }, map.counts.bases)
			local said = false
			for _, problem in ipairs(map.problems) do
				said = said or problem:find(case.said, 1, true) ~= nil
			end
			assert.is_true(said, case.said)
		end
	end)

	it("fails when none of PoB's bases are in the table", function()
		writeTables()
		data.itemBases = { ["Metadata/MadeUp/Elsewhere"] = { name = "Made-up Elsewhere" } }
		local err = refused({ cmd = "gameart.map", dir = dir })
		assert.is_truthy(err:find("none of PoB's 1 item bases are in baseitemtypes.datc64", 1, true), err)
	end)
end)
