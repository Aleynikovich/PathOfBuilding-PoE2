-- Path of Building (fork)
--
-- Module: Engine / Sheet
-- The parts of a build a user interface shows beside the passive tree, as plain data: PoB's sidebar of stats, the
-- skill groups with their gems, the equipped items with the text of their tooltips, the options of the
-- Configuration tab and the sections of the Calcs tab.
--
-- Nothing is worded or formatted here. The sidebar lines are the ones PoB's own sidebar shows, and the item text is
-- what PoB's own tooltip says, both with PoB's colour codes ("^7", "^xRRGGBB") left in for the interface to colour.
--
local t_insert = table.insert

local Sheet = { }

local function jsonArray(list)
	return setmetatable(list, { __jsontype = "array" })
end

-- PoB's sidebar, top to bottom: { label, value } for a line (the value is "" on a heading or note), false for a gap.
function Sheet.Sidebar(build)
	local rows = { }
	local statBox = build.controls and build.controls.statBox
	for _, entry in ipairs(statBox and statBox.list or { }) do
		if entry[1] then
			t_insert(rows, jsonArray({ tostring(entry[1]), entry[2] and tostring(entry[2]) or "" }))
		else
			t_insert(rows, false)
		end
	end
	return jsonArray(rows)
end

-- The warnings PoB shows under the sidebar (too many passives, unmet requirements...)
function Sheet.Warnings(build)
	local lines = { }
	local warnings = build.controls and build.controls.warnings
	for _, line in ipairs(warnings and warnings.lines or { }) do
		t_insert(lines, tostring(line))
	end
	return jsonArray(lines)
end

-- Skill groups in PoB's order. `main` marks the group the sidebar's numbers are for.
function Sheet.Skills(build)
	local groups = { }
	for index, group in ipairs(build.skillsTab.socketGroupList) do
		local gems = { }
		for _, gem in ipairs(group.gemList or { }) do
			local data = gem.gemData
			local effect = gem.grantedEffect or data and data.grantedEffect
			t_insert(gems, {
				name = gem.nameSpec ~= nil and gem.nameSpec ~= "" and gem.nameSpec or data and data.name or effect and effect.name or "?",
				level = gem.level,
				quality = gem.quality,
				enabled = gem.enabled and true or false,
				color = type(gem.color) == "string" and gem.color or nil,
				support = effect and effect.support and true or false,
			})
		end
		t_insert(groups, {
			index = index,
			label = group.displayLabel or group.label or "",
			slot = group.slot,
			enabled = group.enabled and true or false,
			main = index == build.mainSocketGroup,
			gems = jsonArray(gems),
		})
	end
	return jsonArray(groups)
end

-- What PoB's tooltip for an item says: { text, size } per line, false for a separator
local function itemTooltip(itemsTab, item, slot)
	local lines = { }
	local ok = pcall(function()
		local tooltip = new("Tooltip"):Tooltip()
		itemsTab:AddItemTooltip(tooltip, item, slot)
		for _, line in ipairs(tooltip.lines) do
			if line.text then
				t_insert(lines, jsonArray({ tostring(line.text), line.size or 16 }))
			elseif lines[#lines] then
				t_insert(lines, false)
			end
		end
	end)
	if not ok or #lines == 0 then
		-- The item as its raw text, which is always there
		lines = { }
		for line in tostring(item.raw or item.name or ""):gmatch("[^\r\n]+") do
			t_insert(lines, jsonArray({ line, 16 }))
		end
	end
	return jsonArray(lines)
end

-- Every slot that holds an item, in PoB's order: equipment, flasks and charms, then the jewels in the tree.
function Sheet.Items(build)
	local itemsTab = build.itemsTab
	local slots = { }
	for _, slot in ipairs(itemsTab.orderedSlots) do
		local item = itemsTab.items[slot.selItemId]
		if item then
			t_insert(slots, {
				slot = slot.slotName,
				label = slot.label or slot.slotName,
				socket = slot.nodeId,
				active = not slot.inactive,
				name = item.name,
				title = item.title,
				base = item.baseName,
				type = item.type,
				rarity = item.rarity,
				lines = itemTooltip(itemsTab, item, slot),
			})
		end
	end
	return jsonArray(slots)
end

-- How an option of the Configuration tab is edited: ticked, typed as a number, or picked from a list.
-- PoB's free-text options (custom modifiers) aren't offered yet.
local optionKinds = { check = "check", count = "number", integer = "number", countAllowZero = "number", float = "number", list = "list" }

local function configOptions()
	return require("Modules.ConfigOptions")
end

-- Whether PoB would show the option for this build: its own rule, as its Configuration tab applies it
local function optionShown(control)
	local shown = control.shown
	if type(shown) == "function" then
		local ok, result = pcall(shown, control)
		return ok and result and true or false
	end
	return shown and true or false
end

local function optionTip(tab, varData)
	local tip = varData.tooltip
	if type(tip) == "function" then
		local ok, text = pcall(tip, tab.modList, tab.build)
		tip = ok and text or nil
	end
	return type(tip) == "string" and tip ~= "" and tip or nil
end

-- PoB's Configuration tab: its sections in order, each with the options that apply to the build as it is now.
-- An option is { var, kind, label, tip?, changed, value?, placeholder?, choices?, selected? }: `value` is true or
-- false for a "check" and the number typed for a "number" (absent when the field is empty, where PoB uses
-- `placeholder`); a "list" has its `choices` (labels) and `selected`, the index of the one in use.
function Sheet.Config(build)
	local tab = build.configTab
	local set = tab.configSets[tab.activeConfigSetId]
	local sections, current = { }, nil
	for _, varData in ipairs(configOptions()) do
		local control = varData.var and tab.varControls[varData.var]
		local kind = optionKinds[varData.type]
		if varData.section then
			current = { name = varData.section, options = jsonArray({ }) }
			t_insert(sections, current)
		elseif current and control and kind and varData.label and optionShown(control) then
			local value = set.input[varData.var]
			local default = tab:GetDefaultState(varData.var, type(value))
			local option = {
				var = varData.var,
				kind = kind,
				label = varData.label,
				tip = optionTip(tab, varData),
				changed = value ~= nil and value ~= default,
			}
			if kind == "check" then
				option.value = value and true or false
			elseif kind == "number" then
				option.value = tonumber(value)
				option.placeholder = tonumber(set.placeholder[varData.var])
			else
				local choices = { }
				for index, choice in ipairs(control.list or varData.list) do
					choices[index] = tostring(choice.label)
					if choice.val == value or (value == nil and choice.val == default and not option.selected) then
						option.selected = index
					end
				end
				option.choices = jsonArray(choices)
			end
			t_insert(current.options, option)
		end
	end
	local shown = { }
	for _, section in ipairs(sections) do
		if #section.options > 0 then
			t_insert(shown, section)
		end
	end
	return jsonArray(shown)
end

-- Sets one option of the Configuration tab. `value` is true or false for a "check", a number (or nil or "" to
-- empty the field) for a "number", and the index of the choice for a "list".
function Sheet.SetConfig(build, var, value)
	local tab = build.configTab
	local varData
	for _, candidate in ipairs(configOptions()) do
		if candidate.var == var then
			varData = candidate
			break
		end
	end
	local control = varData and tab.varControls[var]
	local kind = varData and optionKinds[varData.type]
	if not control or not kind then
		error("there is no configuration option "..tostring(var), 0)
	end
	local input = tab.configSets[tab.activeConfigSetId].input
	if kind == "check" then
		if type(value) ~= "boolean" then
			error(var.." is ticked or not: its value must be true or false", 0)
		end
		input[var] = value
	elseif kind == "number" then
		if value == nil or value == "" then
			input[var] = nil
		else
			local number = tonumber(value)
			if not number or number ~= number or (varData.type ~= "float" and number ~= math.floor(number)) or (varData.type == "count" and number < 0) then
				error(tostring(value).." isn't a number "..var.." can take", 0)
			end
			input[var] = number
		end
	else
		local choice = (control.list or varData.list)[tonumber(value) or 0]
		if not choice then
			error(var.." has no choice number "..tostring(value), 0)
		end
		input[var] = choice.val
	end
	tab:UpdateControls()
	tab:BuildModList()
	build.modFlag = true
	build.buildFlag = true
	runCallback("OnFrame")
end

-- The text of one cell of the Calcs tab, as PoB writes it there
local function calcCell(tab, actor, colData)
	if not colData.format or not tab:CheckFlag(colData) then
		return ""
	end
	local ok, text = pcall(formatCalcStr, colData.format, actor, colData)
	return ok and tostring(text) or ""
end

-- PoB's Calcs tab for the main skill: the sections it shows, in its order, each with its rows.
-- A section is { name, extra?, colour, collapsed, rows }; a row is { label?, colour?, cells }, where a section
-- with several columns starts with a row of column headings that has no label. `colour` is one of PoB's colour
-- codes, and the cells keep theirs. What a cell is made of (PoB's breakdown) isn't part of this.
function Sheet.Calcs(build)
	local tab = build.calcsTab
	local sections = { }
	if not tab.calcsEnv then
		return jsonArray(sections)
	end
	local actor = tab.input.showMinion and tab.calcsEnv.minion or tab.calcsEnv.player
	for _, section in ipairs(tab.sectionList) do
		-- "SkillSelect" is PoB's own controls for picking the skill, which the main skill selector replaces
		if section.id ~= "SkillSelect" and tab:CheckFlag(section) then
			for _, subSection in ipairs(section.subSection) do
				local rows, labelled = { }, false
				for _, rowData in ipairs(subSection.data) do
					if tab:CheckFlag(rowData) then
						local cells, filled = { }, false
						for index, colData in ipairs(rowData) do
							cells[index] = calcCell(tab, actor, colData)
							filled = filled or cells[index] ~= ""
						end
						if filled then
							t_insert(rows, { label = rowData.label, colour = rowData.color, cells = jsonArray(cells) })
							labelled = labelled or rowData.label ~= nil
						end
					end
				end
				-- Column headings with nothing under them say nothing
				if labelled then
					local extra = subSection.data.extra and calcCell(tab, actor, { format = subSection.data.extra })
					t_insert(sections, {
						name = subSection.label,
						extra = extra ~= "" and extra or nil,
						colour = section.colour,
						collapsed = subSection.defaultCollapsed and true or false,
						rows = jsonArray(rows),
					})
				end
			end
		end
	end
	return jsonArray(sections)
end

function Sheet.Export(build)
	return { skills = Sheet.Skills(build), items = Sheet.Items(build), config = Sheet.Config(build), calcs = Sheet.Calcs(build) }
end

-- Makes a skill group the one the sidebar and node power are worked out for.
function Sheet.SetMainSkill(build, index)
	index = tonumber(index)
	if not index or not build.skillsTab.socketGroupList[index] then
		error("there is no skill group "..tostring(index), 0)
	end
	build.mainSocketGroup = index
	build.modFlag = true
	build.buildFlag = true
	runCallback("OnFrame")
end

return Sheet
