-- Path of Building (fork)
--
-- Class: Live Sync Tab
-- The "Live" tab of a build: link the build to a PoE2 character, show the sync status,
-- LiveSync settings and the snapshot history (diffs, "Branch from here").
-- UI only: talks to the LiveSync Manager's UI API and to build.liveLink (see DESIGN.md).
--
local ipairs = ipairs
local t_insert = table.insert
local t_sort = table.sort
local s_format = string.format
local m_max = math.max
local m_min = math.min
local m_floor = math.floor

-- Layout
local SETTINGS_WIDTH = 400
local LIVE_MAX_WIDTH = 720
local LIVE_MIN_WIDTH = 440
-- Below this tab width the Settings section goes under the Live character section
local STACK_WIDTH = LIVE_MIN_WIDTH + SETTINGS_WIDTH + 30
local SECTION_GAP = 18
local DROPDOWN_X = 90

local buildNameFilter = "\\/:%*%?\"<>|%c"

local stateLabels = {
	idle = colorCodes.POSITIVE .. "Watching",
	fetching = "^7Checking now...",
	waiting = colorCodes.WARNING .. "Waiting for the API rate limit",
	backoff = colorCodes.WARNING .. "Retrying after an error",
	noauth = colorCodes.NEGATIVE .. "Not authorized",
	error = colorCodes.NEGATIVE .. "Error",
	disabled = "^8Paused",
}

local function formatTime(t)
	return t and os.date("%Y-%m-%d %H:%M", t) or "?"
end

local function formatDuration(sec)
	sec = m_max(0, m_floor(sec + 0.5))
	if sec < 60 then
		return sec .. "s"
	elseif sec < 3600 then
		return m_floor(sec / 60) .. "m"
	elseif sec < 86400 then
		local hours, minutes = m_floor(sec / 3600), m_floor((sec % 3600) / 60)
		return minutes > 0 and (hours .. "h " .. minutes .. "m") or (hours .. "h")
	end
	return m_floor(sec / 86400) .. "d"
end

local function oneLine(text, maxLen)
	text = tostring(text or ""):gsub("[\r\n]+", " ")
	if maxLen and #text > maxLen then
		text = text:sub(1, maxLen - 3) .. "..."
	end
	return text
end

-- Status text for a FetchCharacterList / LinkBuild error code. retryIn: seconds, when known.
local function describeError(err, retryIn)
	if err == "noauth" then
		return colorCodes.WARNING .. "Not authorized: authorize with Path of Exile first."
	elseif err == "ratelimited" then
		if retryIn and retryIn > 0 then
			return colorCodes.WARNING .. "The Path of Exile API is rate limiting requests. Try again in " .. formatDuration(retryIn) .. "."
		end
		return colorCodes.WARNING .. "The Path of Exile API is rate limiting requests. Try again in a minute."
	end
	return colorCodes.NEGATIVE .. "Error: " .. oneLine(err or "unknown error", 70)
end

-- Last colour code in a string, so a wrapped line keeps its colour
local function lastColorCode(text)
	local best, bestPos
	for pos, code in text:gmatch("()(%^x%x%x%x%x%x%x)") do
		best, bestPos = code, pos
	end
	for pos, code in text:gmatch("()(%^%d)") do
		if not bestPos or pos > bestPos then
			best, bestPos = code, pos
		end
	end
	return best
end

-- Word wrap for the details view. Leading colour codes and indentation are kept on continuation lines.
local function wrapText(text, height, maxWidth)
	if maxWidth <= 0 or DrawStringWidth(height, "VAR", text) <= maxWidth then
		return { text }
	end
	local i = 1
	while true do
		if text:sub(i, i + 7):match("^%^x%x%x%x%x%x%x$") then
			i = i + 8
		elseif text:sub(i, i + 1):match("^%^%d$") then
			i = i + 2
		elseif text:sub(i, i):match("^%s$") then
			i = i + 1
		else
			break
		end
	end
	local prefix, rest = text:sub(1, i - 1), text:sub(i)
	local indent = (prefix:gsub("%^x%x%x%x%x%x%x", ""):gsub("%^%d", "")) .. "    "
	local out = { }
	local line = prefix
	local empty = true
	for word in rest:gmatch("%S+") do
		local candidate = empty and (line .. word) or (line .. " " .. word)
		if not empty and DrawStringWidth(height, "VAR", candidate) > maxWidth then
			t_insert(out, line)
			line = (lastColorCode(line) or "") .. indent .. word
		else
			line = candidate
		end
		empty = false
	end
	t_insert(out, line)
	return out
end

---------------------------------------------------------------------------
-- Snapshot list (newest first)
---------------------------------------------------------------------------

---@class LiveSyncSnapshotListControl: ListControl
local SnapshotListClass = newClass("LiveSyncSnapshotListControl", "ListControl")

function SnapshotListClass:LiveSyncSnapshotListControl(anchor, rect, tab)
	self:ListControl(anchor, rect, 18, "VERTICAL", false, { })
	self.tab = tab
	self.colList = {
		{ width = 116, label = "Time" },
		{ width = 50, label = "Level" },
		{ width = function()
			return m_max(40, self:GetProperty("width") - 20 - 166)
		end, label = "Change" },
	}
	self.colLabels = true
	self.emptyText = "No snapshots yet. The first sync creates one."
	return self
end

function SnapshotListClass:GetRowValue(column, index, entry)
	local grey = (entry.pending or entry.failed) and "^8" or "^7"
	if column == 1 then
		return grey .. formatTime(entry.time)
	elseif column == 2 then
		return grey .. "Lv " .. tostring(entry.level or "?")
	end
	local headline = entry.summary and entry.summary.headline or ""
	local text = entry.failed and (colorCodes.NEGATIVE .. "(import failed) ^8" .. headline) or entry.pending and ("^8(processing) " .. headline) or ("^7" .. headline)
	if self.tab.markedId ~= nil and entry.id == self.tab.markedId then
		text = text .. "  " .. colorCodes.TIP .. "(branch point)"
	end
	return text
end

function SnapshotListClass:AddValueTooltip(tooltip, index, entry)
	if not tooltip:CheckForUpdate(entry, entry.pending, entry.failed, entry.summary) then
		return
	end
	tooltip:AddLine(16, "^7" .. formatTime(entry.time) .. "  -  Lv " .. tostring(entry.level or "?") .. " " .. tostring(entry.class or ""))
	if entry.league then
		tooltip:AddLine(14, "^8" .. entry.league)
	end
	if entry.failed then
		tooltip:AddLine(14, colorCodes.NEGATIVE .. "Import failed: ^7" .. tostring(entry.failed))
	elseif entry.pending then
		tooltip:AddLine(14, "^8Not processed yet: stats appear once it is imported.")
	end
	local summary = entry.summary
	if summary then
		if summary.headline and summary.headline ~= "" then
			tooltip:AddSeparator(10)
			tooltip:AddLine(14, "^7" .. summary.headline)
		end
		local lines = summary.lines or { }
		for i = 1, m_min(#lines, 12) do
			tooltip:AddLine(14, "^7" .. lines[i])
		end
		if #lines > 12 then
			tooltip:AddLine(14, s_format("^8... %d more (see the details panel)", #lines - 12))
		end
	end
end

function SnapshotListClass:OnSelect(index, entry)
	self.tab:OnSnapshotSelected(entry)
end

function SnapshotListClass:Draw(viewPort, noTooltip)
	self.ListControl.Draw(self, viewPort, noTooltip)
	if #self.list == 0 and self.emptyText then
		local x, y = self:GetPos()
		local width, height = self:GetSize()
		SetViewport(x + 2, y + 20, width - 20, height - 22)
		SetDrawColor(1, 1, 1)
		DrawString(4, 4, "LEFT", 14, "VAR", "^8" .. self.emptyText)
		SetViewport()
	end
end

---------------------------------------------------------------------------
-- The tab
---------------------------------------------------------------------------

---@class LiveSyncTab: ControlHost, Control
local LiveSyncTabClass = newClass("LiveSyncTab", "ControlHost", "Control")

function LiveSyncTabClass:LiveSyncTab(build, manager)
	self:ControlHost()
	self:Control()

	self.build = build
	self.manager = manager
	self.mode = "UNLINKED"
	self.layout = { liveHeight = 90, settingsHeight = 112, liveWidth = LIVE_MIN_WIDTH, stacked = false, historyY = 0, liveRows = { } }
	self.snapshots = { }

	self:InitLiveSection()
	self:InitSettingsSection()
	self:InitHistorySection()

	self:Refresh()
	return self
end

-- Helpers for show/enable functions
function LiveSyncTabClass:IsAuthenticated()
	return self.manager:IsAuthenticated() and true or false
end

function LiveSyncTabClass:Settings()
	return self.manager.settings or { }
end

function LiveSyncTabClass:PollMinutes()
	return m_max(1, m_floor((self:Settings().pollIntervalSec or 300) / 60 + 0.5))
end

function LiveSyncTabClass:Link()
	return self.build.liveLink
end

---------------------------------------------------------------------------
-- Section: Live character
---------------------------------------------------------------------------

function LiveSyncTabClass:InitLiveSection()
	local controls = self.controls
	local function isMode(mode)
		return function()
			return self.mode == mode
		end
	end
	controls.sectionLive = new("SectionControl"):SectionControl({ "TOPLEFT", self, "TOPLEFT" }, { 10, SECTION_GAP, function()
		return self.layout.liveWidth
	end, function()
		return self.layout.liveHeight
	end }, "Live character")
	local section = controls.sectionLive

	-- Not linked
	controls.introLine1 = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 14, 0, 14 },
		"^7Link this build to a PoE2 character to make it a read-only mirror,")
	controls.introLine1.shown = isMode("UNLINKED")
	controls.introLine2 = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 30, 0, 14 }, function()
		local minutes = self:PollMinutes()
		return s_format("^7re-synced every %d minute%s. Every change is kept in the history.", minutes, minutes == 1 and "" or "s")
	end)
	controls.introLine2.shown = isMode("UNLINKED")
	controls.introLine3 = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 46, 0, 14 },
		"^8To plan changes, branch from a snapshot (a normal, editable build).")
	controls.introLine3.shown = isMode("UNLINKED")

	controls.authorize = new("ButtonControl"):ButtonControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 68, 220, 20 }, "Authorize with Path of Exile", function()
		self:Login()
	end)
	controls.authorize.shown = function()
		return self.mode == "UNLINKED" and not self:IsAuthenticated()
	end
	controls.authorize.enabled = function()
		return not self.loggingIn
	end
	controls.loadChars = new("ButtonControl"):ButtonControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 68, 150, 20 }, function()
		return self.charList and "Reload characters" or "Load characters"
	end, function()
		self:LoadCharacters()
	end)
	controls.loadChars.shown = function()
		return self.mode == "UNLINKED" and self:IsAuthenticated()
	end
	controls.loadChars.enabled = function()
		return not self.charFetching
	end
	controls.unlinkedStatus = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 94, 0, 16 }, function()
		return self:UnlinkedStatusText()
	end)
	controls.unlinkedStatus.shown = isMode("UNLINKED")

	local function charPickerShown()
		return self.mode == "UNLINKED" and self.charList ~= nil and self:IsAuthenticated()
	end
	controls.leagueLabel = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 120, 0, 16 }, "^7League:")
	controls.leagueLabel.shown = charPickerShown
	controls.leagueSelect = new("DropDownControl"):DropDownControl({ "TOPLEFT", section, "TOPLEFT" }, { DROPDOWN_X, 118, 200, 20 }, { }, function(index, value)
		self.lastLeague = value.league
		self:BuildCharacterChoices()
	end)
	controls.leagueSelect.shown = charPickerShown
	controls.charLabel = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 146, 0, 16 }, "^7Character:")
	controls.charLabel.shown = charPickerShown
	controls.charSelect = new("DropDownControl"):DropDownControl({ "TOPLEFT", section, "TOPLEFT" }, { DROPDOWN_X, 144, 280, 20 }, { }, function(index, value)
		self.lastCharName = value.char and value.char.name
	end)
	controls.charSelect.shown = charPickerShown
	controls.linkBuild = new("ButtonControl"):ButtonControl({ "LEFT", controls.charSelect, "RIGHT" }, { 8, 0, 120, 20 }, "Link this build", function()
		self:ConfirmLink()
	end)
	controls.linkBuild.shown = charPickerShown
	controls.linkBuild.enabled = function()
		return self:SelectedCharacter() ~= nil
	end

	-- Linked (live mirror)
	controls.linkedLabel = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 14, 0, 16 }, function()
		local link = self:Link() and self:Link().link or { }
		return s_format("^7Linked to %s%s^7 (%s, %s)", colorCodes.RELIC, tostring(link.name or "?"), tostring(link.league or "?"), tostring(link.realm or "poe2"))
	end)
	controls.linkedLabel.shown = isMode("LIVE")
	controls.liveStatus = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 34, 0, 16 }, function()
		local state = (self.status or { }).state
		return "^7Status: " .. (stateLabels[state] or ("^7" .. tostring(state or "unknown")))
	end)
	controls.liveStatus.shown = isMode("LIVE")
	controls.liveTiming = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 52, 0, 14 }, function()
		return self:LiveTimingText()
	end)
	controls.liveTiming.shown = isMode("LIVE")
	controls.liveInfo = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 68, 0, 14 }, function()
		return self:LiveInfoText()
	end)
	controls.liveInfo.shown = isMode("LIVE")
	controls.liveError = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, function()
		return self.layout.liveRows.errorY or 0
	end, 0, 16 }, function()
		local status = self.status or { }
		return colorCodes.NEGATIVE .. "Last error: " .. oneLine(status.lastError, 80)
	end)
	controls.liveError.shown = function()
		return self.mode == "LIVE" and self.layout.liveRows.errorY ~= nil
	end
	controls.livePending = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, function()
		return self.layout.liveRows.pendingY or 0
	end, 0, 16 }, function()
		local count = (self.status or { }).pendingCount or 0
		return s_format("%sProcessing %d new snapshot%s...", colorCodes.WARNING, count, count == 1 and "" or "s")
	end)
	controls.livePending.shown = function()
		return self.mode == "LIVE" and self.layout.liveRows.pendingY ~= nil
	end
	controls.liveAuthStatus = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, function()
		return self.layout.liveRows.authY or 0
	end, 0, 16 }, function()
		return self:AuthStatusText() or ""
	end)
	controls.liveAuthStatus.shown = function()
		return self.mode == "LIVE" and self.layout.liveRows.authY ~= nil
	end
	controls.syncNow = new("ButtonControl"):ButtonControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, function()
		return self.layout.liveRows.buttonsY or 76
	end, 100, 20 }, "Sync now", function()
		self.manager:SyncNow(self.charKey)
	end)
	controls.syncNow.shown = isMode("LIVE")
	controls.syncNow.enabled = function()
		local state = (self.status or { }).state
		return state ~= "fetching"
	end
	controls.syncNow.tooltipText = "^7Check the character now instead of waiting for the next poll."
	controls.unlink = new("ButtonControl"):ButtonControl({ "LEFT", controls.syncNow, "RIGHT" }, { 8, 0, 100, 20 }, "Unlink", function()
		self:ConfirmUnlink()
	end)
	controls.unlink.shown = isMode("LIVE")
	controls.liveAuthorize = new("ButtonControl"):ButtonControl({ "LEFT", controls.unlink, "RIGHT" }, { 8, 0, 220, 20 }, "Authorize with Path of Exile", function()
		self:Login()
	end)
	controls.liveAuthorize.shown = function()
		return self.mode == "LIVE" and not self:IsAuthenticated()
	end
	controls.liveAuthorize.enabled = function()
		return not self.loggingIn
	end

	-- Branch of a live character
	controls.branchLabel = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 14, 0, 16 }, function()
		return self:BranchText()
	end)
	controls.branchLabel.shown = isMode("BRANCH")
	controls.branchNote1 = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 34, 0, 14 },
		"^7A normal, editable build: changes here don't touch the character.")
	controls.branchNote1.shown = isMode("BRANCH")
	controls.branchNote2 = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 50, 0, 14 },
		"^8Comparing it with the live character comes in a later version.")
	controls.branchNote2.shown = isMode("BRANCH")
end

function LiveSyncTabClass:AuthStatusText()
	if self.loggingIn then
		return "^7Logging in... continue in your browser."
	end
	return self.authStatus
end

function LiveSyncTabClass:UnlinkedStatusText()
	local authText = self:AuthStatusText()
	if self.loggingIn then
		return authText
	elseif self.charFetching then
		return "^7Loading characters..."
	elseif self.charStatus then
		return self.charStatus
	elseif authText then
		return authText
	elseif self:IsAuthenticated() then
		return "^7Authorized. Load your characters to pick one."
	end
	return colorCodes.WARNING .. "Not authorized"
end

function LiveSyncTabClass:LiveTimingText()
	local status = self.status or { }
	local now = self.manager:Now()
	local parts = { }
	local lastChecked, nextPoll = tonumber(status.lastChecked), tonumber(status.nextPoll)
	if lastChecked then
		t_insert(parts, "^7Last checked " .. formatDuration(now - lastChecked) .. " ago")
	else
		t_insert(parts, "^7Not checked yet")
	end
	if status.state ~= "fetching" and status.state ~= "disabled" and nextPoll then
		if nextPoll > now then
			t_insert(parts, "^7next check in " .. formatDuration(nextPoll - now))
		else
			t_insert(parts, "^7next check due")
		end
	end
	return table.concat(parts, "^8  |  ")
end

function LiveSyncTabClass:LiveInfoText()
	local status = self.status or { }
	local now = self.manager:Now()
	local count = status.snapshotCount or #self.snapshots
	local parts = { s_format("%d snapshot%s", count, count == 1 and "" or "s") }
	local lastChange = tonumber(status.lastChange)
	if lastChange then
		t_insert(parts, "last change " .. formatDuration(now - lastChange) .. " ago")
	end
	t_insert(parts, s_format("polling every %d min", self:PollMinutes()))
	return "^8" .. table.concat(parts, "  |  ")
end

function LiveSyncTabClass:BranchText()
	local link = self:Link() or { }
	local text = s_format("^7Branched from %s%s^7", colorCodes.RELIC, tostring(link.branchOf or "?"))
	if link.demotedFrom then
		return s_format("^7Copy of the live build for %s%s^7, now an editable branch", colorCodes.RELIC, tostring(link.demotedFrom))
	end
	if link.fromSnapshot ~= nil then
		-- Snapshot ids are like "000012-20251205T160000Z": show the date when the store knows it
		local entry = self.historyStore and self.historyStore.Get and self.historyStore:Get(link.fromSnapshot)
		if entry and entry.time then
			text = text .. s_format(" at its snapshot of %s (Lv %s)", formatTime(entry.time), tostring(entry.level or "?"))
		else
			text = text .. " at snapshot " .. tostring(link.fromSnapshot)
		end
	end
	return text
end

---------------------------------------------------------------------------
-- Section: Settings
---------------------------------------------------------------------------

function LiveSyncTabClass:InitSettingsSection()
	local controls = self.controls
	controls.sectionSettings = new("SectionControl"):SectionControl({ "TOPLEFT", self, "TOPLEFT" }, { function()
		return self.layout.stacked and 10 or (10 + self.layout.liveWidth + 10)
	end, function()
		return self.layout.stacked and (SECTION_GAP + self.layout.liveHeight + SECTION_GAP) or SECTION_GAP
	end, SETTINGS_WIDTH, function()
		return self.layout.settingsHeight
	end }, "Settings")
	local section = controls.sectionSettings

	controls.pollLabel = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 16, 0, 16 }, "^7Poll every")
	controls.pollEdit = new("EditControl"):EditControl({ "TOPLEFT", section, "TOPLEFT" }, { 120, 14, 80, 20 }, tostring(self:PollMinutes()), nil, "%D", 4)
	controls.pollEdit.enterFunc = function()
		self:ApplyPollInterval()
	end
	controls.pollEdit.tooltipText = "^7How often every linked character is checked, in minutes (at least 1).\nChecks go through PoB's API rate limiter."
	controls.pollUnit = new("LabelControl"):LabelControl({ "LEFT", controls.pollEdit, "RIGHT" }, { 6, 0, 0, 16 }, "^7minutes")
	controls.pollApply = new("ButtonControl"):ButtonControl({ "TOPLEFT", section, "TOPLEFT" }, { 300, 14, 80, 20 }, "Apply", function()
		self:ApplyPollInterval()
	end)
	controls.pollApply.enabled = function()
		local minutes = tonumber(controls.pollEdit.buf)
		return minutes ~= nil and m_max(1, m_floor(minutes)) * 60 ~= (self:Settings().pollIntervalSec or 300)
	end

	controls.clientLabel = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 44, 0, 16 }, "^7OAuth client id")
	controls.clientEdit = new("EditControl"):EditControl({ "TOPLEFT", section, "TOPLEFT" }, { 120, 42, 170, 20 }, self:Settings().clientId or "pob", nil, "^%w%-_%.", 64)
	controls.clientEdit.enterFunc = function()
		self:ApplyClientId()
	end
	controls.clientEdit.tooltipText = "^7The OAuth client PoB uses to read your characters.\n"
		.. "The default, \"pob\", is Path of Building's own client.\n"
		.. "A client of your own needs http://localhost redirect URIs\n"
		.. "and the account:characters scope.\n"
		.. "Changing the client id logs you out."
	controls.clientApply = new("ButtonControl"):ButtonControl({ "TOPLEFT", section, "TOPLEFT" }, { 300, 42, 80, 20 }, "Apply", function()
		self:ApplyClientId()
	end)
	controls.clientApply.enabled = function()
		local id = self:ClientIdInput()
		return id ~= "" and id ~= (self:Settings().clientId or "pob")
	end
	controls.clientNote1 = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 70, 0, 14 },
		"^8The default \"pob\" is PoB's own client. To poll on your")
	controls.clientNote2 = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 86, 0, 14 },
		"^8own quota, register a client with GGG (see the tooltip).")

	self.shownPoll = self:Settings().pollIntervalSec
	self.shownClientId = self:Settings().clientId
end

function LiveSyncTabClass:ClientIdInput()
	return (self.controls.clientEdit.buf:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Show the current settings in the edits unless the user is typing in them
function LiveSyncTabClass:SyncSettingsEdits()
	local settings = self:Settings()
	local poll = settings.pollIntervalSec or 300
	if poll ~= self.shownPoll and not self.controls.pollEdit.hasFocus then
		self.shownPoll = poll
		self.controls.pollEdit:SetText(tostring(self:PollMinutes()))
	end
	local clientId = settings.clientId or "pob"
	if clientId ~= self.shownClientId and not self.controls.clientEdit.hasFocus then
		self.shownClientId = clientId
		self.controls.clientEdit:SetText(clientId)
	end
end

function LiveSyncTabClass:ApplyPollInterval()
	local minutes = tonumber(self.controls.pollEdit.buf)
	if not minutes then
		return
	end
	minutes = m_max(1, m_floor(minutes))
	self.controls.pollEdit:SetText(tostring(minutes))
	if minutes * 60 ~= (self:Settings().pollIntervalSec or 300) then
		self.manager:SetPollInterval(minutes * 60)
	end
	self.shownPoll = nil
end

function LiveSyncTabClass:ApplyClientId()
	local id = self:ClientIdInput()
	if id == "" or id == (self:Settings().clientId or "pob") then
		return
	end
	main:OpenConfirmPopup("OAuth client id", "^7Changing the client id logs you out of the Path of Exile API.\nYou will need to authorize again with the new client.", "Change", function()
		self.manager:SetClientId(id)
		self.shownClientId = nil
		self.authStatus = nil
		self.charStatus = nil
		self.charList = nil
	end)
end

---------------------------------------------------------------------------
-- Section: History
---------------------------------------------------------------------------

-- Snapshot list width: 45% of the section, but leave the details at least 220 px
function LiveSyncTabClass:HistoryListWidth()
	local sectionWidth = self.width - 20
	local width = m_min(640, m_max(380, m_floor(sectionWidth * 0.45)))
	return m_max(200, m_min(width, sectionWidth - 36 - 220))
end

function LiveSyncTabClass:HistoryDetailsWidth()
	return m_max(120, self.width - 20 - (10 + self:HistoryListWidth() + 16) - 10)
end

function LiveSyncTabClass:InitHistorySection()
	local controls = self.controls
	controls.sectionHistory = new("SectionControl"):SectionControl({ "TOPLEFT", self, "TOPLEFT" }, { 10, function()
		return self.layout.historyY
	end, function()
		return self.width - 20
	end, function()
		return m_max(140, self.height - self.layout.historyY - 10)
	end }, function()
		if self.mode == "BRANCH" then
			return "History of " .. tostring(self.historyKey) .. " (read-only)"
		end
		return "History"
	end)
	controls.sectionHistory.shown = function()
		return self.historyShown
	end
	local section = controls.sectionHistory
	local function contentHeight()
		return section:GetProperty("height") - 36 - 10
	end

	controls.snapshotList = new("LiveSyncSnapshotListControl"):LiveSyncSnapshotListControl({ "TOPLEFT", section, "TOPLEFT" }, { 10, 36, function()
		return self:HistoryListWidth()
	end, contentHeight }, self)
	controls.snapshotList.label = function()
		return s_format("^7Snapshots (%d)", #self.snapshots)
	end
	controls.branchHere = new("ButtonControl"):ButtonControl({ "BOTTOMRIGHT", controls.snapshotList, "TOPRIGHT" }, { 0, -4, 140, 20 }, "Branch from here", function()
		self:StartBranch()
	end)
	controls.branchHere.enabled = function()
		local entry = self:SelectedSnapshot()
		return entry ~= nil and not entry.pending and not entry.failed
	end
	controls.branchHere.tooltipText = "^7Write this snapshot as a new, editable build and open it.\nUse it to plan changes without touching the live mirror."

	local function detailsX()
		return 10 + self:HistoryListWidth() + 16
	end
	local function detailsWidth()
		return self:HistoryDetailsWidth()
	end
	controls.compareLabel = new("LabelControl"):LabelControl({ "TOPLEFT", section, "TOPLEFT" }, { detailsX, 14, 0, 16 }, "^7Compare with:")
	-- DropDownControl needs a numeric width (it sizes its drop list from it); UpdateLayout adjusts it
	controls.compareSelect = new("DropDownControl"):DropDownControl({ "LEFT", controls.compareLabel, "RIGHT" }, { 6, 0, 280, 20 }, { { label = "Previous snapshot" } }, function(index, value)
		self.compareBaseId = value.id
	end)
	controls.compareSelect.enabled = function()
		return self:SelectedSnapshot() ~= nil
	end
	controls.details = new("TextListControl"):TextListControl({ "TOPLEFT", section, "TOPLEFT" }, { detailsX, 36, detailsWidth, contentHeight }, { { x = 4, align = "LEFT" } }, { })
end

function LiveSyncTabClass:SelectedSnapshot()
	return self.controls.snapshotList.selValue
end

-- Character name of the history being shown (for default branch names)
function LiveSyncTabClass:HistoryCharName()
	local link = self:Link()
	if self.mode == "LIVE" and link and link.link and link.link.name then
		return link.link.name
	end
	local key = tostring(self.historyKey or "Character")
	return key:match("[^/]+$") or key
end

-- Called each frame: pick up new / processed snapshots without rebuilding anything when nothing changed.
function LiveSyncTabClass:RefreshHistory()
	local key = self.historyKey
	local store = key and self.manager:GetStore(key) or nil
	local entries = store and store:List() or { }
	if self.mode == "BRANCH" and #entries == 0 then
		key, store = nil, nil
	end
	self.historyStore = store
	self.historyShown = key ~= nil
	local pending = 0
	for _, entry in ipairs(entries) do
		if entry.pending then
			pending = pending + 1
		end
		if entry.failed then
			pending = pending + 1000
		end
	end
	local signature = s_format("%s|%d|%s|%d", tostring(key), #entries, tostring(entries[1] and entries[1].id), pending)
	if signature ~= self.historySig then
		self.historySig = signature
		self:SetSnapshots(entries)
	end
end

function LiveSyncTabClass:SetSnapshots(entries)
	local listControl = self.controls.snapshotList
	local list = { }
	for i, entry in ipairs(entries) do
		list[i] = entry
	end
	local prevNewestId = self.newestId
	local wasFollowingNewest = self.selectedId == nil or self.selectedId == prevNewestId
	self.snapshots = list
	listControl.list = list
	self.newestId = list[1] and list[1].id

	local link = self:Link()
	self.markedId = self.mode == "BRANCH" and link and link.fromSnapshot or nil

	local wantId = self.selectedId
	if self.selectedId == nil and self.markedId ~= nil then
		wantId = self.markedId
	elseif wasFollowingNewest then
		wantId = self.newestId
	end
	local index
	for i, entry in ipairs(list) do
		if entry.id == wantId then
			index = i
			break
		end
	end
	index = index or (list[1] and 1)
	listControl.selIndex = index
	listControl.selValue = index and list[index] or nil
	self.selectedId = listControl.selValue and listControl.selValue.id or nil
	if index then
		listControl.controls.scrollBarV:SetContentDimension(#list * listControl.rowHeight, m_max(0, listControl:GetProperty("height") - 22))
		listControl.controls.scrollBarV:ScrollIntoView((index - 2) * listControl.rowHeight, listControl.rowHeight * 3)
	end
	self:RebuildCompareList()
	self.detailsKey = nil
end

function LiveSyncTabClass:OnSnapshotSelected(entry)
	self.selectedId = entry and entry.id
	self:RebuildCompareList()
end

function LiveSyncTabClass:RebuildCompareList()
	local items = { { label = "Previous snapshot" } }
	for _, entry in ipairs(self.snapshots) do
		if entry.id ~= self.selectedId then
			t_insert(items, {
				label = s_format("%s   Lv %s%s", formatTime(entry.time), tostring(entry.level or "?"), entry.failed and "  ^8(import failed)" or entry.pending and "  ^8(processing)" or ""),
				id = entry.id,
			})
		end
	end
	local dropDown = self.controls.compareSelect
	dropDown:SetList(items)
	dropDown.selIndex = 1
	if self.compareBaseId ~= nil then
		for i, item in ipairs(items) do
			if item.id == self.compareBaseId then
				dropDown.selIndex = i
				break
			end
		end
	end
	if dropDown.selIndex == 1 then
		self.compareBaseId = nil
	end
end

-- Base for the diff: the chosen snapshot, or the previous (older) one
function LiveSyncTabClass:CompareBase()
	if self.compareBaseId ~= nil then
		for _, entry in ipairs(self.snapshots) do
			if entry.id == self.compareBaseId then
				return entry, false
			end
		end
	end
	local index = self.controls.snapshotList.selIndex
	return index and self.snapshots[index + 1], true
end

function LiveSyncTabClass:RefreshDetails()
	local details = self.controls.details
	local entry = self:SelectedSnapshot()
	local wrapWidth = m_max(0, details:GetProperty("width") - 30)
	local selKey = tostring(self.historySig) .. "|" .. tostring(entry and entry.id) .. "|" .. tostring(self.compareBaseId)
	local key = selKey .. "|" .. wrapWidth
	if key == self.detailsKey then
		return
	end
	if selKey ~= self.detailsSelKey then
		details.controls.scrollBar:SetOffset(0)
	end
	self.detailsKey = key
	self.detailsSelKey = selKey

	local lines = { }
	local function add(text, height)
		height = height or 16
		for _, line in ipairs(wrapText(text, height, wrapWidth)) do
			t_insert(lines, { height = height, line })
		end
	end
	local function addSummary(headline, summaryLines)
		if headline and headline ~= "" then
			add("^7" .. headline, 18)
		end
		if summaryLines and #summaryLines > 0 then
			for _, line in ipairs(summaryLines) do
				add("^7" .. line)
			end
		else
			add("^8No differences.")
		end
	end

	if not entry then
		add(#self.snapshots == 0 and "^8No snapshots yet. The first sync creates one." or "^8Select a snapshot.")
	else
		add(s_format("^7Snapshot from %s  -  Lv %s %s", formatTime(entry.time), tostring(entry.level or "?"), tostring(entry.class or "")), 18)
		if entry.failed then
			add(colorCodes.NEGATIVE .. "Import failed: ^7" .. oneLine(tostring(entry.failed), 120), 14)
		elseif entry.pending then
			if self.mode == "LIVE" then
				add("^8Still being processed: stats appear once it is imported into this build.", 14)
			else
				add("^8Not processed yet: open the live build to import it.", 14)
			end
		end
		local base, isPrevious = self:CompareBase()
		if base then
			add(s_format("^8Compared with %s%s", isPrevious and "the previous snapshot, " or "", formatTime(base.time)), 14)
			add("", 8)
			local ok, diff, err = pcall(self.manager.DiffSnapshots, self.manager, self.historyKey, base.id, entry.id)
			if not ok then
				err, diff = diff, nil
			end
			if diff then
				addSummary(diff.headline, diff.lines)
			else
				add(colorCodes.NEGATIVE .. "Could not compare: " .. oneLine(err or "unknown error", 120))
			end
		else
			add("^8Oldest snapshot: showing its own summary.", 14)
			add("", 8)
			local summary = entry.summary or { }
			addSummary(summary.headline, summary.lines)
		end
	end
	details.list = lines
end

---------------------------------------------------------------------------
-- Actions
---------------------------------------------------------------------------

function LiveSyncTabClass:Login()
	self.loggingIn = true
	self.authStatus = nil
	self.manager:Login(function(ok, err)
		self.loggingIn = false
		if ok then
			self.authStatus = colorCodes.POSITIVE .. "Authorized."
			self.charStatus = nil
			if self.mode == "UNLINKED" and not self.charList then
				self:LoadCharacters()
			end
		elseif err and err ~= "noauth" and err ~= "No auth token" then
			self.authStatus = colorCodes.NEGATIVE .. "Login failed: " .. oneLine(err, 70)
		else
			self.authStatus = colorCodes.WARNING .. "Not authorized: the login was not completed."
		end
	end)
end

function LiveSyncTabClass:LoadCharacters()
	self.charFetching = true
	self.charStatus = nil
	self.manager:FetchCharacterList(function(list, err, retryAt)
		self.charFetching = false
		if not list then
			self.charList = nil
			local retryIn = tonumber(retryAt) and (tonumber(retryAt) - self.manager:Now()) or nil
			self.charStatus = describeError(err, retryIn)
			if err == "noauth" then
				self.authStatus = nil
			end
			return
		end
		if #list == 0 then
			self.charList = nil
			self.charStatus = colorCodes.WARNING .. "No PoE2 characters on this account."
			return
		end
		self.charList = list
		self.charStatus = s_format("%s%d character%s loaded.", colorCodes.POSITIVE, #list, #list == 1 and "" or "s")
		self:BuildLeagueChoices()
	end)
end

function LiveSyncTabClass:BuildLeagueChoices()
	local leagues, seen = { }, { }
	for _, char in ipairs(self.charList or { }) do
		local league = char.league or "?"
		if not seen[league] then
			seen[league] = true
			t_insert(leagues, league)
		end
	end
	t_sort(leagues)
	local items = { }
	for _, league in ipairs(leagues) do
		t_insert(items, { label = league, league = league })
	end
	if #leagues > 1 then
		t_insert(items, { label = "All leagues" })
	end
	local dropDown = self.controls.leagueSelect
	dropDown:SetList(items)
	dropDown.selIndex = 1
	if self.lastLeague then
		dropDown:SelByValue(self.lastLeague, "league")
	end
	self:BuildCharacterChoices()
end

function LiveSyncTabClass:BuildCharacterChoices()
	local leagueItem = self.controls.leagueSelect:GetSelValue()
	local league = leagueItem and leagueItem.league
	local items = { }
	for _, char in ipairs(self.charList or { }) do
		if not league or char.league == league then
			local label = s_format("%s (Lv %s %s%s)", tostring(char.name), tostring(char.level or "?"), tostring(char.class or "?"),
				league and "" or (", " .. tostring(char.league or "?")))
			t_insert(items, { label = label, char = char, searchFilter = tostring(char.name) .. " " .. tostring(char.class) })
		end
	end
	t_sort(items, function(a, b)
		return tostring(a.char.name):lower() < tostring(b.char.name):lower()
	end)
	local dropDown = self.controls.charSelect
	dropDown:SetList(items)
	dropDown.selIndex = 1
	for i, item in ipairs(items) do
		if item.char.name == self.lastCharName then
			dropDown.selIndex = i
			break
		end
	end
end

function LiveSyncTabClass:SelectedCharacter()
	local item = self.controls.charSelect:GetSelValue()
	return item and item.char
end

function LiveSyncTabClass:ConfirmLink()
	local char = self:SelectedCharacter()
	if not char then
		return
	end
	main:OpenConfirmPopup("Link to character",
		s_format("^7This build will mirror %s (%s).\n", tostring(char.name), tostring(char.league))
		.. colorCodes.WARNING .. "Its current tree, items and skills will be overwritten^7, on every sync.\n"
		.. "^7To plan changes, branch from a snapshot in the history.",
		"Link", function()
			self:LinkCharacter(char)
		end)
end

function LiveSyncTabClass:LinkCharacter(char)
	local ok, err = self.manager:LinkBuild(self.build, { realm = char.realm or "poe2", league = char.league, name = char.name })
	if ok == false or (ok == nil and err ~= nil) then
		main:OpenMessagePopup("Link to character", "Couldn't link this build:\n" .. StripEscapes(describeError(err)))
		return
	end
	self.lastCharName = char.name
	self.charList = nil
	self.charStatus = nil
	self:ResetHistory()
end

function LiveSyncTabClass:ConfirmUnlink()
	local link = self:Link() and self:Link().link or { }
	main:OpenConfirmPopup("Unlink character",
		s_format("^7Stop mirroring %s in this build?\nThe build keeps its current contents and becomes editable again.", tostring(link.name or "the character")),
		"Unlink", function()
			self.manager:UnlinkBuild(self.build)
			self:ResetHistory()
		end)
end

function LiveSyncTabClass:ResetHistory()
	self.historySig = nil
	self.selectedId = nil
	self.newestId = nil
	self.compareBaseId = nil
	self.detailsKey = nil
end

function LiveSyncTabClass:StartBranch()
	local entry = self:SelectedSnapshot()
	if not entry or entry.pending or entry.failed then
		return
	end
	if self.mode ~= "LIVE" and self.build.unsaved then
		main:OpenConfirmPopup("Unsaved changes", "^7This build has unsaved changes.\nThey are lost when the new branch opens.", "Continue", function()
			self:OpenBranchPopup(entry)
		end)
	else
		self:OpenBranchPopup(entry)
	end
end

function LiveSyncTabClass:DefaultBranchName(entry)
	return (s_format("%s - %s", self:HistoryCharName(), os.date("%Y-%m-%d %H.%M", entry.time or os.time())):gsub("[\\/:%*%?\"<>|%c]", "-"))
end

function LiveSyncTabClass:OpenBranchPopup(entry)
	local charKey = self.historyKey
	local controls = { }
	controls.label = new("LabelControl"):LabelControl(nil, { 0, 20, 0, 16 }, "^7Name of the new build:")
	controls.edit = new("EditControl"):EditControl(nil, { 0, 40, 450, 20 }, self:DefaultBranchName(entry), nil, buildNameFilter, 100, function(buf)
		controls.save.enabled = buf:match("%S") ~= nil
	end)
	controls.note = new("LabelControl"):LabelControl(nil, { 0, 66, 0, 14 }, "^8The branch is a normal, editable build. The live mirror stays as it is.")
	controls.save = new("ButtonControl"):ButtonControl(nil, { -45, 90, 80, 20 }, "Create", function()
		local name = controls.edit.buf
		main:ClosePopup()
		self:CreateBranch(charKey, entry.id, name)
	end)
	controls.cancel = new("ButtonControl"):ButtonControl(nil, { 45, 90, 80, 20 }, "Cancel", function()
		main:ClosePopup()
	end)
	return main:OpenPopup(470, 120, "Branch from snapshot", controls, "save", "edit", "cancel")
end

function LiveSyncTabClass:CreateBranch(charKey, id, name)
	local path, result = self.manager:BranchSnapshot(charKey, id, name)
	if path then
		main:SetMode("BUILD", path, result or name)
	else
		main:OpenMessagePopup("Branch from snapshot", "Couldn't create the branch:\n" .. oneLine(result or "unknown error", 120))
	end
end

---------------------------------------------------------------------------
-- Layout and drawing
---------------------------------------------------------------------------

function LiveSyncTabClass:UpdateMode()
	local link = self:Link()
	local mode, charKey, historyKey = "UNLINKED", nil, nil
	if link and link:IsLive() then
		mode = "LIVE"
		charKey = link:CharKey()
		historyKey = charKey
	elseif link and link.branchOf then
		mode = "BRANCH"
		historyKey = link.branchOf
	end
	if mode ~= self.mode or historyKey ~= self.historyKey then
		self:ResetHistory()
	end
	self.mode, self.charKey, self.historyKey = mode, charKey, historyKey
	self.status = mode == "LIVE" and (self.manager:Status(charKey) or { }) or nil
end

function LiveSyncTabClass:UpdateLayout()
	local layout = self.layout
	local rows = { }
	if self.mode == "LIVE" then
		local status = self.status or { }
		local y = 86
		if status.lastError and status.lastError ~= "" then
			rows.errorY = y
			y = y + 18
		end
		if (status.pendingCount or 0) > 0 then
			rows.pendingY = y
			y = y + 18
		end
		if not self:IsAuthenticated() and self:AuthStatusText() then
			rows.authY = y
			y = y + 18
		end
		rows.buttonsY = y + 6
		layout.liveHeight = rows.buttonsY + 20 + 12
	elseif self.mode == "BRANCH" then
		layout.liveHeight = 76
	elseif self.charList and self:IsAuthenticated() then
		layout.liveHeight = 176
	else
		layout.liveHeight = 122
	end
	layout.liveRows = rows
	layout.settingsHeight = 112
	layout.stacked = self.width < STACK_WIDTH
	if layout.stacked then
		layout.liveWidth = m_max(LIVE_MIN_WIDTH, m_min(SETTINGS_WIDTH + 140, self.width - 20))
		layout.historyY = SECTION_GAP + layout.liveHeight + SECTION_GAP + layout.settingsHeight + SECTION_GAP
	else
		layout.liveWidth = m_min(LIVE_MAX_WIDTH, self.width - 20 - SETTINGS_WIDTH - 10)
		layout.historyY = SECTION_GAP + m_max(layout.liveHeight, layout.settingsHeight) + SECTION_GAP
	end
	local compareSelect = self.controls.compareSelect
	local compareWidth = m_max(100, m_min(320, self:HistoryDetailsWidth() - self.controls.compareLabel:GetProperty("width") - 6))
	if compareSelect.width ~= compareWidth then
		compareSelect.width = compareWidth
		compareSelect:CheckDroppedWidth(compareSelect.enableDroppedWidth)
	end
end

function LiveSyncTabClass:Refresh()
	self:UpdateMode()
	self:SyncSettingsEdits()
	self:RefreshHistory()
	self:UpdateLayout()
end

function LiveSyncTabClass:Draw(viewPort, inputEvents)
	self.x = viewPort.x
	self.y = viewPort.y
	self.width = viewPort.width
	self.height = viewPort.height

	self:Refresh()
	self:ProcessControlsInput(inputEvents, viewPort)
	if self.historyShown then
		self:RefreshDetails()
	end

	main:DrawBackground(viewPort)

	self:DrawControls(viewPort)
end
