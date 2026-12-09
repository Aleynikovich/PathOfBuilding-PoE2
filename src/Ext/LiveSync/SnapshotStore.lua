-- Path of Building
--
-- Module: LiveSync SnapshotStore
-- Per-character snapshot history on disk:
--   <rootDir>/<SafeName(charKey)>/index.json             (dkjson, version 1: the snapshot entries)
--   <rootDir>/<SafeName(charKey)>/state.json             (dkjson, version 1: meta that changes on every poll, e.g. lastChecked)
--   <rootDir>/<SafeName(charKey)>/<id>.char.json[.z]     (API answer)
--   <rootDir>/<SafeName(charKey)>/<id>.xml[.z]           (materialized build XML)
-- ids are "<seq>-<UTC yyyymmdd-hhmmss>", e.g. "000001-20261205-201500". ".z" files are deflated; every compressed
-- write is checked by a round trip and falls back to raw storage (headless Deflate returns "").
-- Every write goes to <file>.tmp first (checked for errors and size), then replaces the file. A load that finds
-- no usable index.json takes index.json.tmp (left by an interrupted replace), and failing that rebuilds the
-- entries from the <id>.char.json files.
--
local pairs = pairs
local ipairs = ipairs
local type = type
local tostring = tostring
local tonumber = tonumber
local pcall = pcall
local io_open = io.open
local os_remove = os.remove
local os_rename = os.rename
local os_date = os.date
local m_floor = math.floor
local t_insert = table.insert
local t_remove = table.remove
local t_sort = table.sort
local s_format = string.format

local dkjson = require("dkjson")
local CharModel = LoadModule("Ext/LiveSync/CharModel")

local M = { }

M.INDEX_VERSION = 1
M.STATE_VERSION = 1
M.INDEX_FILE = "index.json"
M.STATE_FILE = "state.json"

local Store = { }
Store.__index = Store

-- Entry fields Update may change; restored when the index can't be saved.
local UPDATE_FIELDS = { "xmlFile", "xmlEncoding", "pending", "stats", "summary", "failed", "failedTime" }

--- Folder name for a character key ("poe2/Some_Name" -> "poe2_Some_Name").
function M.SafeName(charKey)
	local name = tostring(charKey or "unknown"):gsub("[^%w%-_]", "_")
	if name == "" then
		name = "unknown"
	end
	return name
end

local function utcStamp(time)
	return os_date("!%Y%m%d-%H%M%S", time)
end

-- Days since 1970-01-01 of a proleptic Gregorian date (H. Hinnant's days_from_civil).
local function daysFromCivil(y, m, d)
	if m <= 2 then
		y = y - 1
	end
	local era = m_floor(y / 400)
	local yoe = y - era * 400
	local doy = m_floor((153 * ((m + 9) % 12) + 2) / 5) + d - 1
	local doe = yoe * 365 + m_floor(yoe / 4) - m_floor(yoe / 100) + doy
	return era * 146097 + doe - 719468
end

--- Unix time of an id's UTC stamp ("000001-20261205-201500" -> 1796501700), or nil.
function M.TimeOfId(id)
	local y, mo, d, h, mi, s = tostring(id):match("%-(%d%d%d%d)(%d%d)(%d%d)%-(%d%d)(%d%d)(%d%d)$")
	if not y then
		return nil
	end
	return daysFromCivil(tonumber(y), tonumber(mo), tonumber(d)) * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s)
end

local function defaultCodec()
	if type(Deflate) ~= "function" or type(Inflate) ~= "function" then
		return nil
	end
	return {
		compress = function(data) return Deflate(data) end,
		decompress = function(data) return Inflate(data) end,
	}
end

-- File names in dir (PoB's NewFileSearch; the headless stub finds nothing).
local function defaultListFiles(dir)
	local out = { }
	if type(NewFileSearch) ~= "function" then
		return out
	end
	local handle = NewFileSearch(dir .. "/*")
	while handle do
		t_insert(out, handle:GetFileName())
		if not handle:NextFile() then
			break
		end
	end
	return out
end

-- Encodes data with the codec when the codec round-trips it; returns encoded, "deflate"|"raw".
local function encode(codec, data)
	if codec and codec.compress and codec.decompress and data ~= "" then
		local ok, compressed = pcall(codec.compress, data)
		if ok and type(compressed) == "string" and compressed ~= "" then
			local ok2, back = pcall(codec.decompress, compressed)
			if ok2 and back == data then
				return compressed, "deflate"
			end
		end
	end
	return data, "raw"
end

local function decode(codec, data, encoding)
	if encoding ~= "deflate" then
		return data
	end
	if not (codec and codec.decompress) then
		return nil
	end
	local ok, out = pcall(codec.decompress, data)
	if ok and type(out) == "string" then
		return out
	end
	return nil
end

local function freshIndex(charKey)
	return { version = M.INDEX_VERSION, charKey = charKey, seq = 0, entries = { }, meta = { } }
end

--- Opens (creating when needed) the store of one character.
-- opts.codec = { compress(str), decompress(str) } (default Deflate/Inflate), opts.makeDir(path) (default MakeDir),
-- opts.now() (default os.time), opts.open(path, mode) (default io.open), opts.listFiles(dir) -> { fileName... }
-- (default NewFileSearch; used to rebuild a lost index).
function M.Open(rootDir, charKey, opts)
	opts = opts or { }
	local store = setmetatable({ }, Store)
	store.rootDir = rootDir
	store.charKey = charKey
	store.dir = rootDir .. "/" .. M.SafeName(charKey)
	store.codec = opts.codec
	if store.codec == nil then
		store.codec = defaultCodec()
	end
	store.makeDir = opts.makeDir or MakeDir
	store.now = opts.now or os.time
	store.open = opts.open or io_open
	store.listFiles = opts.listFiles or defaultListFiles
	if store.makeDir then
		store.makeDir(rootDir)
		store.makeDir(store.dir)
	end
	store:LoadIndex()
	return store
end

function Store:Path(fileName)
	return self.dir .. "/" .. fileName
end

function Store:FileExists(fileName)
	local file = self.open(self:Path(fileName), "rb")
	if file then
		file:close()
		return true
	end
	return false
end

function Store:ReadFile(fileName)
	local file = self.open(self:Path(fileName), "rb")
	if not file then
		return nil
	end
	local data = file:read("*a")
	file:close()
	return data
end

-- Writes data to a path and checks it arrived whole. Returns true or nil, err.
function Store:WriteAll(path, data)
	local file, err = self.open(path, "wb")
	if not file then
		return nil, err or ("can't open " .. path)
	end
	local written, writeErr = file:write(data)
	local closed, closeErr = file:close()
	if not written then
		return nil, writeErr or ("can't write " .. path)
	end
	if not closed then
		return nil, closeErr or ("can't close " .. path)
	end
	-- A full disk can cut a buffered write short without an error: check the size
	local check = self.open(path, "rb")
	if not check then
		return nil, "can't reopen " .. path
	end
	local size = check:seek("end")
	check:close()
	if size ~= #data then
		return nil, s_format("short write to %s (%s of %d bytes)", path, tostring(size), #data)
	end
	return true
end

-- Replaces fileName with data through fileName.tmp. Windows' rename does not overwrite, so the old file is removed
-- first; if we stop between the remove and the rename, the loader finds the complete .tmp.
-- On a failed write the old file is left alone. Returns true or nil, err.
function Store:WriteFile(fileName, data)
	local path = self:Path(fileName)
	local tmp = path .. ".tmp"
	local ok, err = self:WriteAll(tmp, data)
	if not ok then
		os_remove(tmp)
		return nil, err
	end
	os_remove(path)
	local renamed, renameErr = os_rename(tmp, path)
	if not renamed then
		local okDirect, errDirect = self:WriteAll(path, data)
		if not okDirect then
			-- The .tmp is complete; the loader falls back to it
			return nil, errDirect or renameErr
		end
		os_remove(tmp)
	end
	return true
end

-- Decoded JSON file of the given version: table, or nil and "missing"|"corrupt".
function Store:ReadJSON(fileName, version, listField)
	local text = self:ReadFile(fileName)
	if not text then
		return nil, "missing"
	end
	local ok, decoded = pcall(dkjson.decode, text)
	if ok and type(decoded) == "table" and decoded.version == version and (not listField or type(decoded[listField]) == "table") then
		return decoded
	end
	return nil, "corrupt"
end

-- Moves a bad file aside to <file>.bad-<UTC time>; returns the new path or nil.
function Store:MoveAside(fileName)
	local path = self:Path(fileName)
	local bad = path .. ".bad-" .. utcStamp(self.now())
	os_remove(bad)
	if os_rename(path, bad) then
		return bad
	end
	return nil
end

-- index.json, else index.json.tmp (renamed into place), else nil. A corrupt index.json is moved aside.
function Store:ReadIndexFile()
	local decoded, problem = self:ReadJSON(M.INDEX_FILE, M.INDEX_VERSION, "entries")
	if decoded then
		return decoded
	end
	if problem == "corrupt" then
		self.badIndex = self:MoveAside(M.INDEX_FILE)
	end
	local fromTmp = self:ReadJSON(M.INDEX_FILE .. ".tmp", M.INDEX_VERSION, "entries")
	if fromTmp then
		local path = self:Path(M.INDEX_FILE)
		os_remove(path)
		os_rename(path .. ".tmp", path)
		self.recoveredFrom = "tmp"
		return fromTmp
	end
	return nil
end

-- Rebuilds index entries from the <id>.char.json[.z] files (hash, level, class and league from the JSON).
function Store:RecoverEntries()
	local entries, seen = { }, { }
	for _, fileName in ipairs(self.listFiles(self.dir) or { }) do
		local id, encoding = fileName:match("^(.+)%.char%.json%.z$"), "deflate"
		if not id then
			id, encoding = fileName:match("^(.+)%.char%.json$"), "raw"
		end
		if id and not seen[id] and id:match("^%d+%-%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d$") then
			local text = self:ReadBlob(fileName, encoding)
			local ok, decoded = false, nil
			if text then
				ok, decoded = pcall(dkjson.decode, text)
			end
			if ok and type(decoded) == "table" then
				seen[id] = true
				local model = CharModel.Normalize(decoded)
				local entry = {
					id = id,
					seq = tonumber(id:match("^(%d+)")),
					time = M.TimeOfId(id),
					hash = CharModel.Hash(model),
					level = model.level,
					class = model.class,
					league = model.league,
					summary = {
						headline = (model.level and ("Lv " .. model.level .. " | ") or "") .. "recovered",
						lines = { "Recovered from the snapshot files after the index was lost" },
					},
					charFile = fileName,
					encoding = encoding,
					pending = true,
					recovered = true,
				}
				if self:FileExists(id .. ".xml.z") then
					entry.xmlFile, entry.xmlEncoding, entry.pending = id .. ".xml.z", "deflate", false
				elseif self:FileExists(id .. ".xml") then
					entry.xmlFile, entry.xmlEncoding, entry.pending = id .. ".xml", "raw", false
				end
				t_insert(entries, entry)
			end
		end
	end
	return entries
end

-- Loads index.json (or its fallbacks) and state.json into self.index; index.meta holds the merged meta.
function Store:LoadIndex()
	local decoded = self:ReadIndexFile()
	local index
	if decoded then
		index = decoded
	else
		index = freshIndex(self.charKey)
		local recovered = self:RecoverEntries()
		if #recovered > 0 then
			index.entries = recovered
			self.recoveredFrom = "files"
		end
	end
	index.seq = tonumber(index.seq) or 0
	local entries = { }
	for _, entry in ipairs(index.entries) do
		if type(entry) == "table" and type(entry.id) == "string" then
			entry.seq = tonumber(entry.seq) or tonumber(entry.id:match("^(%d+)")) or 0
			if entry.seq > index.seq then
				index.seq = entry.seq
			end
			t_insert(entries, entry)
		end
	end
	t_sort(entries, function(a, b)
		if a.seq ~= b.seq then
			return a.seq < b.seq
		end
		return a.id < b.id
	end)
	index.entries = entries
	-- Meta: an older index.json kept it inline; state.json wins
	local meta = { }
	if type(index.meta) == "table" then
		for k, v in pairs(index.meta) do
			meta[k] = v
		end
	end
	local state = self:ReadJSON(M.STATE_FILE, M.STATE_VERSION) or self:ReadJSON(M.STATE_FILE .. ".tmp", M.STATE_VERSION)
	if state and type(state.meta) == "table" then
		for k, v in pairs(state.meta) do
			meta[k] = v
		end
	end
	index.meta = meta
	self.index = index
	if self.recoveredFrom == "files" then
		self:SaveIndex()
	end
end

--- Writes index.json (the entries; meta goes to state.json). Returns true or nil, err.
function Store:SaveIndex()
	local index = self.index
	local ok, text = pcall(dkjson.encode, {
		version = M.INDEX_VERSION,
		charKey = index.charKey,
		seq = index.seq,
		entries = index.entries,
	}, { indent = true })
	if not ok or type(text) ~= "string" then
		return nil, "can't encode the index: " .. tostring(text)
	end
	return self:WriteFile(M.INDEX_FILE, text)
end

function Store:WriteBlob(baseName, data)
	local encoded, encoding = encode(self.codec, data)
	local fileName = baseName .. (encoding == "deflate" and ".z" or "")
	local ok, err = self:WriteFile(fileName, encoded)
	if not ok then
		return nil, nil, err
	end
	return fileName, encoding
end

function Store:ReadBlob(fileName, encoding)
	if type(fileName) ~= "string" then
		return nil
	end
	local data = self:ReadFile(fileName)
	if not data then
		return nil
	end
	return decode(self.codec, data, encoding)
end

--- Adds a snapshot: t = { time, hash, level, class, league, summary, stats?, charJson, xml? }.
-- charJson is the API answer (a string, or a table that gets JSON encoded). Returns the index entry,
-- which is pending until it has XML. Returns nil, err (and adds nothing) when a file can't be written.
function Store:Add(t)
	t = t or { }
	local time = t.time or self.now()
	local seq = (self.index.seq or 0) + 1
	local id = s_format("%06d-%s", seq, utcStamp(time))
	-- After an index was lost, never overwrite the files of an older snapshot
	while self:FileExists(id .. ".char.json") or self:FileExists(id .. ".char.json.z") or self:FileExists(id .. ".xml") or self:FileExists(id .. ".xml.z") do
		seq = seq + 1
		id = s_format("%06d-%s", seq, utcStamp(time))
	end
	local charJson = t.charJson
	if type(charJson) == "table" then
		charJson = dkjson.encode(charJson)
	end
	local entry = {
		id = id,
		seq = seq,
		time = time,
		hash = t.hash,
		level = t.level,
		class = t.class,
		league = t.league,
		summary = t.summary,
		stats = t.stats,
		pending = true,
	}
	local written = { }
	local function abort(err)
		for _, fileName in ipairs(written) do
			os_remove(self:Path(fileName))
		end
		return nil, err
	end
	if charJson then
		local fileName, encoding, err = self:WriteBlob(id .. ".char.json", charJson)
		if not fileName then
			return abort(err)
		end
		t_insert(written, fileName)
		entry.charFile, entry.encoding = fileName, encoding
	end
	if t.xml then
		local fileName, encoding, err = self:WriteBlob(id .. ".xml", t.xml)
		if not fileName then
			return abort(err)
		end
		t_insert(written, fileName)
		entry.xmlFile, entry.xmlEncoding = fileName, encoding
		entry.pending = false
	end
	local prevSeq = self.index.seq
	self.index.seq = seq
	t_insert(self.index.entries, entry)
	local saved, err = self:SaveIndex()
	if not saved then
		t_remove(self.index.entries)
		self.index.seq = prevSeq
		return abort(err)
	end
	return entry
end

--- Updates a snapshot: fields = { xml?, stats?, summary?, failed? }. Writing xml clears pending and failed.
-- failed = "message" marks a failed import (with failedTime); failed = false clears it.
-- Returns the entry, or nil, err (and changes nothing) when a file can't be written.
function Store:Update(id, fields)
	local entry = self:Get(id)
	if not entry then
		return nil, "no snapshot " .. tostring(id)
	end
	fields = fields or { }
	local before = { }
	for _, key in ipairs(UPDATE_FIELDS) do
		before[key] = entry[key]
	end
	if type(fields.failed) == "string" then
		entry.failed = fields.failed
		entry.failedTime = self.now()
	elseif fields.failed == false then
		entry.failed = nil
		entry.failedTime = nil
	end
	local oldXmlFile
	if fields.xml then
		local fileName, encoding, err = self:WriteBlob(entry.id .. ".xml", fields.xml)
		if not fileName then
			for _, key in ipairs(UPDATE_FIELDS) do
				entry[key] = before[key]
			end
			return nil, err
		end
		if entry.xmlFile and entry.xmlFile ~= fileName then
			oldXmlFile = entry.xmlFile
		end
		entry.xmlFile, entry.xmlEncoding = fileName, encoding
		entry.pending = false
		entry.failed = nil
		entry.failedTime = nil
	end
	if fields.stats ~= nil then
		entry.stats = fields.stats
	end
	if fields.summary ~= nil then
		entry.summary = fields.summary
	end
	local saved, err = self:SaveIndex()
	if not saved then
		for _, key in ipairs(UPDATE_FIELDS) do
			entry[key] = before[key]
		end
		return nil, err
	end
	if oldXmlFile then
		os_remove(self:Path(oldXmlFile))
	end
	return entry
end

--- All entries, newest first (a new list; the entries themselves are the index's tables).
function Store:List()
	local out = { }
	for i = #self.index.entries, 1, -1 do
		t_insert(out, self.index.entries[i])
	end
	return out
end

function Store:Latest()
	return self.index.entries[#self.index.entries]
end

function Store:Get(id)
	for _, entry in ipairs(self.index.entries) do
		if entry.id == id then
			return entry
		end
	end
	return nil
end

--- Entries without XML that did not fail to import, oldest first.
function Store:Pending()
	local out = { }
	for _, entry in ipairs(self.index.entries) do
		if entry.pending and not entry.failed then
			t_insert(out, entry)
		end
	end
	return out
end

--- Entries whose import failed (entry.failed = message, entry.failedTime), oldest first.
function Store:Failed()
	local out = { }
	for _, entry in ipairs(self.index.entries) do
		if entry.failed then
			t_insert(out, entry)
		end
	end
	return out
end

--- Build XML of a snapshot, or nil when it has none or the file is missing/unreadable.
function Store:LoadXML(id)
	local entry = self:Get(id)
	return entry and self:ReadBlob(entry.xmlFile, entry.xmlEncoding) or nil
end

--- The stored API answer of a snapshot, or nil.
function Store:LoadCharJSON(id)
	local entry = self:Get(id)
	return entry and self:ReadBlob(entry.charFile, entry.encoding) or nil
end

--- Hash of the newest snapshot, or nil.
function Store:LastHash()
	local latest = self:Latest()
	return latest and latest.hash or nil
end

--- Merges t into index.meta (lastChecked, ...) and saves it to state.json; index.json is not rewritten.
-- Returns true or nil, err.
function Store:SetMeta(t)
	for k, v in pairs(t or { }) do
		self.index.meta[k] = v
	end
	local ok, text = pcall(dkjson.encode, { version = M.STATE_VERSION, meta = self.index.meta }, { indent = true })
	if not ok or type(text) ~= "string" then
		return nil, "can't encode the state: " .. tostring(text)
	end
	return self:WriteFile(M.STATE_FILE, text)
end

return M
