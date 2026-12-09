-- Headless end-to-end run of the live sync engine: link a build, feed it the fixture timeline in
-- spec/System/fixtures/LiveSync/ (see its README.md), import each snapshot into the build, branch.
describe("LiveSync integration", function()
	local Manager = LoadModule("Ext/LiveSync/Manager")

	local FIXTURES = "../spec/System/fixtures/LiveSync/"
	local CHAR_NAME = "LiveSyncWitch"
	local CHAR_KEY = "poe2/" .. CHAR_NAME
	local START = 1700000000
	local tmpCounter = 0
	local tmpDir, manager, clockNow, api
	local originalLiveSync, originalBuildPath, originalConfirmPopup

	local function readFile(path)
		local file = io.open(path, "rb")
		if not file then
			return nil
		end
		local text = file:read("*a")
		file:close()
		return text
	end

	local function fixture(name)
		local text = readFile(FIXTURES .. name .. ".json")
		assert(text, "missing fixture " .. name)
		return text
	end

	local function makeDir(path)
		os.execute('mkdir -p "' .. path .. '"')
	end

	local function writeFile(path, text)
		local file = assert(io.open(path, "wb"))
		file:write(text)
		file:close()
	end

	-- One frame, one second later (the edit check runs at most once per second)
	local function frame()
		clockNow = clockNow + 1
		runCallback("OnFrame")
	end

	-- An unallocated tree node next to the allocated ones
	local function allocatableNode()
		for _, node in pairs(build.spec.nodes) do
			if not node.alloc and node.path and #node.path == 1 and not node.ascendancyName and (node.type == "Normal" or node.type == "Notable") then
				return node
			end
		end
		error("no allocatable node")
	end

	-- Headline and lines of a summary as one string, for substring checks.
	local function summaryText(summary)
		local parts = { summary.headline or "" }
		for _, line in ipairs(summary.lines or { }) do
			table.insert(parts, type(line) == "table" and tostring(line.text or line[1] or "") or tostring(line))
		end
		return table.concat(parts, "\n")
	end

	local function findNode(root, elem)
		for _, node in ipairs(root) do
			if type(node) == "table" and node.elem == elem then
				return node
			end
		end
	end

	local function countAllocated(spec)
		local count = 0
		for _ in pairs(spec.allocNodes) do
			count = count + 1
		end
		return count
	end

	local function equippedName(slotName)
		local slot = build.itemsTab.slots[slotName]
		local item = slot and build.itemsTab.items[slot.selItemId]
		return item and item.name
	end

	-- HandleResponse, failing with the manager's error message
	local function feed(fixtureName, expected)
		local result = manager:HandleResponse(CHAR_KEY, fixture(fixtureName))
		assert.are.equals(expected or "changed", result, tostring(manager:Status(CHAR_KEY).lastError))
	end

	local function materialize()
		local imported = manager:MaterializeNext(build)
		assert.True(imported, tostring(manager:Status(CHAR_KEY).lastError))
	end

	local function linkAndImport(fixtureName)
		manager:LinkBuild(build, { realm = "poe2", league = "Standard", name = CHAR_NAME })
		feed(fixtureName)
		materialize()
	end

	before_each(function()
		tmpCounter = tmpCounter + 1
		tmpDir = string.format("/tmp/livesync_integration_spec_%d_%d/", os.time(), tmpCounter)
		os.execute('rm -rf "' .. tmpDir .. '"')
		makeDir(tmpDir .. "Builds")
		clockNow = START
		-- Signed out: OnFrame never polls, the spec feeds the answers itself
		api = { ERROR_NO_AUTH = "No auth token", DownloadCharacter = function() error("no requests expected") end }
		originalLiveSync = main.liveSync
		originalBuildPath = main.buildPath
		originalConfirmPopup = main.OpenConfirmPopup
		main.buildPath = tmpDir .. "Builds/"
		manager = Manager.new(main, {
			api = api,
			now = function() return clockNow end,
			userPath = tmpDir,
			makeDir = makeDir,
		})
		assert.is_nil(manager.broken)
		main.liveSync = manager
		newBuild()
		assert.are.equals(manager, build.liveLink.manager)
	end)

	after_each(function()
		while main.popups[1] do
			main:ClosePopup()
		end
		main.OpenConfirmPopup = originalConfirmPopup
		main.liveSync = originalLiveSync
		main.buildPath = originalBuildPath
		newBuild()
		os.execute('rm -rf "' .. tmpDir .. '"')
	end)

	it("adds the Live button and an empty LiveSync section to every build", function()
		assert.is_not_nil(build.controls.modeLive)
		assert.are.equals(build.liveLink, build.savers["LiveSync"])
		assert.False(build.liveLink:IsLive())
		local dbXML = common.xml.ParseXML(build:SaveDB("test"))
		local node = findNode(dbXML[1], "LiveSync")
		assert.is_not_nil(node)
		assert.is_nil(node.attrib.character)
	end)

	it("links an unsaved build, saving it as a live build file", function()
		local charKey = manager:LinkBuild(build, { realm = "poe2", league = "Standard", name = CHAR_NAME })
		assert.are.equals(CHAR_KEY, charKey)
		assert.True(build.liveLink:IsLive())
		assert.are.equals(main.buildPath .. "Live - " .. CHAR_NAME .. ".xml", build.dbFileName)
		assert.are.equals("Live - " .. CHAR_NAME, build.buildName)
		local dbXML = common.xml.ParseXML(readFile(build.dbFileName))
		local node = findNode(dbXML[1], "LiveSync")
		assert.are.equals(CHAR_NAME, node.attrib.character)
		assert.are.equals("poe2", node.attrib.realm)
		assert.are.equals("Standard", node.attrib.league)
		local entry = manager.settings.characters[CHAR_KEY]
		assert.are.equals(build.dbFileName, entry.buildFile)
		assert.True(readFile(tmpDir .. "LiveSync/settings.json") ~= nil)

		-- Reopening the file restores the link
		main:SetMode("BUILD", build.dbFileName, build.buildName)
		runCallback("OnFrame")
		assert.True(build.liveLink:IsLive())
		assert.are.equals(CHAR_KEY, build.liveLink:CharKey())

		manager:UnlinkBuild(build)
		assert.False(build.liveLink:IsLive())
		assert.is_nil(manager.settings.characters[CHAR_KEY])
		node = findNode(common.xml.ParseXML(readFile(build.dbFileName))[1], "LiveSync")
		assert.is_nil(node.attrib.character)
	end)

	it("imports a snapshot into the build and stores its XML and stats", function()
		linkAndImport("char_base")

		assert.are.equals(60, build.characterLevel)
		assert.True(countAllocated(build.spec) > 10)
		assert.True(#build.skillsTab.socketGroupList > 0)
		assert.matches("^Doom Crown", equippedName("Helmet"))

		local store = manager:GetStore(CHAR_KEY)
		local entry = store:List()[1]
		assert.False(entry.pending == true)
		assert.is_table(entry.stats)
		assert.True(entry.stats.Life > 0)
		local xmlText = store:LoadXML(entry.id)
		assert.is_string(xmlText)
		assert.matches("<PathOfBuilding2", xmlText)
		assert.are.equals(0, #store:Pending())
		assert.False(manager:MaterializeNext(build))
		-- Saved after the last pending snapshot
		assert.False(build.modFlag)
		assert.matches("Doom Crown", readFile(build.dbFileName))

		-- Reopening the mirror neither re-imports nor shows the edit warning
		main:SetMode("BUILD", build.dbFileName, build.buildName)
		runCallback("OnFrame")
		runCallback("OnFrame")
		assert.True(build.liveLink:IsLive())
		assert.matches("^Doom Crown", equippedName("Helmet"))
		assert.is_nil(main.popups[1])
		assert.are.equals(1, #store:List())
	end)

	it("walks the fixture timeline with summaries and stat deltas", function()
		linkAndImport("char_base")
		local store = manager:GetStore(CHAR_KEY)
		local base = store:List()[1]
		assert.True(base.summary ~= nil)

		-- Same build, only volatile data differs
		clockNow = clockNow + 300
		feed("char_noise", "unchanged")
		assert.are.equals(1, #store:List())
		assert.are.equals(clockNow, store.index.meta.lastChecked)

		-- Level 61 and two more passives
		clockNow = clockNow + 300
		feed("char_levelup")
		local pendingSummary = summaryText(store:List()[1].summary)
		assert.matches("61", pendingSummary)
		-- Imported by the build's frame hook, as in the app
		runCallback("OnFrame")
		local levelup = store:List()[1]
		assert.False(levelup.pending == true)
		assert.are.equals(61, build.characterLevel)
		assert.are.equals(61, levelup.level)
		local text = summaryText(levelup.summary)
		assert.matches("61", text)
		assert.matches("passive", text:lower())
		assert.matches("Life", text)
		assert.True(levelup.stats.Life > base.stats.Life)

		-- New helmet with more life and energy shield
		clockNow = clockNow + 300
		feed("char_gear")
		materialize()
		local gear = store:List()[1]
		assert.matches("^Gale Crown", equippedName("Helmet"))
		text = summaryText(gear.summary)
		assert.matches("Helmet", text)
		assert.True(gear.stats.Life > levelup.stats.Life)
		assert.True(gear.stats.EnergyShield > levelup.stats.EnergyShield)

		-- New skill and a support swap
		clockNow = clockNow + 300
		feed("char_gems")
		materialize()
		local gems = store:List()[1]
		text = summaryText(gems.summary)
		assert.matches("Solar Orb", text)
		assert.matches("Fork", text)

		assert.are.equals(4, #store:List())
		assert.are.equals(0, #store:Pending())
		local status = manager:Status(CHAR_KEY)
		assert.are.equals(4, status.snapshotCount)
		assert.are.equals(0, status.pendingCount)

		-- Diff across the whole timeline, with stat deltas
		local diff = manager:DiffSnapshots(CHAR_KEY, base.id, gems.id)
		text = summaryText(diff)
		assert.matches("61", text)
		assert.matches("Helmet", text)
		assert.matches("Solar Orb", text)
		assert.matches("Life", text)
	end)

	it("imports several pending snapshots in order, one per frame", function()
		manager:LinkBuild(build, { realm = "poe2", league = "Standard", name = CHAR_NAME })
		for _, name in ipairs({ "char_base", "char_levelup", "char_gear" }) do
			clockNow = clockNow + 300
			feed(name)
		end
		local store = manager:GetStore(CHAR_KEY)
		assert.are.equals(3, #store:Pending())
		runCallback("OnFrame")
		assert.are.equals(2, #store:Pending())
		assert.are.equals(60, build.characterLevel)
		runCallback("OnFrame")
		runCallback("OnFrame")
		assert.are.equals(0, #store:Pending())
		assert.matches("^Gale Crown", equippedName("Helmet"))
		for _, entry in ipairs(store:List()) do
			assert.is_table(entry.stats)
			assert.is_string(store:LoadXML(entry.id))
		end
		-- No popup is open, so nothing blocked the imports; the import itself didn't trip the edit warning
		assert.is_nil(main.popups[1])
	end)

	it("does not import while a popup is open", function()
		manager:LinkBuild(build, { realm = "poe2", league = "Standard", name = CHAR_NAME })
		feed("char_base")
		main:OpenMessagePopup("Test", "blocking")
		runCallback("OnFrame")
		assert.are.equals(1, #manager:GetStore(CHAR_KEY):Pending())
		main:ClosePopup()
		runCallback("OnFrame")
		assert.are.equals(0, #manager:GetStore(CHAR_KEY):Pending())
	end)

	it("branches a snapshot into an editable build without the live link", function()
		linkAndImport("char_base")
		local store = manager:GetStore(CHAR_KEY)
		local entry = store:List()[1]
		local path, name = manager:BranchSnapshot(CHAR_KEY, entry.id)
		assert.is_string(path, name)
		assert.are.equals(main.buildPath .. name .. ".xml", path)

		local dbXML = common.xml.ParseXML(readFile(path))
		local node = findNode(dbXML[1], "LiveSync")
		assert.is_nil(node.attrib.character)
		assert.is_nil(node.attrib.realm)
		assert.are.equals(CHAR_KEY, node.attrib.branchOf)
		assert.are.equals(tostring(entry.id), node.attrib.fromSnapshot)
		assert.are.equals("TREE", findNode(dbXML[1], "Build").attrib.viewMode)

		-- A second branch of the same snapshot gets its own file
		local path2 = manager:BranchSnapshot(CHAR_KEY, entry.id)
		assert.are_not.equals(path, path2)

		main:SetMode("BUILD", path, name)
		runCallback("OnFrame")
		assert.False(build.liveLink:IsLive())
		assert.are.equals(CHAR_KEY, build.liveLink.branchOf)
		assert.matches("^Doom Crown", equippedName("Helmet"))
		assert.are.equals(main.buildPath .. "Live - " .. CHAR_NAME .. ".xml", manager.settings.characters[CHAR_KEY].buildFile)
		-- Saving the branch keeps branchOf
		node = findNode(common.xml.ParseXML(build:SaveDB("branch"))[1], "LiveSync")
		assert.are.equals(CHAR_KEY, node.attrib.branchOf)

		assert.is_nil(manager:BranchSnapshot(CHAR_KEY, 9999))
	end)

	it("warns once when the live mirror's tree or items are edited, and branches the edited state", function()
		linkAndImport("char_base")
		local liveFile = build.dbFileName
		local confirmCalls = { }
		main.OpenConfirmPopup = function(_, title, msg, confirmLabel, onConfirm, extraLabel, onExtra)
			table.insert(confirmCalls, { title = title, msg = msg, confirmLabel = confirmLabel, onConfirm = onConfirm, extraLabel = extraLabel, onExtra = onExtra })
		end

		-- Config changes are allowed
		build.configTab.modFlag = true
		frame()
		assert.are.equals(0, #confirmCalls)

		-- Viewing weapon set II and back marks the items as modified, but changes nothing
		build.itemsTab.controls.weaponSwap2.onClick()
		assert.True(build.itemsTab.modFlag)
		frame()
		frame()
		build.itemsTab.controls.weaponSwap1.onClick()
		frame()
		assert.are.equals(0, #confirmCalls)

		-- Allocating a node is an edit
		local node = allocatableNode()
		build.spec:AllocNode(node)
		build.spec.modFlag = true
		build.buildFlag = true
		frame()
		assert.are.equals(1, #confirmCalls)
		assert.matches(CHAR_NAME, confirmCalls[1].msg)
		assert.are.equals("Branch", confirmCalls[1].confirmLabel)
		assert.are.equals("Unlink", confirmCalls[1].extraLabel)
		build.itemsTab.modFlag = true
		frame()
		assert.are.equals(1, #confirmCalls)

		-- Branch from the edited state
		build.characterLevelAutoMode = false
		build.characterLevel = 42
		confirmCalls[1].onConfirm()
		-- The switch is requested from the build's frame, and happens on the next one
		runCallback("OnFrame")
		assert.True(build.liveLink:IsLive())
		runCallback("OnFrame")
		assert.False(build.liveLink:IsLive())
		assert.are.equals(CHAR_KEY, build.liveLink.branchOf)
		assert.are.equals(42, build.characterLevel)
		assert.True(build.spec.allocNodes[node.id] ~= nil)
		assert.are_not.equals(liveFile, build.dbFileName)
		-- The mirror's file wasn't overwritten with the edits
		local liveXML = common.xml.ParseXML(readFile(liveFile))
		assert.are.equals("60", findNode(liveXML[1], "Build").attrib.level)
	end)

	it("tracks a live build file again when its character isn't tracked", function()
		linkAndImport("char_base")
		local liveFile, liveName = build.dbFileName, build.buildName
		manager:Untrack(CHAR_KEY)
		assert.is_nil(manager.settings.characters[CHAR_KEY])
		main:SetMode("BUILD", liveFile, liveName)
		runCallback("OnFrame")
		assert.True(build.liveLink:IsLive())
		local entry = manager.settings.characters[CHAR_KEY]
		assert.is_not_nil(entry)
		assert.are.equals(CHAR_NAME, entry.name)
		assert.are.equals("Standard", entry.league)
		assert.are.equals(liveFile, entry.buildFile)
	end)

	it("turns a copy of the live build file into a branch", function()
		linkAndImport("char_base")
		local store = manager:GetStore(CHAR_KEY)
		local liveFile, liveName = build.dbFileName, build.buildName
		local copyPath = main.buildPath .. "Copy of the mirror.xml"
		writeFile(copyPath, readFile(liveFile))
		clockNow = clockNow + 300
		feed("char_levelup")

		main:SetMode("BUILD", copyPath, "Copy of the mirror")
		runCallback("OnFrame")
		runCallback("OnFrame")
		assert.False(build.liveLink:IsLive())
		assert.are.equals(CHAR_KEY, build.liveLink.branchOf)
		assert.are.equals(CHAR_KEY, build.liveLink.demotedFrom)
		assert.are.equals(60, build.characterLevel)
		assert.are.equals(1, #store:Pending())
		assert.are.equals(liveFile, manager.settings.characters[CHAR_KEY].buildFile)
		local node = findNode(common.xml.ParseXML(build:SaveDB("copy"))[1], "LiveSync")
		assert.is_nil(node.attrib.character)
		assert.are.equals(CHAR_KEY, node.attrib.branchOf)

		-- The mirror itself is still live and picks up the pending snapshot
		main:SetMode("BUILD", liveFile, liveName)
		runCallback("OnFrame")
		assert.True(build.liveLink:IsLive())
		assert.are.equals(0, #store:Pending())
		assert.are.equals(61, build.characterLevel)
	end)

	it("adopts a copy when the mirror's file is gone (renamed in the build list)", function()
		linkAndImport("char_base")
		local liveFile = build.dbFileName
		-- Renamed while closed (closing may save it in dev mode)
		newBuild()
		local renamed = main.buildPath .. "Renamed mirror.xml"
		writeFile(renamed, readFile(liveFile))
		os.remove(liveFile)
		main:SetMode("BUILD", renamed, "Renamed mirror")
		runCallback("OnFrame")
		assert.True(build.liveLink:IsLive())
		assert.are.equals(renamed, manager.settings.characters[CHAR_KEY].buildFile)
	end)

	it("turns a live build without a file (an import code) into a branch", function()
		linkAndImport("char_base")
		local store = manager:GetStore(CHAR_KEY)
		local xmlText = store:LoadXML(store:List()[1].id)
		clockNow = clockNow + 300
		feed("char_levelup")
		loadBuildFromXML(xmlText, "Imported")
		assert.False(build.liveLink:IsLive())
		assert.are.equals(CHAR_KEY, build.liveLink.branchOf)
		runCallback("OnFrame")
		assert.are.equals(1, #store:Pending())
		assert.are.equals(60, build.characterLevel)

		-- Not re-tracked either when the character isn't tracked
		manager:Untrack(CHAR_KEY)
		loadBuildFromXML(xmlText, "Imported again")
		assert.False(build.liveLink:IsLive())
		assert.is_nil(manager.settings.characters[CHAR_KEY])
	end)

	it("turns the build into a branch when the mirror is saved under another name", function()
		linkAndImport("char_base")
		local liveFile = build.dbFileName
		runCallback("OnFrame")
		-- What the Save As popup does
		local savedAs = main.buildPath .. "Saved as.xml"
		build.dbFileName = savedAs
		build.buildName = "Saved as"
		build:SaveDBFile()
		runCallback("OnFrame")
		assert.False(build.liveLink:IsLive())
		assert.are.equals(CHAR_KEY, build.liveLink.branchOf)
		assert.True(build.modFlag)
		assert.are.equals(liveFile, manager.settings.characters[CHAR_KEY].buildFile)
		build:SaveDBFile()
		local node = findNode(common.xml.ParseXML(readFile(savedAs))[1], "LiveSync")
		assert.is_nil(node.attrib.character)
		assert.are.equals(CHAR_KEY, node.attrib.branchOf)
		node = findNode(common.xml.ParseXML(readFile(liveFile))[1], "LiveSync")
		assert.are.equals(CHAR_NAME, node.attrib.character)
	end)

	describe("when an import fails", function()
		local realApply

		before_each(function()
			realApply = manager.Importer.Apply
		end)

		-- Imports the items, then fails: a half-imported build
		local function failingApply(build, char)
			build.importTab:ImportItemsAndSkills(char)
			error("simulated import failure")
		end

		it("marks the snapshot failed, imports the newer ones and never goes back to it", function()
			manager:LinkBuild(build, { realm = "poe2", league = "Standard", name = CHAR_NAME })
			local calls = 0
			manager.Importer = { Apply = function(b, char)
				calls = calls + 1
				if calls == 2 then
					return failingApply(b, char)
				end
				return realApply(b, char)
			end }
			for _, name in ipairs({ "char_base", "char_levelup", "char_gear" }) do
				clockNow = clockNow + 300
				feed(name)
			end
			local store = manager:GetStore(CHAR_KEY)
			local levelupId = store:List()[2].id
			runCallback("OnFrame")
			runCallback("OnFrame")
			assert.matches("simulated import failure", store:Get(levelupId).failed)
			assert.matches("simulated import failure", manager:Status(CHAR_KEY).lastError)
			runCallback("OnFrame")
			assert.are.equals(0, #store:Pending())
			assert.matches("^Gale Crown", equippedName("Helmet"))
			assert.matches("Gale Crown", readFile(build.dbFileName))
			assert.is_nil(manager:BranchSnapshot(CHAR_KEY, levelupId))

			-- Next session: the failed snapshot stays failed, the mirror stays at the newest snapshot
			local liveFile, liveName = build.dbFileName, build.buildName
			manager = Manager.new(main, { api = api, now = function() return clockNow end, userPath = tmpDir, makeDir = makeDir })
			main.liveSync = manager
			main:SetMode("BUILD", liveFile, liveName)
			runCallback("OnFrame")
			runCallback("OnFrame")
			assert.matches("^Gale Crown", equippedName("Helmet"))
			assert.are.equals(61, build.characterLevel)
			store = manager:GetStore(CHAR_KEY)
			assert.is_nil(store:LoadXML(levelupId))
			assert.is_string(store:Get(levelupId).failed)
		end)

		it("puts the build back to its newest imported snapshot when the last import fails", function()
			linkAndImport("char_base")
			manager.Importer = { Apply = function(b, char)
				if char.level == 61 then
					return failingApply(b, char)
				end
				return realApply(b, char)
			end }
			clockNow = clockNow + 300
			feed("char_gear")
			assert.False(manager:MaterializeNext(build))
			assert.matches("^Doom Crown", equippedName("Helmet"))
			assert.are.equals(60, build.characterLevel)
			assert.False(build.modFlag)
			local saved = readFile(build.dbFileName)
			assert.matches("Doom Crown", saved)
			assert.is_nil(saved:find("Gale Crown", 1, true))
			assert.are.equals(0, #manager:GetStore(CHAR_KEY):Pending())
		end)

		it("reloads the build from its file when no snapshot was imported yet", function()
			manager:LinkBuild(build, { realm = "poe2", league = "Standard", name = CHAR_NAME })
			local levelBefore = build.characterLevel
			manager.Importer = { Apply = failingApply }
			feed("char_base")
			runCallback("OnFrame")
			runCallback("OnFrame")
			assert.True(build.liveLink:IsLive())
			assert.are.equals(levelBefore, build.characterLevel)
			assert.is_nil(equippedName("Helmet"))
			runCallback("OnFrame")
			local store = manager:GetStore(CHAR_KEY)
			assert.are.equals(0, #store:Pending())
			assert.is_string(store:List()[1].failed)
			assert.is_nil(equippedName("Helmet"))
		end)
	end)

	it("keeps the LiveSync section and leaves the Live view when the engine is broken", function()
		linkAndImport("char_base")
		build.viewMode = "LIVE"
		build:SaveDBFile()
		local liveFile, liveName = build.dbFileName, build.buildName
		local brokenManager = Manager.new(main, { api = api, now = function() return clockNow end, userPath = tmpDir, makeDir = makeDir })
		brokenManager.broken = "simulated"
		main.liveSync = brokenManager
		main:SetMode("BUILD", liveFile, liveName)
		runCallback("OnFrame")
		assert.is_nil(build.liveLink)
		assert.are.equals("TREE", build.viewMode)
		local node = findNode(common.xml.ParseXML(build:SaveDB("broken"))[1], "LiveSync")
		assert.are.equals(CHAR_NAME, node.attrib.character)
		assert.are.equals("Standard", node.attrib.league)
		assert.are.equals("poe2", node.attrib.realm)
	end)
end)
