describe("LiveSync SnapshotStore", function()
	local SnapshotStore = LoadModule("Ext/LiveSync/SnapshotStore")
	local CHAR_KEY = "poe2/LiveSyncWitch"
	local START = 1796501700 -- 2026-12-05 20:15:00 UTC
	local root, clock, madeDirs

	local function makeDir(path)
		table.insert(madeDirs, path)
		os.execute('mkdir -p "' .. path .. '"')
	end

	local function now()
		return clock
	end

	-- Reversible stand-in for Deflate/Inflate that visibly changes the bytes.
	local fakeCodec = {
		compress = function(data) return "Z:" .. data:reverse() end,
		decompress = function(data) return data:sub(3):reverse() end,
	}

	local function open(opts)
		opts = opts or { }
		opts.makeDir = opts.makeDir or makeDir
		opts.now = opts.now or now
		return SnapshotStore.Open(root, CHAR_KEY, opts)
	end

	local function readFile(path)
		local file = io.open(path, "rb")
		if not file then
			return nil
		end
		local data = file:read("*a")
		file:close()
		return data
	end

	local function writeFile(path, data)
		local file = assert(io.open(path, "wb"))
		file:write(data)
		file:close()
	end

	local function add(store, n, xml)
		clock = clock + 60
		return store:Add({
			time = clock,
			hash = "hash" .. n,
			level = 60 + n,
			class = "Infernalist",
			league = "Standard",
			summary = { headline = "Lv " .. (60 + n), lines = { "line " .. n } },
			charJson = '{"character":{"level":' .. (60 + n) .. '}}',
			xml = xml,
		})
	end

	before_each(function()
		root = os.tmpname()
		os.remove(root)
		root = root .. "-livesync"
		clock = START
		madeDirs = { }
	end)

	after_each(function()
		os.execute('rm -rf "' .. root .. '"')
	end)

	it("makes a file-safe folder name", function()
		assert.are.equal("poe2_LiveSyncWitch", SnapshotStore.SafeName(CHAR_KEY))
		assert.are.equal("poe2_Some_Name_x", SnapshotStore.SafeName("poe2/Some Name:x"))
	end)

	it("creates the root and character folders", function()
		local store = open()
		assert.are.same({ root, root .. "/poe2_LiveSyncWitch" }, madeDirs)
		assert.are.equal(root .. "/poe2_LiveSyncWitch", store.dir)
		assert.are.same({ }, store:List())
		assert.is_nil(store:Latest())
		assert.is_nil(store:LastHash())
		assert.are.same({ }, store:Pending())
	end)

	it("adds snapshots with sequential ids and lists them newest first", function()
		local store = open()
		clock = START - 60
		local first = add(store, 1)
		assert.are.equal("000001-20261205-201500", first.id)
		assert.is_true(first.pending)
		assert.are.equal("hash1", first.hash)
		assert.are.equal(61, first.level)
		local second = add(store, 2)
		local third = add(store, 3, "<PathOfBuilding2/>")
		assert.are.equal("000002-20261205-201600", second.id)
		assert.is_false(third.pending)
		local ids = { }
		for _, entry in ipairs(store:List()) do
			table.insert(ids, entry.id)
		end
		assert.are.same({ third.id, second.id, first.id }, ids)
		assert.are.equal(third, store:Latest())
		assert.are.equal("hash3", store:LastHash())
		assert.are.equal(second, store:Get(second.id))
		assert.is_nil(store:Get("nope"))
	end)

	it("keeps everything after reopening", function()
		local store = open()
		local first = add(store, 1)
		add(store, 2, "<xml2/>")
		store:SetMeta({ lastChecked = 1234 })
		local reopened = open()
		local list = reopened:List()
		assert.are.equal(2, #list)
		assert.are.equal("hash2", reopened:LastHash())
		assert.are.equal(1, reopened.index.version)
		assert.are.equal(1234, reopened.index.meta.lastChecked)
		assert.are.same({ headline = "Lv 61", lines = { "line 1" } }, reopened:Get(first.id).summary)
		assert.are.equal("<xml2/>", reopened:LoadXML(list[1].id))
		assert.are.equal('{"character":{"level":61}}', reopened:LoadCharJSON(first.id))
		-- numbering goes on where it stopped
		local third = add(reopened, 3)
		assert.are.equal(3, third.seq)
		assert.is_truthy(third.id:match("^000003%-"))
	end)

	it("returns pending snapshots oldest first and clears pending on XML", function()
		local store = open()
		local first = add(store, 1)
		local second = add(store, 2)
		add(store, 3, "<xml3/>")
		local pending = store:Pending()
		assert.are.equal(2, #pending)
		assert.are.equal(first.id, pending[1].id)
		assert.are.equal(second.id, pending[2].id)
		assert.is_nil(store:LoadXML(first.id))

		local stats = { Life = 1148, DPS = 857.4 }
		local updated = store:Update(first.id, { xml = "<xml1/>", stats = stats, summary = { headline = "new", lines = { } } })
		assert.is_false(updated.pending)
		assert.are.same(stats, updated.stats)
		assert.are.equal("new", updated.summary.headline)
		assert.are.equal("<xml1/>", store:LoadXML(first.id))
		assert.are.equal(1, #store:Pending())
		assert.are.equal(second.id, store:Pending()[1].id)

		-- stats only: still pending
		store:Update(second.id, { stats = stats })
		assert.is_true(store:Get(second.id).pending)

		local reopened = open()
		assert.is_false(reopened:Get(first.id).pending)
		assert.are.same(stats, reopened:Get(first.id).stats)
		assert.are.equal(1, #reopened:Pending())

		local missing, err = store:Update("000099-x", { xml = "<x/>" })
		assert.is_nil(missing)
		assert.is_string(err)
	end)

	it("returns nil for missing files", function()
		local store = open()
		local first = add(store, 1, "<xml1/>")
		assert.is_nil(store:LoadXML("000099-20990101-000000"))
		assert.is_nil(store:LoadCharJSON("000099-20990101-000000"))
		os.remove(store.dir .. "/" .. first.xmlFile)
		os.remove(store.dir .. "/" .. first.charFile)
		assert.is_nil(store:LoadXML(first.id))
		assert.is_nil(store:LoadCharJSON(first.id))
	end)

	it("moves a corrupt index aside and starts fresh", function()
		local store = open()
		local old = add(store, 1)
		writeFile(store.dir .. "/index.json", "{ this is not json")
		clock = START
		local reopened = open()
		assert.are.same({ }, reopened:List())
		assert.are.equal(root .. "/poe2_LiveSyncWitch/index.json.bad-20261205-201500", reopened.badIndex)
		assert.are.equal("{ this is not json", readFile(reopened.badIndex))
		-- same second as the lost snapshot: the new one gets the next free number instead of overwriting it
		local entry = add(reopened, 2)
		assert.are.equal("000001-20261205-201600", old.id)
		assert.are.equal("000002-20261205-201600", entry.id)
		assert.are.equal('{"character":{"level":61}}', readFile(store.dir .. "/" .. old.charFile))
		assert.are.equal("hash2", open():LastHash())
	end)

	it("starts fresh on an index of another version", function()
		local store = open()
		writeFile(store.dir .. "/index.json", '{"version":99,"entries":[]}')
		local reopened = open()
		assert.are.same({ }, reopened:List())
		assert.is_string(reopened.badIndex)
	end)

	it("stores compressed when the codec round-trips", function()
		local store = open({ codec = fakeCodec })
		local entry = add(store, 1, "<xml1/>")
		assert.are.equal("deflate", entry.encoding)
		assert.are.equal("deflate", entry.xmlEncoding)
		assert.are.equal(entry.id .. ".char.json.z", entry.charFile)
		assert.are.equal(entry.id .. ".xml.z", entry.xmlFile)
		local onDisk = readFile(store.dir .. "/" .. entry.charFile)
		assert.are.equal(fakeCodec.compress('{"character":{"level":61}}'), onDisk)
		assert.are.equal('{"character":{"level":61}}', store:LoadCharJSON(entry.id))
		assert.are.equal("<xml1/>", open({ codec = fakeCodec }):LoadXML(entry.id))
	end)

	it("falls back to raw storage when the codec does not round-trip", function()
		-- The headless Deflate returns ""
		local store = open()
		local entry = add(store, 1, "<xml1/>")
		assert.are.equal("raw", entry.encoding)
		assert.are.equal("raw", entry.xmlEncoding)
		assert.are.equal(entry.id .. ".char.json", entry.charFile)
		assert.are.equal('{"character":{"level":61}}', readFile(store.dir .. "/" .. entry.charFile))

		local broken = open({ codec = {
			compress = function() error("boom") end,
			decompress = function(data) return data end,
		} })
		local second = add(broken, 2)
		assert.are.equal("raw", second.encoding)
		local lossy = open({ codec = {
			compress = function(data) return data:sub(2) end,
			decompress = function(data) return data end,
		} })
		local third = add(lossy, 3)
		assert.are.equal("raw", third.encoding)
		assert.are.equal('{"character":{"level":63}}', lossy:LoadCharJSON(third.id))
	end)

	it("replaces files through a temp file", function()
		local store = open()
		local entry = add(store, 1)
		store:Update(entry.id, { xml = "<a/>" })
		store:Update(entry.id, { xml = "<b/>" })
		assert.are.equal("<b/>", store:LoadXML(entry.id))
		assert.is_nil(readFile(store.dir .. "/" .. entry.xmlFile .. ".tmp"))
		assert.is_nil(readFile(store.dir .. "/index.json.tmp"))
	end)

	it("encodes a charJson table", function()
		local store = open()
		local entry = store:Add({ time = START, hash = "h", charJson = { character = { level = 5 } } })
		local dkjson = require("dkjson")
		assert.are.same({ character = { level = 5 } }, dkjson.decode(store:LoadCharJSON(entry.id)))
	end)

	it("converts an id's UTC stamp back to a time", function()
		assert.are.equal(START, SnapshotStore.TimeOfId("000001-20261205-201500"))
		assert.are.equal(0, SnapshotStore.TimeOfId("000007-19700101-000000"))
		assert.are.equal(951782400, SnapshotStore.TimeOfId("000002-20000229-000000"))
		assert.is_nil(SnapshotStore.TimeOfId("garbage"))
	end)

	describe("crash safety", function()
		-- io.open stand-in whose writes to files matching `pattern` fail the way `how` says.
		local function failingOpen(pattern, how)
			return function(path, mode)
				if mode == "wb" and path:match(pattern) then
					local file = assert(io.open(path, mode))
					return {
						write = function(self, data)
							if how == "write" then
								return nil, "No space left on device"
							elseif how == "short" then
								file:write(data:sub(1, math.floor(#data / 2)))
								return self
							end
							file:write(data)
							return self
						end,
						close = function()
							file:close()
							if how == "close" then
								return nil, "No space left on device"
							end
							return true
						end,
					}
				end
				return io.open(path, mode)
			end
		end

		local function listFiles(dir)
			local out = { }
			local pipe = io.popen('ls -1 "' .. dir .. '" 2>/dev/null')
			for line in pipe:lines() do
				table.insert(out, line)
			end
			pipe:close()
			return out
		end

		it("picks up index.json.tmp when a replace stopped after removing index.json", function()
			local store = open()
			add(store, 1)
			add(store, 2)
			local dir = store.dir
			assert.is_true(os.rename(dir .. "/index.json", dir .. "/index.json.tmp"))
			local reopened = open()
			assert.are.equal("tmp", reopened.recoveredFrom)
			assert.are.equal(2, #reopened:List())
			assert.are.equal("hash2", reopened:LastHash())
			assert.is_string(readFile(dir .. "/index.json"))
			assert.is_nil(readFile(dir .. "/index.json.tmp"))
		end)

		it("picks up index.json.tmp when index.json is unreadable", function()
			local store = open()
			add(store, 1)
			local dir = store.dir
			writeFile(dir .. "/index.json.tmp", readFile(dir .. "/index.json"))
			writeFile(dir .. "/index.json", "{ truncat")
			local reopened = open()
			assert.are.equal("tmp", reopened.recoveredFrom)
			assert.are.equal("hash1", reopened:LastHash())
			assert.is_string(reopened.badIndex)
			assert.are.equal("{ truncat", readFile(reopened.badIndex))
		end)

		for _, how in ipairs({ "write", "close", "short" }) do
			it("keeps the old index when a write fails (" .. how .. ")", function()
				local store = open()
				add(store, 1, "<xml1/>")
				local indexBefore = readFile(store.dir .. "/index.json")
				local broken = open({ open = failingOpen("index%.json%.tmp$", how) })
				local entry, err = add(broken, 2)
				assert.is_nil(entry)
				assert.is_string(err)
				-- nothing changed, in memory or on disk, and no stray files are left
				assert.are.equal(1, #broken:List())
				assert.are.equal("hash1", broken:LastHash())
				assert.are.equal(indexBefore, readFile(store.dir .. "/index.json"))
				assert.is_nil(readFile(store.dir .. "/index.json.tmp"))
				assert.is_nil(readFile(store.dir .. "/000002-20261205-201700.char.json"))
				-- an update that can't be saved changes nothing either
				local first = broken:List()[1]
				local updated, updateErr = broken:Update(first.id, { failed = "boom" })
				assert.is_nil(updated)
				assert.is_string(updateErr)
				assert.is_nil(first.failed)
				assert.are.equal(1, #open():List())
			end)
		end

		it("keeps the old XML entry when the new XML can't be written", function()
			local store = open()
			local entry = add(store, 1)
			local broken = open({ open = failingOpen("%.xml%.tmp$", "write") })
			local updated, err = broken:Update(entry.id, { xml = "<xml/>", stats = { Life = 1 } })
			assert.is_nil(updated)
			assert.is_string(err)
			local same = broken:Get(entry.id)
			assert.is_true(same.pending)
			assert.is_nil(same.stats)
			assert.is_nil(same.xmlFile)
		end)

		it("keeps lastChecked out of index.json", function()
			local store = open()
			add(store, 1)
			local indexBefore = readFile(store.dir .. "/index.json")
			local opened = { }
			local spying = open({ open = function(path, mode)
				table.insert(opened, path .. " " .. mode)
				return io.open(path, mode)
			end })
			opened = { }
			assert.is_true(spying:SetMeta({ lastChecked = 4321 }))
			assert.is_true(#opened > 0)
			for _, entry in ipairs(opened) do
				assert.is_nil(entry:find("index.json", 1, true), entry)
			end
			assert.are.equal(indexBefore, readFile(store.dir .. "/index.json"))
			assert.is_nil(indexBefore:find("lastChecked", 1, true))
			assert.is_truthy(readFile(store.dir .. "/state.json"):find("4321", 1, true))
			assert.are.equal(4321, open().index.meta.lastChecked)
			-- an entry write leaves the meta where it is
			add(spying, 2)
			assert.is_nil(readFile(store.dir .. "/index.json"):find("lastChecked", 1, true))
			assert.are.equal(4321, open().index.meta.lastChecked)
		end)

		it("reads meta that an older index.json kept inline", function()
			local store = open()
			writeFile(store.dir .. "/index.json", '{"version":1,"seq":0,"entries":[],"meta":{"lastChecked":77,"other":"x"}}')
			local reopened = open()
			assert.are.equal(77, reopened.index.meta.lastChecked)
			reopened:SetMeta({ lastChecked = 78 })
			local again = open()
			assert.are.equal(78, again.index.meta.lastChecked)
			assert.are.equal("x", again.index.meta.other)
		end)

		it("rebuilds a lost index from the snapshot files", function()
			local CharModel = LoadModule("Ext/LiveSync/CharModel")
			local dkjson = require("dkjson")
			local store = open({ codec = fakeCodec })
			local json1 = '{"character":{"level":61,"class":"Infernalist","league":"Standard"}}'
			local json2 = '{"character":{"level":62,"class":"Blood Mage","league":"Standard"}}'
			clock = clock + 60
			local first = store:Add({ time = clock, hash = "x", charJson = json1, xml = "<xml1/>" })
			clock = clock + 60
			local second = store:Add({ time = clock, hash = "y", charJson = json2 })
			os.remove(store.dir .. "/index.json")
			local rebuilt = open({ codec = fakeCodec, listFiles = listFiles })
			assert.are.equal("files", rebuilt.recoveredFrom)
			local list = rebuilt:List()
			assert.are.equal(2, #list)
			assert.are.equal(second.id, list[1].id)
			assert.are.equal(first.id, list[2].id)
			assert.are.equal(CharModel.Hash(CharModel.Normalize(dkjson.decode(json2))), list[1].hash)
			assert.are.equal(62, list[1].level)
			assert.are.equal("Blood Mage", list[1].class)
			assert.are.equal("Standard", list[1].league)
			assert.are.equal(second.time, list[1].time)
			assert.is_true(list[1].pending)
			assert.is_false(list[2].pending)
			assert.are.equal("<xml1/>", rebuilt:LoadXML(first.id))
			assert.are.equal(json2, rebuilt:LoadCharJSON(second.id))
			assert.is_string(list[1].summary.headline)
			-- the rebuilt index is saved, and numbering goes on
			assert.are.equal(2, #open({ codec = fakeCodec }):List())
			assert.are.equal(3, add(rebuilt, 3).seq)
		end)
	end)

	describe("failed imports", function()
		it("marks, lists, skips and clears failed snapshots", function()
			local store = open()
			local first = add(store, 1)
			local second = add(store, 2)
			local third = add(store, 3)
			clock = START + 1000
			assert.are.equal(third, store:Update(third.id, { failed = "import error 3" }))
			assert.are.equal(first, store:Update(first.id, { failed = "import error 1" }))
			assert.are.equal("import error 1", first.failed)
			assert.are.equal(START + 1000, first.failedTime)
			assert.is_true(first.pending)

			local pending = store:Pending()
			assert.are.equal(1, #pending)
			assert.are.equal(second.id, pending[1].id)
			local failed = store:Failed()
			assert.are.equal(2, #failed)
			assert.are.equal(first.id, failed[1].id)
			assert.are.equal(third.id, failed[2].id)

			local reopened = open()
			assert.are.equal("import error 1", reopened:Get(first.id).failed)
			assert.are.equal(START + 1000, reopened:Get(first.id).failedTime)
			assert.are.equal(2, #reopened:Failed())

			-- failed = false clears it, and the snapshot is pending again
			reopened:Update(first.id, { failed = false })
			assert.is_nil(reopened:Get(first.id).failed)
			assert.is_nil(reopened:Get(first.id).failedTime)
			assert.are.equal(2, #reopened:Pending())
			assert.are.equal(first.id, reopened:Pending()[1].id)

			-- writing XML clears failed as well as pending
			reopened:Update(third.id, { xml = "<xml3/>" })
			local done = reopened:Get(third.id)
			assert.is_false(done.pending)
			assert.is_nil(done.failed)
			assert.is_nil(done.failedTime)
			assert.are.same({ }, open():Failed())
		end)
	end)
end)
