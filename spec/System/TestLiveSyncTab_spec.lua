-- Headless tests for the LiveSync "Live" tab (src/Ext/LiveSync/LiveTab.lua).
-- The tab is driven against a fake manager that implements the UI-facing contract in DESIGN.md,
-- and a fake build.liveLink (IsLive, CharKey, link, branchOf, fromSnapshot).

local T0 = 1764950400 -- 2025-12-05 16:00 UTC

local function viewport(screenW, screenH)
	-- Same tab viewport as buildMode:OnFrame (312 px side bar, 32 px top bar)
	return { x = 312, y = 32, width = screenW - 312, height = screenH - 32 }
end

local function newStore(entries)
	local store = { entries = entries }
	function store:List()
		return self.entries
	end
	function store:Get(id)
		for _, entry in ipairs(self.entries) do
			if entry.id == id then
				return entry
			end
		end
	end
	return store
end

local function sampleEntries()
	-- Newest first, like SnapshotStore:List()
	return {
		{ id = 4, time = T0 + 4000, level = 72, class = "Titan", league = "Dawn", pending = true,
			summary = { headline = "Lv 72 - +2 passives", lines = { "+ Passive: Alpha", "+ Passive: Beta" } } },
		{ id = 3, time = T0 + 3000, level = 71, class = "Titan", league = "Dawn",
			summary = { headline = "Helmet swapped", lines = { "Helmet: Old Cap -> New Cap" } } },
		{ id = 2, time = T0 + 2000, level = 70, class = "Titan", league = "Dawn",
			summary = { headline = "Lv 70", lines = { "Level 69 -> 70" } } },
		{ id = 1, time = T0, level = 68, class = "Titan", league = "Dawn",
			summary = { headline = "First snapshot", lines = { "Initial: Lv 68 Titan" } } },
	}
end

local function newManager(opts)
	opts = opts or { }
	local m = {
		calls = { },
		authed = opts.authed or false,
		now = T0 + 5000,
		settings = { clientId = "pob", pollIntervalSec = 300, characters = { } },
		stores = opts.stores or { },
		statuses = opts.statuses or { },
	}
	local function record(name, ...)
		table.insert(m.calls, { name = name, args = { ... } })
	end
	function m:Now()
		return self.now
	end
	function m:IsAuthenticated()
		return self.authed
	end
	function m:Login(callback)
		record("Login")
		self.loginCallback = callback
	end
	function m:FetchCharacterList(callback)
		record("FetchCharacterList")
		self.fetchCallback = callback
	end
	function m:LinkBuild(build, link)
		record("LinkBuild", build, link)
		if self.linkError then
			return nil, self.linkError
		end
		return (link.realm or "poe2") .. "/" .. link.name
	end
	function m:UnlinkBuild(build)
		record("UnlinkBuild", build)
	end
	function m:SyncNow(charKey)
		record("SyncNow", charKey)
	end
	function m:Status(charKey)
		return self.statuses[charKey] or { state = "idle", pendingCount = 0, snapshotCount = 0 }
	end
	function m:GetStore(charKey)
		return self.stores[charKey]
	end
	function m:DiffSnapshots(charKey, baseId, targetId)
		record("DiffSnapshots", charKey, baseId, targetId)
		return { headline = string.format("diff %s->%s", tostring(baseId), tostring(targetId)), lines = { "+ Passive: Test" } }
	end
	function m:BranchSnapshot(charKey, id, buildName)
		record("BranchSnapshot", charKey, id, buildName)
		if self.branchError then
			return nil, self.branchError
		end
		return "C:/builds/" .. buildName .. ".xml", buildName
	end
	function m:SetPollInterval(sec)
		record("SetPollInterval", sec)
		self.settings.pollIntervalSec = sec
	end
	function m:SetClientId(id)
		record("SetClientId", id)
		self.settings.clientId = id
	end
	function m:LastCall(name)
		for i = #self.calls, 1, -1 do
			if self.calls[i].name == name then
				return self.calls[i].args
			end
		end
	end
	function m:CallCount(name)
		local count = 0
		for _, call in ipairs(self.calls) do
			if call.name == name then
				count = count + 1
			end
		end
		return count
	end
	return m
end

local function fakeLink(opts)
	local link = { link = opts.link, branchOf = opts.branchOf, fromSnapshot = opts.fromSnapshot }
	function link:IsLive()
		return self.link ~= nil
	end
	function link:CharKey()
		return self.link and ((self.link.realm or "poe2") .. "/" .. self.link.name)
	end
	function link:OnBuildFrame() end
	return link
end

local function label(control)
	return StripEscapes(control:GetProperty("label") or "")
end

local function detailsText(tab)
	local out = { }
	for _, line in ipairs(tab.controls.details.list) do
		table.insert(out, StripEscapes(line[1] or ""))
	end
	return table.concat(out, "\n")
end

local function closePopups()
	while main.popups[1] do
		main:ClosePopup()
	end
end

local function indexOfId(list, id)
	for i, item in ipairs(list) do
		if item.id == id then
			return i
		end
	end
end

describe("LiveSyncTab", function()
	local originalLink
	local vp

	local function newTab(manager, linkOpts)
		build.liveLink = fakeLink(linkOpts or { })
		local tab = new("LiveSyncTab"):LiveSyncTab(build, manager)
		tab:Draw(vp, { })
		return tab
	end

	local function linkedSetup(statusOverride)
		local status = statusOverride or {
			state = "idle", lastChecked = T0 + 5000 - 180, nextPoll = T0 + 5000 + 45, lastError = "HTTP 500 from the API",
			pendingCount = 1, snapshotCount = 4, lastChange = T0 + 5000 - 7200,
		}
		local manager = newManager({
			authed = true,
			stores = { ["poe2/Hero"] = newStore(sampleEntries()) },
			statuses = { ["poe2/Hero"] = status },
		})
		local tab = newTab(manager, { link = { realm = "poe2", league = "Dawn", name = "Hero" } })
		return tab, manager
	end

	setup(function()
		LoadModule("Ext/LiveSync/LiveTab")
	end)

	before_each(function()
		newBuild()
		originalLink = build.liveLink
		closePopups()
		vp = viewport(1280, 720)
	end)

	after_each(function()
		closePopups()
		build.liveLink = originalLink
		build.unsaved = nil
		main.newMode = nil
		main.newModeArgs = nil
	end)

	it("offers to authorize when not linked and not authenticated", function()
		local manager = newManager({ authed = false })
		local tab = newTab(manager)

		assert.are.equals("UNLINKED", tab.mode)
		assert.True(tab.controls.authorize:IsShown())
		assert.False(tab.controls.loadChars:IsShown())
		assert.False(tab.controls.linkBuild:IsShown())
		assert.False(tab.controls.syncNow:IsShown())
		assert.False(tab.controls.sectionHistory:IsShown())
		assert.True(tab.controls.sectionSettings:IsShown())
		assert.truthy(label(tab.controls.unlinkedStatus):find("Not authorized", 1, true))
		assert.truthy(label(tab.controls.introLine2):find("every 5 minutes", 1, true))

		tab.controls.authorize:Click()
		assert.are.equals(1, manager:CallCount("Login"))
		tab:Draw(vp, { })
		assert.truthy(label(tab.controls.unlinkedStatus):find("Logging in", 1, true))
		assert.False(tab.controls.authorize:IsEnabled())

		-- A login that isn't completed
		manager.loginCallback(false, "No auth token")
		tab:Draw(vp, { })
		assert.True(tab.controls.authorize:IsEnabled())
		assert.truthy(label(tab.controls.unlinkedStatus):find("not completed", 1, true))

		-- A successful login loads the characters right away
		tab.controls.authorize:Click()
		manager.authed = true
		manager.loginCallback(true)
		assert.are.equals(1, manager:CallCount("FetchCharacterList"))
		tab:Draw(vp, { })
		assert.False(tab.controls.authorize:IsShown())
		assert.True(tab.controls.loadChars:IsShown())
		assert.False(tab.controls.loadChars:IsEnabled()) -- still fetching
	end)

	it("lists characters by league and links the selected one after confirmation", function()
		local manager = newManager({ authed = true })
		local tab = newTab(manager)
		assert.True(tab.controls.loadChars:IsShown())
		assert.False(tab.controls.leagueSelect:IsShown())

		tab.controls.loadChars:Click()
		assert.are.equals(1, manager:CallCount("FetchCharacterList"))
		manager.fetchCallback({
			{ name = "Zed", league = "Dawn", class = "Titan", level = 70, realm = "poe2" },
			{ name = "alpha", league = "Dawn", class = "Invoker", level = 12, realm = "poe2" },
			{ name = "Hero", league = "Standard", class = "Witch", level = 90 },
		})
		tab:Draw(vp, { })

		assert.True(tab.controls.leagueSelect:IsShown())
		assert.True(tab.controls.charSelect:IsShown())
		assert.are.equals("Reload characters", label(tab.controls.loadChars))
		local leagues = tab.controls.leagueSelect.list
		assert.are.equals(3, #leagues)
		assert.are.equals("Dawn", leagues[1].label)
		assert.are.equals("Standard", leagues[2].label)
		assert.are.equals("All leagues", leagues[3].label)
		local chars = tab.controls.charSelect.list
		assert.are.equals(2, #chars)
		assert.are.equals("alpha (Lv 12 Invoker)", chars[1].label)
		assert.are.equals("Zed (Lv 70 Titan)", chars[2].label)

		tab.controls.leagueSelect:SetSel(3)
		assert.are.equals(3, #tab.controls.charSelect.list)
		assert.are.equals("Hero (Lv 90 Witch, Standard)", tab.controls.charSelect.list[2].label)

		tab.controls.leagueSelect:SetSel(2)
		assert.are.equals(1, #tab.controls.charSelect.list)
		assert.are.equals("Hero (Lv 90 Witch)", tab.controls.charSelect.list[1].label)
		tab:Draw(vp, { })

		assert.True(tab.controls.linkBuild:IsShown())
		assert.True(tab.controls.linkBuild:IsEnabled())
		tab.controls.linkBuild:Click()
		assert.are.equals(1, #main.popups)
		assert.are.equals("Link to character", main.popups[1].title)
		assert.are.equals(0, manager:CallCount("LinkBuild"))

		main.popups[1].controls.confirm.onClick()
		assert.are.equals(0, #main.popups)
		local args = manager:LastCall("LinkBuild")
		assert.are.equals(build, args[1])
		assert.are.same({ realm = "poe2", league = "Standard", name = "Hero" }, args[2])
		assert.is_nil(tab.charList)
	end)

	it("shows character list and link errors", function()
		local manager = newManager({ authed = true })
		local tab = newTab(manager)

		tab:LoadCharacters()
		manager.fetchCallback(nil, "ratelimited")
		assert.truthy(label(tab.controls.unlinkedStatus):find("rate limiting", 1, true))
		assert.truthy(label(tab.controls.unlinkedStatus):find("in a minute", 1, true))

		tab:LoadCharacters()
		manager.fetchCallback(nil, "ratelimited", manager.now + 30)
		assert.truthy(label(tab.controls.unlinkedStatus):find("Try again in 30s", 1, true))

		tab:LoadCharacters()
		manager.fetchCallback(nil, "noauth")
		assert.truthy(label(tab.controls.unlinkedStatus):find("Not authorized", 1, true))

		tab:LoadCharacters()
		manager.fetchCallback(nil, "HTTP 500\nboom")
		assert.truthy(label(tab.controls.unlinkedStatus):find("Error: HTTP 500 boom", 1, true))

		tab:LoadCharacters()
		manager.fetchCallback({ })
		assert.truthy(label(tab.controls.unlinkedStatus):find("No PoE2 characters", 1, true))
		assert.is_nil(tab.charList)

		manager.linkError = "the build has no live link"
		tab:LinkCharacter({ name = "Hero", league = "Dawn", realm = "poe2" })
		assert.are.equals(1, #main.popups)
		assert.are.equals("Link to character", main.popups[1].title)
	end)

	it("shows the sync status and the history of a linked build", function()
		local tab, manager = linkedSetup()

		assert.are.equals("LIVE", tab.mode)
		assert.False(tab.controls.authorize:IsShown())
		assert.False(tab.controls.introLine1:IsShown())
		assert.truthy(label(tab.controls.linkedLabel):find("Linked to Hero (Dawn, poe2)", 1, true))
		assert.truthy(label(tab.controls.liveStatus):find("Watching", 1, true))
		assert.truthy(label(tab.controls.liveTiming):find("Last checked 3m ago", 1, true))
		assert.truthy(label(tab.controls.liveTiming):find("next check in 45s", 1, true))
		assert.truthy(label(tab.controls.liveInfo):find("4 snapshots", 1, true))
		assert.truthy(label(tab.controls.liveInfo):find("last change 2h ago", 1, true))
		assert.True(tab.controls.liveError:IsShown())
		assert.truthy(label(tab.controls.liveError):find("HTTP 500 from the API", 1, true))
		assert.True(tab.controls.livePending:IsShown())
		assert.truthy(label(tab.controls.livePending):find("Processing 1 new snapshot...", 1, true))
		assert.False(tab.controls.liveAuthorize:IsShown())

		-- History: newest first, newest selected; pending can't be branched
		assert.True(tab.controls.sectionHistory:IsShown())
		local list = tab.controls.snapshotList
		assert.are.equals(4, #list.list)
		assert.are.equals(4, list.selValue.id)
		assert.False(tab.controls.branchHere:IsEnabled())
		assert.truthy(StripEscapes(list:GetRowValue(3, 1, list.list[1])):find("(processing)", 1, true))
		assert.are.equals(os.date("%Y-%m-%d %H:%M", T0 + 3000), StripEscapes(list:GetRowValue(1, 2, list.list[2])))
		assert.are.equals("Lv 71", StripEscapes(list:GetRowValue(2, 2, list.list[2])))
		assert.are.equals("Helmet swapped", StripEscapes(list:GetRowValue(3, 2, list.list[2])))
		assert.are.same({ "poe2/Hero", 3, 4 }, manager:LastCall("DiffSnapshots"))
		assert.truthy(detailsText(tab):find("diff 3->4", 1, true))
		assert.truthy(detailsText(tab):find("Still being processed", 1, true))

		-- Select an older snapshot: diff with the previous one
		list:SelectIndex(2)
		tab:Draw(vp, { })
		assert.are.same({ "poe2/Hero", 2, 3 }, manager:LastCall("DiffSnapshots"))
		assert.truthy(detailsText(tab):find("diff 2->3", 1, true))
		assert.truthy(detailsText(tab):find("+ Passive: Test", 1, true))
		assert.True(tab.controls.branchHere:IsEnabled())
		local compare = tab.controls.compareSelect.list
		assert.are.equals(4, #compare)
		assert.are.equals("Previous snapshot", compare[1].label)
		assert.is_nil(indexOfId(compare, 3))

		-- Compare with a chosen snapshot
		tab.controls.compareSelect:SetSel(indexOfId(compare, 1))
		tab:Draw(vp, { })
		assert.are.same({ "poe2/Hero", 1, 3 }, manager:LastCall("DiffSnapshots"))
		local diffCalls = manager:CallCount("DiffSnapshots")
		tab:Draw(vp, { })
		assert.are.equals(diffCalls, manager:CallCount("DiffSnapshots")) -- cached while nothing changes

		-- The oldest snapshot has no base: its own summary
		list:SelectIndex(4)
		tab:Draw(vp, { })
		assert.are.equals(1, tab.controls.compareSelect.selIndex)
		assert.truthy(detailsText(tab):find("Oldest snapshot", 1, true))
		assert.truthy(detailsText(tab):find("Initial: Lv 68 Titan", 1, true))
		assert.are.equals(diffCalls, manager:CallCount("DiffSnapshots"))

		-- Sync now / Unlink
		tab.controls.syncNow:Click()
		assert.are.same({ "poe2/Hero" }, manager:LastCall("SyncNow"))
		tab.controls.unlink:Click()
		assert.are.equals("Unlink character", main.popups[1].title)
		assert.are.equals(0, manager:CallCount("UnlinkBuild"))
		main.popups[1].controls.confirm.onClick()
		assert.are.same({ build }, manager:LastCall("UnlinkBuild"))
		assert.are.equals(0, #main.popups)
	end)

	it("shows the authorize button and errors for a linked build that lost its login", function()
		local tab, manager = linkedSetup({ state = "noauth", pendingCount = 0, snapshotCount = 4 })
		manager.authed = false
		tab:Draw(vp, { })
		assert.truthy(label(tab.controls.liveStatus):find("Not authorized", 1, true))
		assert.truthy(label(tab.controls.liveTiming):find("Not checked yet", 1, true))
		assert.False(tab.controls.liveError:IsShown())
		assert.False(tab.controls.livePending:IsShown())
		assert.True(tab.controls.liveAuthorize:IsShown())
		tab.controls.liveAuthorize:Click()
		tab:Draw(vp, { })
		assert.True(tab.controls.liveAuthStatus:IsShown())
		assert.truthy(label(tab.controls.liveAuthStatus):find("Logging in", 1, true))
		manager.loginCallback(false, "invalid_client")
		tab:Draw(vp, { })
		assert.truthy(label(tab.controls.liveAuthStatus):find("Login failed: invalid_client", 1, true))
		assert.are.equals(0, manager:CallCount("FetchCharacterList")) -- only loaded when unlinked
	end)

	it("branches from the selected snapshot", function()
		local tab, manager = linkedSetup()
		tab.controls.snapshotList:SelectIndex(2)
		tab:Draw(vp, { })

		tab.controls.branchHere:Click()
		assert.are.equals(1, #main.popups)
		local popup = main.popups[1]
		assert.are.equals("Branch from snapshot", popup.title)
		assert.are.equals("Hero - " .. os.date("%Y-%m-%d %H.%M", T0 + 3000), popup.controls.edit.buf)

		popup.controls.edit:SetText("   ", true)
		assert.False(popup.controls.save.enabled)
		popup.controls.edit:SetText("Hero plan", true)
		assert.True(popup.controls.save.enabled)
		popup.controls.save.onClick()
		assert.are.equals(0, #main.popups)
		assert.are.same({ "poe2/Hero", 3, "Hero plan" }, manager:LastCall("BranchSnapshot"))
		assert.are.equals("BUILD", main.newMode)
		assert.are.equals("C:/builds/Hero plan.xml", main.newModeArgs[1])
		assert.are.equals("Hero plan", main.newModeArgs[2])
		main.newMode = nil

		-- Failure: message popup, no mode switch
		manager.branchError = "disk full"
		tab.controls.branchHere:Click()
		main.popups[1].controls.save.onClick()
		assert.is_nil(main.newMode)
		assert.are.equals(1, #main.popups)
		assert.are.equals("Branch from snapshot", main.popups[1].title)
	end)

	it("follows new snapshots and keeps an explicit selection", function()
		local entries = { sampleEntries()[3], sampleEntries()[4] }
		local store = newStore(entries)
		local manager = newManager({ authed = true, stores = { ["poe2/Hero"] = store } })
		local tab = newTab(manager, { link = { realm = "poe2", league = "Dawn", name = "Hero" } })
		local list = tab.controls.snapshotList
		assert.are.equals(2, list.selValue.id)

		-- A new snapshot arrives while the newest is selected: follow it
		table.insert(entries, 1, { id = 3, time = T0 + 3000, level = 71, pending = true, summary = { headline = "new" } })
		tab:Draw(vp, { })
		assert.are.equals(3, #list.list)
		assert.are.equals(3, list.selValue.id)

		-- It gets processed: the details are recomputed
		local diffCalls = manager:CallCount("DiffSnapshots")
		entries[1].pending = nil
		tab:Draw(vp, { })
		assert.are.equals(diffCalls + 1, manager:CallCount("DiffSnapshots"))

		-- An explicit older selection is kept when more arrive
		list:SelectIndex(2)
		table.insert(entries, 1, { id = 4, time = T0 + 4000, level = 72, summary = { headline = "newer" } })
		tab:Draw(vp, { })
		assert.are.equals(4, #list.list)
		assert.are.equals(2, list.selValue.id)
		assert.are.equals(3, list.selIndex)
	end)

	it("shows the empty history state", function()
		local manager = newManager({ authed = true, stores = { ["poe2/Hero"] = newStore({ }) } })
		local tab = newTab(manager, { link = { realm = "poe2", league = "Dawn", name = "Hero" } })
		assert.True(tab.controls.sectionHistory:IsShown())
		assert.are.equals(0, #tab.controls.snapshotList.list)
		assert.False(tab.controls.branchHere:IsEnabled())
		assert.False(tab.controls.compareSelect:IsEnabled())
		assert.truthy(detailsText(tab):find("No snapshots yet", 1, true))

		-- No store at all (manager without a user path)
		manager.stores = { }
		tab:Draw(vp, { })
		assert.True(tab.controls.sectionHistory:IsShown())
		assert.truthy(detailsText(tab):find("No snapshots yet", 1, true))
	end)

	it("shows where a branch came from and the source character's history", function()
		local manager = newManager({ authed = true, stores = { ["poe2/Hero"] = newStore(sampleEntries()) } })
		local tab = newTab(manager, { branchOf = "poe2/Hero", fromSnapshot = 2 })

		assert.are.equals("BRANCH", tab.mode)
		local text = label(tab.controls.branchLabel)
		assert.truthy(text:find("Branched from poe2/Hero at its snapshot of " .. os.date("%Y-%m-%d %H:%M", T0 + 2000) .. " (Lv 70)", 1, true))
		assert.True(tab.controls.branchNote2:IsShown())
		assert.False(tab.controls.syncNow:IsShown())
		assert.False(tab.controls.authorize:IsShown())
		assert.False(tab.controls.loadChars:IsShown())

		assert.True(tab.controls.sectionHistory:IsShown())
		assert.truthy(label(tab.controls.sectionHistory):find("read-only", 1, true))
		local list = tab.controls.snapshotList
		assert.are.equals(2, list.selValue.id)
		assert.truthy(StripEscapes(list:GetRowValue(3, 3, list.list[3])):find("(branch point)", 1, true))

		-- Branching again from a branch with unsaved changes asks first
		build.unsaved = true
		tab.controls.branchHere:Click()
		assert.are.equals("Unsaved changes", main.popups[1].title)
		main.popups[1].controls.confirm.onClick()
		assert.are.equals("Branch from snapshot", main.popups[1].title)
		main.popups[1].controls.save.onClick()
		assert.are.same({ "poe2/Hero", 2, "Hero - " .. os.date("%Y-%m-%d %H.%M", T0 + 2000) }, manager:LastCall("BranchSnapshot"))

		-- Without history for the source character the section is hidden and the raw id is shown
		manager.stores = { }
		tab:Draw(vp, { })
		assert.False(tab.controls.sectionHistory:IsShown())
		assert.truthy(label(tab.controls.branchLabel):find("Branched from poe2/Hero at snapshot 2", 1, true))
	end)

	it("applies the poll interval and the client id", function()
		local manager = newManager({ authed = true })
		local tab = newTab(manager)
		local controls = tab.controls
		assert.are.equals("5", controls.pollEdit.buf)
		assert.are.equals("pob", controls.clientEdit.buf)
		assert.False(controls.pollApply:IsEnabled())
		assert.False(controls.clientApply:IsEnabled())

		controls.pollEdit:SetText("10")
		assert.True(controls.pollApply:IsEnabled())
		controls.pollApply:Click()
		assert.are.same({ 600 }, manager:LastCall("SetPollInterval"))
		tab:Draw(vp, { })
		assert.are.equals("10", controls.pollEdit.buf)
		assert.False(controls.pollApply:IsEnabled())

		-- Enter applies, and the minimum is one minute
		controls.pollEdit:SetText("0")
		controls.pollEdit.enterFunc()
		assert.are.same({ 60 }, manager:LastCall("SetPollInterval"))
		assert.are.equals("1", controls.pollEdit.buf)

		-- A change made elsewhere shows up
		manager.settings.pollIntervalSec = 900
		tab:Draw(vp, { })
		assert.are.equals("15", controls.pollEdit.buf)

		-- Client id: confirm, because it logs out
		controls.clientEdit:SetText(" mine ")
		assert.True(controls.clientApply:IsEnabled())
		controls.clientApply:Click()
		assert.are.equals("OAuth client id", main.popups[1].title)
		assert.are.equals(0, manager:CallCount("SetClientId"))
		main.popups[1].controls.confirm.onClick()
		assert.are.same({ "mine" }, manager:LastCall("SetClientId"))
		tab:Draw(vp, { })
		assert.are.equals("mine", controls.clientEdit.buf)
		assert.False(controls.clientApply:IsEnabled())
	end)

	it("fits the window at several sizes", function()
		local function within(control, area)
			local x, y = control:GetPos()
			local width, height = control:GetSize()
			return x >= area.x and y >= area.y and x + width <= area.x + area.width and y + height <= area.y + area.height
		end
		local sizes = { { 1280, 720 }, { 1920, 1080 }, { 1024, 768 }, { 800, 600 } }
		for _, size in ipairs(sizes) do
			vp = viewport(size[1], size[2])
			local tab = linkedSetup()
			tab:Draw(vp, { })
			local controls = tab.controls
			assert.True(within(controls.sectionLive, vp), "live section at " .. size[1])
			assert.True(within(controls.sectionSettings, vp), "settings section at " .. size[1])
			assert.True(within(controls.sectionHistory, vp), "history section at " .. size[1])
			local historyArea = { }
			historyArea.x, historyArea.y = controls.sectionHistory:GetPos()
			historyArea.width, historyArea.height = controls.sectionHistory:GetSize()
			assert.True(within(controls.snapshotList, historyArea), "snapshot list at " .. size[1])
			assert.True(within(controls.details, historyArea), "details at " .. size[1])
			local listX = controls.snapshotList:GetPos()
			local listW = controls.snapshotList:GetSize()
			local detailsX = controls.details:GetPos()
			assert.True(listX + listW < detailsX, "list and details overlap at " .. size[1])
			if vp.width < 870 then
				assert.True(tab.layout.stacked)
				local _, liveY = controls.sectionLive:GetPos()
				local _, settingsY = controls.sectionSettings:GetPos()
				assert.True(settingsY > liveY)
			else
				assert.False(tab.layout.stacked)
				local liveX = controls.sectionLive:GetPos()
				local liveW = controls.sectionLive:GetSize()
				local settingsX = controls.sectionSettings:GetPos()
				assert.True(liveX + liveW < settingsX)
			end
			-- The other modes draw at this size too
			newTab(newManager({ authed = false }))
			local branch = newTab(newManager({ stores = { ["poe2/Hero"] = newStore(sampleEntries()) } }), { branchOf = "poe2/Hero", fromSnapshot = 2 })
			assert.True(within(branch.controls.sectionHistory, vp), "branch history at " .. size[1])
		end
	end)

	it("draws through the build's frame when the LiveSync engine is present", function()
		if not (main.liveSync and build.liveLink and build.liveLink.OnBuildFrame) then
			pending("LiveSync engine hooks are not available")
			return
		end
		-- An error prompt left by an earlier spec would hide ours (ShowErrMsg keeps the first one)
		local promptBefore = launch.promptMsg
		launch.promptMsg = nil
		build.viewMode = "LIVE"
		runCallback("OnFrame")
		runCallback("OnFrame")
		local promptAfter = launch.promptMsg
		launch.promptMsg = promptBefore
		build.viewMode = "TREE"
		assert.is_nil(promptAfter, tostring(promptAfter))
		assert.is_nil(build.liveLink.tabError)
		assert.is_not_nil(build.liveLink.tab)
		assert.are.equals("UNLINKED", build.liveLink.tab.mode)
	end)
end)

-- The tab against the real Manager, SnapshotStore and BuildLink, fed with the LiveSync fixtures.
describe("LiveSyncTab with the real manager", function()
	local Manager = LoadModule("Ext/LiveSync/Manager")
	local FIXTURES = "../spec/System/fixtures/LiveSync/"
	local CHAR_NAME = "LiveSyncWitch"
	local CHAR_KEY = "poe2/" .. CHAR_NAME
	local counter = 0
	local tmpDir, manager, clockNow
	local originalLiveSync, originalBuildPath, originalPrompt

	local function fixture(name)
		local file = assert(io.open(FIXTURES .. name .. ".json", "rb"), "missing fixture " .. name)
		local text = file:read("*a")
		file:close()
		return text
	end

	local function makeDir(path)
		os.execute('mkdir -p "' .. path .. '"')
	end

	local function frame()
		runCallback("OnFrame")
		assert.is_nil(launch.promptMsg)
	end

	before_each(function()
		counter = counter + 1
		tmpDir = string.format("/tmp/livesync_tab_spec_%d_%d/", os.time(), counter)
		os.execute('rm -rf "' .. tmpDir .. '"')
		makeDir(tmpDir .. "Builds")
		clockNow = 1700000000
		originalLiveSync = main.liveSync
		originalBuildPath = main.buildPath
		originalPrompt = launch.promptMsg
		launch.promptMsg = nil
		main.buildPath = tmpDir .. "Builds/"
		-- Signed out: the manager never polls, the spec feeds the answers itself
		manager = Manager.new(main, {
			api = { ERROR_NO_AUTH = "No auth token", DownloadCharacter = function() error("no requests expected") end },
			now = function() return clockNow end,
			userPath = tmpDir,
			makeDir = makeDir,
		})
		assert.is_nil(manager.broken)
		main.liveSync = manager
		newBuild()
	end)

	after_each(function()
		closePopups()
		launch.promptMsg = originalPrompt
		main.newMode = nil
		main.newModeArgs = nil
		main.liveSync = originalLiveSync
		main.buildPath = originalBuildPath
		newBuild()
		os.execute('rm -rf "' .. tmpDir .. '"')
	end)

	it("links, shows synced snapshots, branches and opens the branch", function()
		build.viewMode = "LIVE"
		frame()
		local tab = build.liveLink.tab
		assert.is_not_nil(tab, tostring(build.liveLink.tabError))
		assert.are.equals("UNLINKED", tab.mode)
		assert.True(tab.controls.authorize:IsShown())

		tab:LinkCharacter({ name = CHAR_NAME, league = "Standard", realm = "poe2" })
		assert.True(build.liveLink:IsLive())
		assert.are.equals(0, #main.popups)

		-- A new character state: pending until the build's frame imports it
		assert.are.equals("changed", manager:HandleResponse(CHAR_KEY, fixture("char_base")))
		local vp = viewport(1280, 720)
		tab:Draw(vp, { })
		assert.are.equals("LIVE", tab.mode)
		local list = tab.controls.snapshotList
		assert.are.equals(1, #list.list)
		assert.True(list.list[1].pending)
		assert.truthy(label(tab.controls.livePending):find("Processing 1 new snapshot", 1, true))
		assert.truthy(label(tab.controls.liveStatus):find("Not authorized", 1, true))
		assert.True(tab.controls.liveAuthorize:IsShown())
		assert.False(tab.controls.branchHere:IsEnabled())

		frame()
		assert.are.equals(0, #main.popups)
		assert.are.equals(1, #list.list)
		assert.False(list.list[1].pending == true)
		assert.False(tab.controls.livePending:IsShown())
		assert.True(tab.controls.branchHere:IsEnabled())
		assert.truthy(detailsText(tab):find("Oldest snapshot", 1, true))
		assert.truthy(detailsText(tab):find(StripEscapes(list.list[1].summary.headline), 1, true))

		-- Level up: the newest is selected and diffed with the previous one
		clockNow = clockNow + 300
		assert.are.equals("changed", manager:HandleResponse(CHAR_KEY, fixture("char_levelup")))
		frame()
		assert.are.equals(2, #list.list)
		assert.are.equals(list.list[1], list.selValue)
		local diff = manager:DiffSnapshots(CHAR_KEY, list.list[2].id, list.list[1].id)
		assert.truthy(detailsText(tab):find(StripEscapes(diff.headline), 1, true))
		assert.truthy(detailsText(tab):find("61", 1, true))
		assert.truthy(label(tab.controls.liveInfo):find("2 snapshots", 1, true))

		-- Branch from the first snapshot and open it
		list:SelectIndex(2)
		local branchedId = list.selValue.id
		tab.controls.branchHere:Click()
		assert.are.equals("Branch from snapshot", main.popups[1].title)
		main.popups[1].controls.save.onClick()
		assert.are.equals(0, #main.popups)
		assert.are.equals("BUILD", main.newMode)
		local path = main.newModeArgs[1]
		local file = io.open(path, "r")
		assert.is_not_nil(file, path)
		file:close()

		frame() -- switches to the branch build
		assert.are.equals(path, build.dbFileName)
		assert.False(build.liveLink:IsLive())
		assert.are.equals(CHAR_KEY, build.liveLink.branchOf)
		assert.are.equals(branchedId, build.liveLink.fromSnapshot)
		build.viewMode = "LIVE"
		frame()
		local branchTab = build.liveLink.tab
		assert.is_not_nil(branchTab, tostring(build.liveLink.tabError))
		assert.are.equals("BRANCH", branchTab.mode)
		assert.truthy(label(branchTab.controls.branchLabel):find("Branched from " .. CHAR_KEY .. " at its snapshot of", 1, true))
		assert.True(branchTab.controls.sectionHistory:IsShown())
		assert.are.equals(2, #branchTab.controls.snapshotList.list)
		assert.are.equals(branchedId, branchTab.controls.snapshotList.selValue.id)
	end)

	it("unlinks through the confirmation popup", function()
		build.viewMode = "LIVE"
		frame()
		local tab = build.liveLink.tab
		tab:LinkCharacter({ name = CHAR_NAME, league = "Standard", realm = "poe2" })
		assert.are.equals("changed", manager:HandleResponse(CHAR_KEY, fixture("char_base")))
		frame()
		assert.are.equals("LIVE", tab.mode)
		tab.controls.unlink:Click()
		main.popups[1].controls.confirm.onClick()
		assert.False(build.liveLink:IsLive())
		frame()
		assert.are.equals("UNLINKED", tab.mode)
		assert.False(tab.controls.sectionHistory:IsShown())
	end)
end)
