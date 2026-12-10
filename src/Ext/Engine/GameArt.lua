-- Path of Building (fork)
--
-- Module: Engine / GameArt
-- The art map: which picture each item base, gem, rune and unique has in the game, and how many inventory cells an
-- item takes, read from the game's own data tables. It also has what the game's Skills panel and Gemcutting window
-- draw: the icon of each support gem in a support socket, the window's tabs and the tabs each gem is on. The host
-- extracts the tables GameArt.TABLES names from the player's install into a folder, as <name>.datc64, and asks for
-- the map; nothing of the game is kept in the repo.
--
-- The layout of each table comes from upstream's Export/spec.lua, looked up by column name, so a column the game
-- adds arrives with an upstream sync. spec.lua is about 60,000 lines: it is loaded for the request and let go of
-- afterwards. The tables are read with a small reader of our own instead of upstream's Dat64File, which keeps its
-- specs and tables on PoB's main object (main.datSpecs, main.datFileByName), always reads whole files, and answers a
-- read past the end of a table with made-up values. Here a table that doesn't match its layout fails the request,
-- except one only the gem maps read (GEM_TABLES): that one costs only those maps, and the problems say why.
--
-- A datc64 file is a row count (4 bytes), the rows (all the same width), then the variable data (strings and
-- lists), which starts with eight 0xBB bytes. Strings are UTF-16, up to a code unit of zero; a string column holds an
-- offset into the variable data, a list column a count and an offset, a key column the number of a row in another
-- table.
--
local m_floor = math.floor
local m_max = math.max
local m_min = math.min
local t_insert = table.insert
local t_concat = table.concat
local t_sort = table.sort

local GameArt = { }

-- The map is made once per game version, by one engine that then stays up for hours. Compiled, the loops below left
-- about 5 MB of LuaJIT traces behind in that engine and were no faster (about 70 ms either way), so they stay
-- interpreted.
if jit then
	jit.off(true, true)
end

-- The tables gameart.map reads, by their names in spec.lua
GameArt.TABLES = { "baseitemtypes", "itemvisualidentity", "uniquestashlayout", "words", "skillgems", "skillcraftingdata", "supportgems" }

-- The tables only the gem maps (tabs, gemTabs, supports) read. One that is missing, damaged or not laid out in
-- spec.lua leaves those maps empty, not the pictures of every item.
local GEM_TABLES = { skillgems = true, skillcraftingdata = true, supportgems = true }

-- Where spec.lua is, from src/
GameArt.SPEC = "Export/spec.lua"

-- The columns read from each table, and what they must be. A key names the table it points into; a list is a list
-- of values of that type.
local READS = {
	baseitemtypes = {
		Id = { type = "String" },
		Name = { type = "String" },
		Width = { type = "Int" },
		Height = { type = "Int" },
		ItemVisualIdentityKey = { type = "Key", to = "itemvisualidentity" },
	},
	itemvisualidentity = {
		DDSFile = { type = "String" },
	},
	uniquestashlayout = {
		WordsKey = { type = "Key", to = "words" },
		ItemVisualIdentity = { type = "Key", to = "itemvisualidentity" },
		IsAlternateArt = { type = "Bool" },
	},
	words = {
		Text2 = { type = "String" },
	},
	-- The gems: the base each is, and the tabs of the Gemcutting window it is on
	skillgems = {
		BaseItemType = { type = "Key", to = "baseitemtypes" },
		CraftingTypes = { type = "Key", list = true, to = "skillcraftingdata" },
	},
	-- The tabs of the Gemcutting window, one per row in the window's order
	skillcraftingdata = {
		Id = { type = "String" },
		Name = { type = "String" },
		Icon = { type = "String" },
		ListBackground = { type = "String" },
	},
	-- The icon a support gem has in a support socket
	supportgems = {
		SkillGem = { type = "Key", to = "skillgems" },
		DDS = { type = "String" },
	},
}

-- Tables read from the first row to the last are read into memory in one go. The others are read row by row, only
-- the rows a key sends us to: itemvisualidentity alone is over 20 MB.
local WHOLE = { baseitemtypes = true, uniquestashlayout = true, skillgems = true, skillcraftingdata = true, supportgems = true }

-- Bytes per value of each column type, as upstream's Dat64File counts them. A list is a count and an offset.
local SIZES = { Bool = 1, Int = 4, UInt16 = 2, UInt = 4, Interval = 8, Float = 4, String = 8, Enum = 4, ShortKey = 8, Key = 16 }
local LIST_SIZE = 16
-- Column types that hold the same value as the type a read asks for
local SAME_TYPE = { Int = { Int = true, UInt = true }, Key = { Key = true, ShortKey = true }, String = { String = true }, Bool = { Bool = true } }

local MARKER = ("\187"):rep(8)
local NO_ROW = ("\254"):rep(8)
-- How much wider than spec.lua says a table's rows may be: room for 256 keys the game added that spec.lua doesn't
-- know yet (the widest table in spec.lua is about 1,000 bytes). Without a limit, a row count that is too small has the
-- search for the row width try every width up to the size of the file, one read each: half a minute for
-- itemvisualidentity.
local MOST_ADDED = 4096
local STRING_CHUNK = 256
local LONGEST_STRING = 65536

-- Soul cores, runes and the like are bases in this folder (Export/Bases/soulcore.txt)
local SOUL_CORES = "Metadata/Items/SoulCores/"

-- The host keeps bases of 1 to 8 cells a side (Maps::check in app/src-tauri/src/gameart.rs); the biggest in the game
-- is 2 by 4
local MOST_CELLS = 8

-- How many names a problem lists before it says "and N more"
local NAMES_LISTED = 20

local function jsonArray(list)
	return setmetatable(list, { __jsontype = "array" })
end

-- So that an empty map is {} in JSON, not []
local function jsonObject(map)
	return setmetatable(map, { __jsontype = "object" })
end

local function uint32(bytes, pos)
	local a, b, c, d = bytes:byte(pos, pos + 3)
	return a + b * 256 + c * 65536 + d * 16777216
end

-- The first code unit of zero in UTF-16 text (an even offset), as a position in the string
local function zeroCodeUnit(text)
	local at = 1
	while true do
		local found = text:find("\0\0", at, true)
		if not found or found % 2 == 1 then
			return found
		end
		at = found + 1
	end
end

-- The column offsets of one table in READS, from its columns in spec.lua. Fails when spec.lua lacks the table or a
-- column, gives a column a type we can't read it as, or a type whose size we don't know (every column before ours sets
-- our offset).
local function layoutOf(name, columns, reads)
	if type(columns) ~= "table" then
		error(GameArt.SPEC.." has no layout for the table "..name, 0)
	end
	-- elementSizes: the bytes of one value of each list read, in the variable data
	local layout = { width = 0, columns = { }, elementSizes = { }, needs = 0 }
	for _, column in ipairs(columns) do
		local size = column.list and LIST_SIZE or SIZES[column.type]
		if not size then
			error(GameArt.SPEC.." gives the column "..name.."."..tostring(column.name).." the type '"..tostring(column.type).."', whose size isn't known here", 0)
		end
		local read = reads[column.name]
		if read then
			if not column.list ~= not read.list or not SAME_TYPE[read.type][column.type] then
				error(GameArt.SPEC.." says "..name.."."..column.name.." is "..(column.list and "a list of " or "")..tostring(column.type)..", where "..(read.list and "a list of " or "a ")..read.type.." is read", 0)
			end
			if read.to and tostring(column.refTo):lower() ~= read.to then
				error(GameArt.SPEC.." says "..name.."."..column.name.." points into "..tostring(column.refTo)..", where "..read.to.." is read", 0)
			end
			-- A name given twice: the last one counts, as in upstream's Dat64File
			layout.columns[column.name] = layout.width
			layout.elementSizes[column.name] = column.list and SIZES[column.type] or nil
			layout.needs = math.max(layout.needs, layout.width + size)
		end
		layout.width = layout.width + size
	end
	for column in pairs(reads) do
		if not layout.columns[column] then
			error(GameArt.SPEC.." has no column "..column.." in the table "..name, 0)
		end
	end
	return layout
end

-- The layouts of the tables in READS, and why a table of GEM_TABLES has none (it fails the gem maps only)
local function loadLayouts()
	local chunk, err = loadfile(GameArt.SPEC)
	if not chunk then
		error("can't read the game's table layouts ("..GameArt.SPEC.."): "..tostring(err), 0)
	end
	-- It only builds a table; it gets nothing of the engine's
	setfenv(chunk, { })
	local ok, spec = pcall(chunk)
	if not ok or type(spec) ~= "table" then
		error("can't read the game's table layouts ("..GameArt.SPEC.."): "..tostring(ok and "it doesn't give a table" or spec), 0)
	end
	local layouts, unreadable = { }, { }
	for name, reads in pairs(READS) do
		local laid, layout = pcall(layoutOf, name, spec[name], reads)
		if laid then
			layouts[name] = layout
		elseif GEM_TABLES[name] then
			unreadable[name] = layout
		else
			error(layout, 0)
		end
	end
	return layouts, unreadable
end

local Table = { }
Table.__index = Table

local function openTable(dir, name, layout)
	local path = dir:gsub("[/\\]+$", "").."/"..name..".datc64"
	local file = io.open(path, "rb")
	if not file then
		error("the game table "..name..".datc64 is missing from "..dir, 0)
	end
	local tbl = setmetatable({ name = name, layout = layout, columns = layout.columns, size = file:seek("end") }, Table)
	if not tbl.size then
		file:close()
		error("can't read the game table "..path, 0)
	end
	if WHOLE[name] then
		file:seek("set", 0)
		tbl.raw = file:read("*a") or ""
		file:close()
		if #tbl.raw ~= tbl.size then
			error("can't read the game table "..path, 0)
		end
	else
		tbl.file = file
	end
	return tbl
end

function Table:Close()
	if self.file then
		self.file:close()
		self.file = nil
	end
end

function Table:Damaged(what)
	error("the game table "..self.name..".datc64 can't be trusted: "..what, 0)
end

-- `length` bytes from byte `pos` (counted from 0) of the file
function Table:Bytes(pos, length)
	if pos < 0 or pos + length > self.size then
		self:Damaged("a read at byte "..pos.." runs past its end (it is "..self.size.." bytes long)")
	end
	if self.raw then
		return self.raw:sub(pos + 1, pos + length)
	end
	self.file:seek("set", pos)
	local bytes = self.file:read(length)
	if not bytes or #bytes ~= length then
		self:Damaged("reading byte "..pos.." failed")
	end
	return bytes
end

-- Finds the rows and the variable data. The rows can be wider than spec.lua says, when the game added columns at the
-- end, so their width comes from where the variable data starts: the first row width at which its marker is there,
-- up to MOST_ADDED bytes wider than spec.lua says. The search starts at the width the columns read need, because the
-- rows' own bytes can look like the marker where narrower rows would end; narrower widths are tried only when no
-- other fits, to say that the rows are too narrow.
function Table:Measure(problems)
	if self.size < 12 then
		self:Damaged("it is only "..self.size.." bytes long")
	end
	self.rowCount = uint32(self:Bytes(0, 4), 1)
	local widest = self.layout.width + MOST_ADDED
	local rowSize
	if self.rowCount == 0 then
		rowSize = self:Bytes(4, 8) == MARKER and 0
	else
		local most = m_min(m_floor((self.size - 12) / self.rowCount), widest)
		local needs = m_max(self.layout.needs, 1)
		for _, range in ipairs({ { needs, most }, { 1, m_min(needs - 1, most) } }) do
			for width = range[1], range[2] do
				if self:Bytes(4 + self.rowCount * width, 8) == MARKER then
					rowSize = width
					break
				end
			end
			if rowSize then
				break
			end
		end
	end
	if not rowSize then
		self:Damaged("its variable data isn't where "..self.rowCount.." rows of up to "..widest.." bytes would end; its row count is wrong, it is cut short, or it isn't a datc64 table")
	end
	if rowSize < self.layout.needs and self.rowCount > 0 then
		self:Damaged("its rows are "..rowSize.." bytes wide, narrower than the "..self.layout.needs.." the columns read need ("..GameArt.SPEC.." doesn't match this game)")
	end
	if rowSize < self.layout.width and self.rowCount > 0 then
		t_insert(problems, self.name..".datc64 has rows of "..rowSize.." bytes, narrower than the "..self.layout.width.." "..GameArt.SPEC.." describes; the columns read still fit.")
	end
	self.rowSize = rowSize
	self.dataOffset = 4 + self.rowCount * rowSize
end

-- `index` (counted from 0), once it is known to be one of the table's rows: a key that points past the end of a table
-- means the tables can't be trusted
function Table:Check(index)
	if index < 0 or index >= self.rowCount then
		self:Damaged("a key points to its row "..index..", but it has "..self.rowCount.." rows (the tables don't come from one version of the game)")
	end
	return index
end

-- The bytes of row `index` (counted from 0) that hold the columns read
function Table:Row(index)
	self:Check(index)
	return self:Bytes(4 + index * self.rowSize, self.layout.needs)
end

function Table:Int(row, column)
	local value = uint32(row, self.columns[column] + 1)
	return value >= 2147483648 and value - 4294967296 or value
end

function Table:Bool(row, column)
	return row:byte(self.columns[column] + 1) ~= 0
end

-- The row number the key at `pos` of `bytes` holds, nil for no row
function Table:KeyAt(bytes, pos, column)
	if bytes:sub(pos, pos + 7) == NO_ROW then
		return nil
	end
	if uint32(bytes, pos + 4) ~= 0 then
		self:Damaged("its column "..column.." holds a key that is no row number")
	end
	return uint32(bytes, pos)
end

-- The row number a key column holds, nil for no row
function Table:Key(row, column)
	return self:KeyAt(row, self.columns[column] + 1, column)
end

-- The row numbers a list of keys holds, in its order, without the keys to no row
function Table:Keys(row, column)
	local pos = self.columns[column] + 1
	local count, offset = uint32(row, pos), uint32(row, pos + 8)
	local size = self.layout.elementSizes[column]
	if uint32(row, pos + 4) ~= 0 or uint32(row, pos + 12) ~= 0 then
		self:Damaged("its column "..column.." holds a list that can't be one")
	end
	local keys = { }
	if count == 0 then
		return keys
	end
	if offset < 8 or self.dataOffset + offset + count * size > self.size then
		self:Damaged("its column "..column.." points outside its variable data")
	end
	local bytes = self:Bytes(self.dataOffset + offset, count * size)
	for index = 0, count - 1 do
		local key = self:KeyAt(bytes, index * size + 1, column)
		if key then
			t_insert(keys, key)
		end
	end
	return keys
end

function Table:String(row, column)
	local pos = self.columns[column] + 1
	local offset = uint32(row, pos)
	if uint32(row, pos + 4) ~= 0 or offset < 8 or self.dataOffset + offset >= self.size then
		self:Damaged("its column "..column.." points outside its variable data")
	end
	local start = self.dataOffset + offset
	local at = start
	local parts = { }
	while true do
		local length = m_min(STRING_CHUNK, self.size - at)
		length = length - length % 2
		if length < 2 then
			self:Damaged("a string in its column "..column.." runs past the end of the file")
		end
		local chunk = self:Bytes(at, length)
		local stop = zeroCodeUnit(chunk)
		if stop then
			t_insert(parts, chunk:sub(1, stop - 1))
			break
		end
		t_insert(parts, chunk)
		at = at + length
		if at - start > LONGEST_STRING then
			self:Damaged("a string in its column "..column.." has no end")
		end
	end
	return convertUTF16to8(t_concat(parts))
end

-- The game's own path of a picture, as in "Art/2DItems/Weapons/OneHandWeapons/Wands/Basetypes/Wand03.dds"
local function isArtPath(path)
	return path:sub(1, 4) == "Art/" and path:sub(-4) == ".dds" and #path > 8 and not path:find("..", 1, true) and not path:find("[%c\\]")
end

-- The game's own name of a picture of its interface, as in "Art/2DArt/UIImages/InGame/GemcuttingNew/<name>": no .dds,
-- and not where the file is. The page turns it into the file's path with uiArtPath (app/src/api.ts):
-- "Art/Textures/Interface/2D/2DArt/UIImages/InGame/GemcuttingNew/<name>.dds".
local function isInterfaceArt(name)
	return name:sub(1, 4) == "Art/" and #name > 4 and not name:find("..", 1, true) and not name:find("[%c\\]")
end

-- Names upstream's rune export gives soul cores (Export/Scripts/soulcores.lua): o for ö, no spaces at either end
local function runeName(name)
	return (name:gsub("\195\182", "o"):gsub("^%s*(.-)%s*$", "%1"))
end

-- PoB's uniques by name: the first line of each item text (Data/Uniques)
local function pobUniqueNames()
	local names = { }
	for _, list in pairs(data.uniques) do
		for _, raw in pairs(list) do
			if type(raw) == "string" then
				for line in raw:gmatch("[^\r\n]+") do
					line = line:match("^%s*(.-)%s*$")
					if line ~= "" and not line:match("^Rarity:") then
						names[line] = true
						break
					end
				end
			end
		end
	end
	return names
end

-- One sentence for a list of names: "3 of PoB's runes have no soul core of that name in baseitemtypes: A, B, C."
-- `what` has a %d for how many.
local function listProblem(problems, names, what)
	if #names == 0 then
		return
	end
	t_sort(names)
	local shown = { }
	for index = 1, m_min(#names, NAMES_LISTED) do
		shown[index] = names[index]
	end
	local more = #names > NAMES_LISTED and (" and "..(#names - NAMES_LISTED).." more") or ""
	t_insert(problems, what:format(#names)..": "..t_concat(shown, ", ")..more..".")
end

local function keysOf(set)
	local list = { }
	for key in pairs(set) do
		t_insert(list, key)
	end
	return list
end

-- The icons of PoB's skills (data.skills), each once, so that the host looks them up with the map's other pictures
local function skillIcons(problems)
	local icons, seen, bad = { }, { }, { }
	for skillId, skill in pairs(data.skills) do
		local icon = type(skill) == "table" and skill.icon
		if type(icon) == "string" and icon ~= "" and not seen[icon] then
			seen[icon] = true
			if isArtPath(icon) then
				t_insert(icons, icon)
			else
				t_insert(bad, tostring(skillId).." ('"..icon.."')")
			end
		end
	end
	t_sort(icons)
	listProblem(problems, bad, "%d of PoB's skill icons are not an Art/....dds path and are left out")
	return jsonArray(icons)
end

-- What the game's Skills panel and Gemcutting window draw:
-- tabs      the window's tabs, one per row of skillcraftingdata in its order: { id, name, icon, background }, the
--           pictures named as the game names them (see isInterfaceArt), "" for one that isn't such a name
-- gemTabs   base id of each of PoB's gems -> the tabs it is on (SkillGems.CraftingTypes), as indexes into `tabs`
--           counted from 0, which are the rows the keys point to; a gem on no tab is left out
-- supports  base id of each of PoB's support gems -> the icon it has in a support socket (SupportGems.DDS); a support
--           the game gives no icon is left out
-- `gemOfRow` is the base id of each row of baseitemtypes that is one of PoB's gems, `rowOf` the row of each base.
local function buildGemMaps(tables, gemOfRow, rowOf, problems, count)
	local baseTable, craftingTable, gemTable, supportTable = tables.baseitemtypes, tables.skillcraftingdata, tables.skillgems, tables.supportgems

	-- Every tab stays, a bad picture or not: gemTabs counts on their places
	local tabs = { }
	local badTabArt = { }
	for index = 0, craftingTable.rowCount - 1 do
		local row = craftingTable:Row(index)
		local tab = {
			id = craftingTable:String(row, "Id"),
			name = craftingTable:String(row, "Name"),
			icon = craftingTable:String(row, "Icon"),
			background = craftingTable:String(row, "ListBackground"),
		}
		for _, picture in ipairs({ "icon", "background" }) do
			if not isInterfaceArt(tab[picture]) then
				t_insert(badTabArt, tab.id.." "..picture.." ("..(tab[picture] == "" and "none" or "'"..tab[picture].."'")..")")
				tab[picture] = ""
			end
		end
		tabs[index + 1] = tab
	end

	-- The tabs of each of PoB's gems (an empty list for none), and the gem of each row of skillgems, which supportgems
	-- points to. A base in skillgems twice: the first row counts.
	local tabsOf, gemOfGemRow = { }, { }
	for index = 0, gemTable.rowCount - 1 do
		local row = gemTable:Row(index)
		local base = gemTable:Key(row, "BaseItemType")
		local id = base and gemOfRow[baseTable:Check(base)]
		if id then
			gemOfGemRow[index] = id
			if not tabsOf[id] then
				local list, seen = { }, { }
				for _, key in ipairs(gemTable:Keys(row, "CraftingTypes")) do
					if not seen[craftingTable:Check(key)] then
						seen[key] = true
						t_insert(list, key)
					end
				end
				tabsOf[id] = list
			end
		end
	end

	-- The icon of each of PoB's gems in supportgems, "" where the game gives it none
	local iconOf = { }
	for index = 0, supportTable.rowCount - 1 do
		local row = supportTable:Row(index)
		local gemRow = supportTable:Key(row, "SkillGem")
		local id = gemRow and gemOfGemRow[gemTable:Check(gemRow)]
		if id and not iconOf[id] then
			iconOf[id] = supportTable:String(row, "DDS")
		end
	end

	local gemTabs, supports = jsonObject({ }), jsonObject({ })
	local notInSkillGems, notInSupportGems, badIcons = { }, { }, { }
	for gemId, gem in pairs(data.gems) do
		local id = gem.gameId
		local name = tostring(gem.name or gemId).." ("..tostring(id)..")"
		local list = id and tabsOf[id]
		if list and #list > 0 then
			gemTabs[id] = jsonArray(list)
		elseif not list and id and rowOf[id] then
			notInSkillGems[name] = true
		end
		count("gemTabs", list and #list > 0)
		if gem.grantedEffect and gem.grantedEffect.support then
			local icon = id and iconOf[id]
			if icon and isArtPath(icon) then
				supports[id] = icon
			elseif icon and icon ~= "" then
				badIcons[name.." '"..icon.."'"] = true
			elseif not icon and list then
				notInSupportGems[name] = true
			end
			count("supports", supports[id] ~= nil)
		end
	end
	listProblem(problems, badTabArt, "%d pictures of tabs in skillcraftingdata are not an Art/... name and are left out")
	listProblem(problems, keysOf(notInSkillGems), "%d of PoB's gems are not in skillgems")
	listProblem(problems, keysOf(notInSupportGems), "%d of PoB's support gems are not in supportgems")
	listProblem(problems, keysOf(badIcons), "%d icons in supportgems are not an Art/....dds path and are left out")

	return { tabs = jsonArray(tabs), gemTabs = gemTabs, supports = supports }
end

-- `gemFailure`: why the tables of the gem maps can't be read, if they can't
local function buildMap(tables, problems, gemFailure)
	local baseTable, visualTable, layoutTable, wordsTable = tables.baseitemtypes, tables.itemvisualidentity, tables.uniquestashlayout, tables.words

	-- The bases wanted: PoB's item bases and the bases of its gems
	local wanted = { }
	local gemBases = { }
	for id in pairs(data.itemBases) do
		wanted[id] = true
	end
	for _, gem in pairs(data.gems) do
		if gem.gameId then
			wanted[gem.gameId] = true
			gemBases[gem.gameId] = true
		end
	end

	-- One walk through baseitemtypes: the row of each base wanted, the gem of each row that is one, and the soul cores
	-- by name
	local rowOf = { }
	local gemOfRow = { }
	local soulCoreRow = { }
	local soulCoreId = { }
	local sameName = { }
	for index = 0, baseTable.rowCount - 1 do
		local row = baseTable:Row(index)
		local id = baseTable:String(row, "Id")
		if wanted[id] and not rowOf[id] then
			rowOf[id] = index
		end
		if gemBases[id] then
			gemOfRow[index] = id
		end
		if id:sub(1, #SOUL_CORES) == SOUL_CORES then
			local name = baseTable:String(row, "Name")
			if not name:find("DNT", 1, true) then
				name = runeName(name)
				if soulCoreId[name] and soulCoreId[name] ~= id then
					t_insert(sameName, name)
				end
				-- The last of a name, as the rune data's table keeps the last
				soulCoreId[name] = id
				soulCoreRow[name] = index
			end
		end
	end
	listProblem(problems, sameName, "%d names belong to more than one soul core in baseitemtypes (the last one is used)")

	-- Art paths by row of itemvisualidentity
	local artOfRow = { }
	local badArt = { }
	local function artOf(visual, owner)
		if not visual then
			return nil
		end
		local art = artOfRow[visual]
		if art == nil then
			art = visualTable:String(visualTable:Row(visual), "DDSFile")
			if not isArtPath(art) then
				t_insert(badArt, owner.." ("..(art == "" and "none" or "'"..art.."'")..")")
				art = false
			end
			artOfRow[visual] = art
		end
		return art or nil
	end

	local bases = jsonObject({ })
	local leftOut = { }
	local badSize = { }
	local noArt = { }
	local function addBase(id, index)
		if bases[id] or leftOut[id] then
			return not leftOut[id]
		end
		local row = baseTable:Row(index)
		local width, height = baseTable:Int(row, "Width"), baseTable:Int(row, "Height")
		local visual = baseTable:Key(row, "ItemVisualIdentityKey")
		local art
		if width < 1 or height < 1 or width > MOST_CELLS or height > MOST_CELLS then
			t_insert(badSize, id.." ("..width.." by "..height..")")
		elseif not visual then
			t_insert(noArt, id)
		else
			art = artOf(visual, id)
		end
		if not art then
			leftOut[id] = true
			return false
		end
		bases[id] = jsonArray({ width, height, art })
		return true
	end

	local counts = { }
	local function count(kind, found)
		counts[kind] = counts[kind] or { found = 0, missing = 0 }
		local entry = counts[kind]
		if found then
			entry.found = entry.found + 1
		else
			entry.missing = entry.missing + 1
		end
	end

	local missingBases = { }
	for id in pairs(data.itemBases) do
		local found = rowOf[id] and addBase(id, rowOf[id])
		if not rowOf[id] then
			t_insert(missingBases, id)
		end
		count("bases", found)
	end
	local missingGems = { }
	for gemId, gem in pairs(data.gems) do
		local id = gem.gameId
		local found = id and rowOf[id] and addBase(id, rowOf[id])
		if not (id and rowOf[id]) then
			t_insert(missingGems, tostring(gem.name or gemId).." ("..tostring(id)..")")
		end
		count("gems", found)
	end

	local runes = jsonObject({ })
	local missingRunes = { }
	for name in pairs(data.itemMods.Runes) do
		local id = soulCoreId[name]
		if id and addBase(id, soulCoreRow[name]) then
			runes[name] = id
			count("runes", true)
		else
			if not id then
				t_insert(missingRunes, name)
			end
			count("runes", false)
		end
	end

	-- Uniques: the name from Words.Text2 (Words.Text differs for a few, "The Immortan" for "The Road Warrior"), the art
	-- from ItemVisualIdentity, every picture of a name in the table's order. Alternate art only counts for a unique
	-- that has nothing else.
	local arts, alternates = { }, { }
	local function addArt(into, name, art)
		local list = into[name]
		if not list then
			list = { }
			into[name] = list
		end
		for _, known in ipairs(list) do
			if known == art then
				return
			end
		end
		t_insert(list, art)
	end
	for index = 0, layoutTable.rowCount - 1 do
		local row = layoutTable:Row(index)
		local words, visual = layoutTable:Key(row, "WordsKey"), layoutTable:Key(row, "ItemVisualIdentity")
		if words and visual then
			local name = wordsTable:String(wordsTable:Row(words), "Text2")
			local art = name ~= "" and artOf(visual, "unique '"..name.."'")
			if art then
				addArt(layoutTable:Bool(row, "IsAlternateArt") and alternates or arts, name, art)
			end
		end
	end
	local uniques = jsonObject({ })
	for name, list in pairs(alternates) do
		uniques[name] = jsonArray(list)
	end
	for name, list in pairs(arts) do
		uniques[name] = jsonArray(list)
	end
	local missingUniques = { }
	for name in pairs(pobUniqueNames()) do
		count("uniques", uniques[name] ~= nil)
		if not uniques[name] then
			t_insert(missingUniques, name)
		end
	end
	for _, kind in ipairs({ "bases", "gems", "runes", "uniques" }) do
		counts[kind] = counts[kind] or { found = 0, missing = 0 }
	end

	if counts.bases.found == 0 and counts.bases.missing > 0 then
		error("none of PoB's "..counts.bases.missing.." item bases are in baseitemtypes.datc64: it isn't the game's table, or "..GameArt.SPEC.." no longer matches it", 0)
	end
	listProblem(problems, missingBases, "%d of PoB's item bases are not in baseitemtypes")
	listProblem(problems, missingGems, "%d of PoB's gems have no base in baseitemtypes")
	listProblem(problems, missingRunes, "%d of PoB's runes have no soul core of that name in baseitemtypes")
	listProblem(problems, missingUniques, "%d of PoB's uniques are not in uniquestashlayout")
	listProblem(problems, badSize, "%d bases have a size in baseitemtypes that can't be right and are left out")
	listProblem(problems, noArt, "%d bases have no picture in baseitemtypes and are left out")
	listProblem(problems, badArt, "%d pictures in itemvisualidentity are not an Art/....dds path and are left out")

	-- The gem maps cost only themselves when one of their tables can't be read
	local made, gemMaps = false, gemFailure
	if not gemFailure then
		made, gemMaps = pcall(buildGemMaps, tables, gemOfRow, rowOf, problems, count)
	end
	if not made then
		t_insert(problems, "The Gemcutting window's tabs, the tabs of each gem and the icons of support gems are left out: "..tostring(gemMaps))
		gemMaps = { tabs = jsonArray({ }), gemTabs = jsonObject({ }), supports = jsonObject({ }) }
	end
	for _, kind in ipairs({ "gemTabs", "supports" }) do
		counts[kind] = counts[kind] or { found = 0, missing = 0 }
	end
	local icons = skillIcons(problems)

	return {
		bases = bases, uniques = uniques, runes = runes,
		icons = icons, tabs = gemMaps.tabs, gemTabs = gemMaps.gemTabs, supports = gemMaps.supports,
		counts = counts, problems = jsonArray(problems),
	}
end

-- The art map from the tables in `dir`. See gameart.map in Ext/Engine/Engine.lua.
function GameArt.Map(dir)
	if type(dir) ~= "string" or dir == "" then
		error("gameart.map needs 'dir', the folder the game's tables were extracted to", 0)
	end
	local layouts, unreadable = loadLayouts()
	local tables = { }
	local problems = { }
	local ok, result = pcall(function()
		local function open(name)
			if unreadable[name] then
				error(unreadable[name], 0)
			end
			tables[name] = openTable(dir, name, layouts[name])
			tables[name]:Measure(problems)
		end
		-- The first table of GEM_TABLES that can't be read, which leaves out the gem maps
		local gemFailure
		for _, name in ipairs(GameArt.TABLES) do
			if not GEM_TABLES[name] then
				open(name)
			elseif not gemFailure then
				local opened, err = pcall(open, name)
				gemFailure = not opened and err or nil
			end
		end
		return buildMap(tables, problems, gemFailure)
	end)
	for _, tbl in pairs(tables) do
		tbl:Close()
	end
	if not ok then
		error(result, 0)
	end
	return result
end

return GameArt
