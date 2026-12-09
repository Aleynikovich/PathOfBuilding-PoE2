-- Live character sync: per-build link, created by Manager:AttachBuild(build) as build.liveLink.
-- It is the saver of the <LiveSync> build section, owns the Live sidebar button, materializes pending
-- snapshots into a live build, warns when a live mirror is edited, and draws the Live tab.
local t_insert = table.insert
local t_sort = table.sort
local t_concat = table.concat

local BuildLink = { }
BuildLink.__index = BuildLink

local M = { }

function M.new(manager, build)
	local self = setmetatable({
		manager = manager,
		build = build,
		link = nil, -- { realm, league, name } for a live build
		branchOf = nil, -- charKey a branch was made from
		fromSnapshot = nil, -- snapshot id a branch was made from
		demotedFrom = nil, -- charKey when this build is a copy of a live build, turned into a branch
		importing = false, -- set by the manager while it imports into this build
		baseline = nil, -- Signature() after the last import or load: edits are measured against it
	}, BuildLink)
	return self
end

function BuildLink:IsLive()
	return self.link ~= nil
end

function BuildLink:CharKey()
	if self.link then
		return (self.link.realm or "poe2") .. "/" .. self.link.name
	end
end

function BuildLink:SetLink(link)
	self.link = { realm = link.realm or "poe2", league = link.league, name = link.name }
	self.branchOf = nil
	self.fromSnapshot = nil
end

function BuildLink:ClearLink()
	self.link = nil
end

-- A copy of a live build (Save As, the build list's Copy, an import code) becomes a branch of the character.
function BuildLink:Demote()
	if self.link then
		self.demotedFrom = self:CharKey()
		self.branchOf = self.demotedFrom
		self.fromSnapshot = nil
		self.link = nil
	end
end

-- True while this object is the link of the build that is open now (buildMode is a singleton re-Init'ed per build).
function BuildLink:IsAttached()
	local build = self.build
	return build.liveLink == self and build.savers ~= nil and build.savers["LiveSync"] == self
end

-- Saver interface: <LiveSync realm league character/> or <LiveSync branchOf fromSnapshot/>, empty when unlinked.
function BuildLink:Load(xml, fileName)
	local attrib = xml.attrib or { }
	if attrib.character and attrib.character ~= "" then
		self.link = { realm = attrib.realm ~= "" and attrib.realm or "poe2", league = attrib.league, name = attrib.character }
	else
		self.link = nil
	end
	self.branchOf = attrib.branchOf
	self.fromSnapshot = attrib.fromSnapshot
end

function BuildLink:PostLoad()
	if self.link then
		self.manager:OnLiveBuildLoaded(self)
	end
end

function BuildLink:Save(xml)
	if self.link then
		xml.attrib = {
			realm = self.link.realm,
			league = self.link.league,
			character = self.link.name,
		}
	elseif self.branchOf then
		xml.attrib = {
			branchOf = self.branchOf,
			fromSnapshot = self.fromSnapshot and tostring(self.fromSnapshot),
		}
	end
end

function BuildLink:AddControls()
	local build = self.build
	if not (build.controls and build.controls.modeCompare) then
		return
	end
	build.controls.modeLive = new("ButtonControl"):ButtonControl({ "LEFT", build.controls.modeCompare, "RIGHT" }, { 4, 0, 72, 20 }, function()
		return self:IsLive() and colorCodes.POSITIVE .. "Live" or "Live"
	end, function()
		build.viewMode = "LIVE"
	end)
	build.controls.modeLive.locked = function()
		return build.viewMode == "LIVE"
	end
	build.controls.modeLive.tooltipText = function()
		if self:IsLive() then
			return "Live character sync: this build mirrors " .. self.link.name .. ".\nShows its history of snapshots."
		end
		return "Live character sync: link this build to a character and keep its history."
	end
end

-- The tree and items as content: allocated nodes and attribute choices of every tree, and the raw text of the items in
-- every slot of every item set. Viewing weapon set II or switching item sets or trees sets the mod flags but changes nothing here.
function BuildLink:Signature()
	local build = self.build
	local parts = { }
	local specs = build.treeTab and build.treeTab.specList or { build.spec }
	for index, spec in ipairs(specs) do
		local ids = { }
		for id in pairs(spec.allocNodes or { }) do
			t_insert(ids, tostring(id))
		end
		t_sort(ids)
		local overrides = { }
		for id, node in pairs(spec.hashOverrides or { }) do
			t_insert(overrides, tostring(id) .. "=" .. tostring(type(node) == "table" and (node.dn or node.id) or node))
		end
		t_sort(overrides)
		t_insert(parts, "tree" .. index .. ":" .. t_concat(ids, ",") .. "|" .. t_concat(overrides, ","))
	end
	local itemsTab = build.itemsTab
	if itemsTab then
		for _, setId in ipairs(itemsTab.itemSetOrderList or { }) do
			local itemSet = itemsTab.itemSets[setId]
			if itemSet then
				local slots = { }
				for slotName, slot in pairs(itemSet) do
					local item = type(slot) == "table" and slot.selItemId and slot.selItemId ~= 0 and itemsTab.items[slot.selItemId]
					if item then
						t_insert(slots, tostring(slotName) .. "=" .. tostring(item.raw))
					end
				end
				t_sort(slots)
				t_insert(parts, "set" .. tostring(setId) .. ":" .. t_concat(slots, "\0"))
			end
		end
	end
	return t_concat(parts, "\n")
end

function BuildLink:ResetBaseline()
	self.baseline = self:Signature()
end

function BuildLink:FlagsSet()
	local build = self.build
	return (build.spec and build.spec.modFlag) or (build.treeTab and build.treeTab.modFlag) or (build.itemsTab and build.itemsTab.modFlag)
end

-- True when the tree or items differ from the last import. Checked at most once per second while the mod flags are set.
function BuildLink:IsEdited()
	if not self:FlagsSet() then
		return false
	end
	local now = self.manager:Now()
	if self.lastSignatureCheck == now then
		return false
	end
	self.lastSignatureCheck = now
	if not self.baseline then
		self:ResetBaseline()
		return false
	end
	return self:Signature() ~= self.baseline
end

function BuildLink:ShowEditWarning()
	local manager = self.manager
	local build = self.build
	local link = self.link
	local msg = "^7This build mirrors the character " .. link.name .. (link.league and (" (" .. link.league .. ")") or "") .. ".\n"
		.. "It is overwritten each time the character changes, so edits to its tree or items will be lost.\n"
		.. "Branch it to keep an editable copy of the current state, or unlink it to stop mirroring."
	main:OpenConfirmPopup("Live build", msg, "Branch", function()
		local path, nameOrErr = manager:BranchBuild(build)
		if path then
			-- Opened from OnBuildFrame: setting abortSave here, before buildMode:OnFrame runs this frame, would close the build
			self.branchTo = { path = path, name = nameOrErr }
		else
			main:OpenMessagePopup("Live build", "Couldn't create the branch:\n" .. tostring(nameOrErr))
		end
	end, "Unlink", function()
		manager:UnlinkBuild(build)
	end)
end

function BuildLink:DrawTab(viewPort, inputEvents)
	if not self.tab and not self.tabError then
		local ok, err = pcall(function()
			if not common.classes.LiveSyncTab then
				LoadModule("Ext/LiveSync/LiveTab")
			end
			self.tab = new("LiveSyncTab"):LiveSyncTab(self.build, self.manager)
		end)
		if not ok then
			self.tabError = tostring(err)
			ConPrintf("LiveSync: couldn't create the Live tab: %s", self.tabError)
		end
	end
	if self.tab then
		self.tab:Draw(viewPort, inputEvents)
	else
		main:DrawBackground(viewPort)
		SetDrawColor(1, 1, 1)
		DrawString(viewPort.x + 10, viewPort.y + 10, "LEFT", 16, "VAR", colorCodes.NEGATIVE .. "The Live tab couldn't be loaded: " .. self.tabError)
	end
end

function BuildLink:OnBuildFrame(viewPort, inputEvents)
	if not self:IsAttached() then
		return
	end
	local build = self.build
	local manager = self.manager
	if self.branchTo then
		-- The edits went to the branch: don't let the dev mode autosave in buildMode:Shutdown write them to the mirror
		local branch = self.branchTo
		self.branchTo = nil
		build.abortSave = true
		main:SetMode("BUILD", branch.path, branch.name)
		return
	end
	if self:IsLive() and build.dbFileName ~= self.checkedFile then
		self.checkedFile = build.dbFileName
		local entry = manager.settings.characters[self:CharKey()]
		if entry and entry.buildFile and build.dbFileName and not manager:IsMirrorFile(self:CharKey(), build.dbFileName) then
			-- Saved under another name: the copy is a branch, the tracked file stays the mirror
			self:Demote()
			build.modFlag = true
		end
	end
	if self:IsLive() then
		if not self.baseline then
			self:ResetBaseline()
		end
		if not main.popups[1] and not self.importing and manager:HasPending(self:CharKey()) then
			manager:MaterializeNext(build)
		end
		if self:IsLive() and not self.importing and not main.popups[1] and not manager:WasWarned(build) and self:IsEdited() then
			manager:SetWarned(build)
			self:ShowEditWarning()
		end
	end
	if build.viewMode == "LIVE" then
		self:DrawTab(viewPort, inputEvents)
	end
end

return M
