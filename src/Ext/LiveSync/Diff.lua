-- Path of Building
--
-- Module: LiveSync Diff
-- What changed between two CharModel models, and a human summary of it (headline + one fact per line).
-- Pure Lua. Display strings are plain ASCII: PoB's bitmap fonts have no arrow or middle dot glyphs.
--
local pairs = pairs
local ipairs = ipairs
local type = type
local tostring = tostring
local tonumber = tonumber
local t_insert = table.insert
local t_sort = table.sort
local t_concat = table.concat
local s_format = string.format

local CharModel = LoadModule("Ext/LiveSync/CharModel")
local Stats = LoadModule("Ext/LiveSync/Stats")

local M = { }

-- Separator between headline parts, and the arrow in "from -> to" lines.
M.SEP = " | "
M.ARROW = " -> "
-- More item changes than this are counted in the headline instead of listed.
M.HEADLINE_MAX_ITEMS = 3

local function nodeDisplayName(opts, id)
	local name = opts and opts.nodeName and opts.nodeName(id)
	if type(name) ~= "string" or name == "" then
		name = "#" .. tostring(id)
	end
	return name
end

-- Multiset difference of two string lists: entries of a missing from b (duplicates counted).
local function listMinus(a, b)
	local counts = { }
	for _, v in ipairs(b or { }) do
		counts[v] = (counts[v] or 0) + 1
	end
	local out = { }
	for _, v in ipairs(a or { }) do
		if (counts[v] or 0) > 0 then
			counts[v] = counts[v] - 1
		else
			t_insert(out, v)
		end
	end
	return out
end

-- nodeId -> 0 (main tree) or the weapon set number.
local function allocatedNodes(passives)
	local nodes = { }
	if type(passives) ~= "table" then
		return nodes
	end
	for _, id in ipairs(passives.hashes or { }) do
		nodes[id] = 0
	end
	for set = 1, 3 do
		for _, id in ipairs(passives["weaponSet" .. set] or { }) do
			nodes[id] = set
		end
	end
	return nodes
end

local function sortedKeys(t)
	local keys = { }
	for k in pairs(t) do
		t_insert(keys, k)
	end
	t_sort(keys)
	return keys
end

local function diffPassives(diff, prev, nextModel, opts)
	local prevPassives = prev and prev.passives or { }
	local nextPassives = nextModel.passives or { }
	local before, after = allocatedNodes(prevPassives), allocatedNodes(nextPassives)
	local nextAttributes = nextPassives.attributes or { }
	local prevAttributes = prevPassives.attributes or { }
	local function entry(id, attributes)
		local e = { id = id, name = nodeDisplayName(opts, id) }
		local attribute = attributes[tostring(id)]
		if attribute then
			e.attribute = attribute
			e.name = e.name .. " (" .. attribute .. ")"
		end
		return e
	end
	for _, id in ipairs(sortedKeys(after)) do
		if before[id] == nil then
			t_insert(diff.passivesAdded, entry(id, nextAttributes))
		elseif before[id] ~= after[id] then
			t_insert(diff.weaponSetChanges, { id = id, name = nodeDisplayName(opts, id), from = before[id], to = after[id] })
		end
	end
	for _, id in ipairs(sortedKeys(before)) do
		if after[id] == nil then
			t_insert(diff.passivesRemoved, entry(id, prevAttributes))
		end
	end
	if prev then
		for _, key in ipairs(sortedKeys(nextAttributes)) do
			local id = tonumber(key)
			if prevAttributes[key] and prevAttributes[key] ~= nextAttributes[key] and before[id] ~= nil and after[id] ~= nil then
				t_insert(diff.attributeChanges, { id = id, name = nodeDisplayName(opts, id), from = prevAttributes[key], to = nextAttributes[key] })
			end
		end
		diff.questStatsAdded = listMinus(nextPassives.questStats, prevPassives.questStats)
		diff.questStatsRemoved = listMinus(prevPassives.questStats, nextPassives.questStats)
		if prevPassives.alternateAscendancy ~= nextPassives.alternateAscendancy then
			diff.alternateAscendancy = { from = prevPassives.alternateAscendancy, to = nextPassives.alternateAscendancy }
		end
	end
end

local function itemsOf(model)
	local all = { }
	if model then
		for slot, item in pairs(model.items or { }) do
			all[slot] = item
		end
		for slot, item in pairs(model.jewels or { }) do
			all[slot] = item
		end
	end
	return all
end

local function isJewelSlot(model, slot)
	return model and model.jewels and model.jewels[slot] ~= nil or false
end

local function diffItems(diff, prev, nextModel)
	local before, after = itemsOf(prev), itemsOf(nextModel)
	local slots = { }
	for slot in pairs(before) do
		slots[slot] = true
	end
	for slot in pairs(after) do
		slots[slot] = true
	end
	local slotList = sortedKeys(slots)
	t_sort(slotList, CharModel.CompareSlots)
	for _, slot in ipairs(slotList) do
		local a, b = before[slot], after[slot]
		local change
		if not a then
			change = { kind = "added", to = b.label, toItem = b, modsAdded = b.mods or { }, modsRemoved = { } }
		elseif not b then
			change = { kind = "removed", from = a.label, fromItem = a, modsAdded = { }, modsRemoved = a.mods or { } }
		elseif a.name ~= b.name or a.baseType ~= b.baseType or a.rarity ~= b.rarity then
			change = { kind = "swapped", from = a.label, to = b.label, fromItem = a, toItem = b,
				modsAdded = listMinus(b.mods, a.mods), modsRemoved = listMinus(a.mods, b.mods) }
		else
			local modsAdded, modsRemoved = listMinus(b.mods, a.mods), listMinus(a.mods, b.mods)
			local runesAdded, runesRemoved = listMinus(b.runes, a.runes), listMinus(a.runes, b.runes)
			local flagsAdded, flagsRemoved = listMinus(b.flags, a.flags), listMinus(a.flags, b.flags)
			if #modsAdded > 0 or #modsRemoved > 0 or #runesAdded > 0 or #runesRemoved > 0 or #flagsAdded > 0 or #flagsRemoved > 0
				or a.quality ~= b.quality or a.corrupted ~= b.corrupted or a.typeLine ~= b.typeLine then
				change = { kind = "modified", from = a.label, to = b.label, fromItem = a, toItem = b,
					modsAdded = modsAdded, modsRemoved = modsRemoved,
					runesAdded = runesAdded, runesRemoved = runesRemoved,
					flagsAdded = flagsAdded, flagsRemoved = flagsRemoved }
				if a.quality ~= b.quality then
					change.qualityFrom, change.qualityTo = a.quality, b.quality
				end
				if a.corrupted ~= b.corrupted then
					change.corruptedFrom, change.corruptedTo = a.corrupted, b.corrupted
				end
			end
		end
		if change then
			change.slot = slot
			change.isJewel = isJewelSlot(nextModel, slot) or isJewelSlot(prev, slot)
			t_insert(diff.items, change)
		end
	end
end

local function skillsByKey(model)
	local out = { }
	for _, skill in ipairs(model and model.skills or { }) do
		out[skill.key or skill.name] = skill
	end
	return out
end

local function supportNames(skill)
	local names = { }
	for _, support in ipairs(skill.supports or { }) do
		t_insert(names, support.name)
	end
	return names
end

local function diffSkills(diff, prev, nextModel)
	local before, after = skillsByKey(prev), skillsByKey(nextModel)
	local keys = { }
	for key in pairs(before) do
		keys[key] = true
	end
	for key in pairs(after) do
		keys[key] = true
	end
	for _, key in ipairs(sortedKeys(keys)) do
		local a, b = before[key], after[key]
		if not a then
			t_insert(diff.skills, { kind = "added", key = key, name = b.name, levelTo = b.level, qualityTo = b.quality,
				corruptLevelTo = b.corruptLevel, corruptedTo = b.corrupted,
				supportsAdded = supportNames(b), supportsRemoved = { } })
		elseif not b then
			t_insert(diff.skills, { kind = "removed", key = key, name = a.name, levelFrom = a.level, qualityFrom = a.quality,
				supportsAdded = { }, supportsRemoved = supportNames(a) })
		else
			local namesA, namesB = supportNames(a), supportNames(b)
			local change = { kind = "changed", key = key, name = b.name,
				supportsAdded = listMinus(namesB, namesA), supportsRemoved = listMinus(namesA, namesB), supportsChanged = { } }
			local changed = #change.supportsAdded > 0 or #change.supportsRemoved > 0
			if a.level ~= b.level then
				change.levelFrom, change.levelTo = a.level, b.level
				changed = true
			end
			if a.quality ~= b.quality then
				change.qualityFrom, change.qualityTo = a.quality, b.quality
				changed = true
			end
			if (a.corruptLevel or 0) ~= (b.corruptLevel or 0) then
				change.corruptLevelFrom, change.corruptLevelTo = a.corruptLevel or 0, b.corruptLevel or 0
				changed = true
			end
			if (a.corrupted == true) ~= (b.corrupted == true) then
				change.corruptedFrom, change.corruptedTo = a.corrupted == true, b.corrupted == true
				changed = true
			end
			-- Same support on both sides but a different level, quality or corruption
			local supportsA = { }
			for _, s in ipairs(a.supports or { }) do
				supportsA[s.name] = supportsA[s.name] or s
			end
			for _, s in ipairs(b.supports or { }) do
				local old = supportsA[s.name]
				if old and (old.level ~= s.level or old.quality ~= s.quality or (old.corruptLevel or 0) ~= (s.corruptLevel or 0)
					or (old.corrupted == true) ~= (s.corrupted == true)) then
					t_insert(change.supportsChanged, { name = s.name, levelFrom = old.level, levelTo = s.level, qualityFrom = old.quality, qualityTo = s.quality,
						corruptLevelFrom = old.corruptLevel or 0, corruptLevelTo = s.corruptLevel or 0,
						corruptedFrom = old.corrupted == true, corruptedTo = s.corrupted == true })
					changed = true
				end
			end
			if changed or a.support ~= b.support then
				t_insert(diff.skills, change)
			end
		end
	end
end

local function countKeys(t)
	local n = 0
	for _ in pairs(t or { }) do
		n = n + 1
	end
	return n
end

--- Differences between two models. prev == nil gives an initial diff where everything is "added".
-- opts.nodeName(id) returns a passive's display name or nil (then "#<id>" is used).
function M.Compute(prev, nextModel, opts)
	nextModel = nextModel or { }
	local diff = {
		initial = prev == nil,
		empty = false,
		passivesAdded = { },
		passivesRemoved = { },
		attributeChanges = { },
		weaponSetChanges = { },
		questStatsAdded = { },
		questStatsRemoved = { },
		items = { },
		skills = { },
		current = {
			level = nextModel.level,
			class = nextModel.class,
			passives = countKeys(allocatedNodes(nextModel.passives)),
			items = countKeys(nextModel.items),
			jewels = countKeys(nextModel.jewels),
			skills = #(nextModel.skills or { }),
		},
	}
	if prev == nil then
		diff.level = { to = nextModel.level }
		diff.class = { to = nextModel.class }
	else
		if prev.level ~= nextModel.level then
			diff.level = { from = prev.level, to = nextModel.level }
		end
		if prev.class ~= nextModel.class then
			diff.class = { from = prev.class, to = nextModel.class }
		end
	end
	diffPassives(diff, prev, nextModel, opts)
	diffItems(diff, prev, nextModel)
	diffSkills(diff, prev, nextModel)
	diff.empty = not diff.initial and not diff.level and not diff.class and not diff.alternateAscendancy
		and #diff.passivesAdded == 0 and #diff.passivesRemoved == 0 and #diff.attributeChanges == 0
		and #diff.weaponSetChanges == 0 and #diff.questStatsAdded == 0 and #diff.questStatsRemoved == 0
		and #diff.items == 0 and #diff.skills == 0
	return diff
end

local function plural(n, word)
	return n .. " " .. word .. (n == 1 and "" or "s")
end

local function names(list, field)
	local out = { }
	for _, e in ipairs(list) do
		t_insert(out, field and e[field] or e)
	end
	return t_concat(out, ", ")
end

local function corruptLevelText(level)
	if not level or level == 0 then
		return "no level from corruption"
	end
	return s_format("%+d level%s from corruption", level, (level == 1 or level == -1) and "" or "s")
end

-- "corrupted, +1 level from corruption" for a skill change's corruption fields, or nil when they did not change.
local function corruptionChangeText(change)
	local parts = { }
	if change.corruptedFrom ~= nil then
		t_insert(parts, change.corruptedTo and "corrupted" or "no longer corrupted")
	end
	if change.corruptLevelFrom ~= nil then
		t_insert(parts, corruptLevelText(change.corruptLevelTo))
	end
	return #parts > 0 and t_concat(parts, ", ") or nil
end

local function gemLevelText(level, quality, corrupted, corruptLevel)
	local text = level and ("Lv " .. tostring(level)) or nil
	local function add(part)
		text = (text and (text .. ", ") or "") .. part
	end
	if quality and quality > 0 then
		add(tostring(quality) .. "% quality")
	end
	if corrupted then
		add("corrupted")
	end
	if corruptLevel and corruptLevel ~= 0 then
		add(corruptLevelText(corruptLevel))
	end
	return text
end

local function headlineParts(diff, deltas)
	local parts = { }
	local current = diff.current or { }
	local level = current.level or (diff.level and diff.level.to)
	if level then
		t_insert(parts, "Lv " .. tostring(level))
	end
	if diff.class and diff.class.from then
		t_insert(parts, tostring(diff.class.to))
	end
	local added, removed = #diff.passivesAdded, #diff.passivesRemoved
	if added > 0 and removed > 0 then
		t_insert(parts, s_format("+%d/-%d passives", added, removed))
	elseif added > 0 then
		t_insert(parts, "+" .. plural(added, "passive"))
	elseif removed > 0 then
		t_insert(parts, "-" .. plural(removed, "passive"))
	end
	if #diff.attributeChanges > 0 or #diff.weaponSetChanges > 0 then
		t_insert(parts, "tree respec")
	end
	if #diff.items > M.HEADLINE_MAX_ITEMS then
		t_insert(parts, plural(#diff.items, "item") .. " changed")
	else
		for _, change in ipairs(diff.items) do
			t_insert(parts, change.slot .. " " .. change.kind)
		end
	end
	local skillsAdded, skillsRemoved, skillsChanged = 0, 0, { }
	for _, change in ipairs(diff.skills) do
		if change.kind == "added" then
			skillsAdded = skillsAdded + 1
		elseif change.kind == "removed" then
			skillsRemoved = skillsRemoved + 1
		else
			t_insert(skillsChanged, change.name)
		end
	end
	if #skillsChanged == 1 then
		t_insert(parts, skillsChanged[1] .. " changed")
	elseif #skillsChanged > 1 then
		t_insert(parts, plural(#skillsChanged, "skill") .. " changed")
	end
	if skillsAdded > 0 then
		t_insert(parts, "+" .. plural(skillsAdded, "skill"))
	end
	if skillsRemoved > 0 then
		t_insert(parts, "-" .. plural(skillsRemoved, "skill"))
	end
	if #diff.questStatsAdded > 0 then
		t_insert(parts, "+" .. plural(#diff.questStatsAdded, "quest reward"))
	end
	for _, d in ipairs(deltas) do
		if d.key == "DPS" then
			t_insert(parts, "DPS " .. (d.pct and Stats.FormatPct(d.pct) or Stats.FormatDelta(d.key, d.delta)))
		end
	end
	return parts
end

local function itemLines(lines, change, arrow)
	local slot = change.slot
	if change.kind == "added" then
		t_insert(lines, s_format("%s added: %s", slot, change.to))
	elseif change.kind == "removed" then
		t_insert(lines, s_format("%s removed: %s", slot, change.from))
	elseif change.kind == "swapped" then
		t_insert(lines, s_format("%s: %s%s%s", slot, change.from, arrow, change.to))
	else
		if change.from ~= change.to then
			t_insert(lines, s_format("%s: %s%s%s", slot, change.from, arrow, change.to))
		end
		for _, mod in ipairs(change.modsAdded or { }) do
			t_insert(lines, s_format("%s gained: %s", slot, mod))
		end
		for _, mod in ipairs(change.modsRemoved or { }) do
			t_insert(lines, s_format("%s lost: %s", slot, mod))
		end
		for _, rune in ipairs(change.runesAdded or { }) do
			t_insert(lines, s_format("%s socketed: %s", slot, rune))
		end
		for _, rune in ipairs(change.runesRemoved or { }) do
			t_insert(lines, s_format("%s unsocketed: %s", slot, rune))
		end
		if change.qualityFrom ~= nil then
			t_insert(lines, s_format("%s quality: %d%%%s%d%%", slot, change.qualityFrom or 0, arrow, change.qualityTo or 0))
		end
		if change.corruptedTo == true then
			t_insert(lines, s_format("%s corrupted", slot))
		end
		for _, flag in ipairs(change.flagsAdded or { }) do
			t_insert(lines, s_format("%s now %s", slot, flag))
		end
		for _, flag in ipairs(change.flagsRemoved or { }) do
			t_insert(lines, s_format("%s no longer %s", slot, flag))
		end
	end
end

local function skillLines(lines, change, arrow)
	local name = change.name
	if change.kind == "added" then
		local detail = gemLevelText(change.levelTo, change.qualityTo, change.corruptedTo, change.corruptLevelTo)
		local text = "Skill added: " .. name .. (detail and (" (" .. detail .. ")") or "")
		if #change.supportsAdded > 0 then
			text = text .. " with " .. names(change.supportsAdded)
		end
		t_insert(lines, text)
	elseif change.kind == "removed" then
		t_insert(lines, "Skill removed: " .. name)
	else
		if change.levelFrom ~= nil or change.levelTo ~= nil then
			t_insert(lines, s_format("%s: Lv %s%s%s", name, tostring(change.levelFrom or "?"), arrow, tostring(change.levelTo or "?")))
		end
		if change.qualityFrom ~= nil or change.qualityTo ~= nil then
			t_insert(lines, s_format("%s: quality %d%%%s%d%%", name, change.qualityFrom or 0, arrow, change.qualityTo or 0))
		end
		for _, support in ipairs(change.supportsAdded) do
			t_insert(lines, s_format("%s: support added: %s", name, support))
		end
		for _, support in ipairs(change.supportsRemoved) do
			t_insert(lines, s_format("%s: support removed: %s", name, support))
		end
		local corruption = corruptionChangeText(change)
		if corruption then
			t_insert(lines, name .. ": " .. corruption)
		end
		for _, s in ipairs(change.supportsChanged or { }) do
			if s.levelFrom ~= s.levelTo or s.qualityFrom ~= s.qualityTo then
				t_insert(lines, s_format("%s: %s Lv %s/%s%%%sLv %s/%s%%", name, s.name, tostring(s.levelFrom or "?"), tostring(s.qualityFrom or 0), arrow, tostring(s.levelTo or "?"), tostring(s.qualityTo or 0)))
			end
			local corruptionChange = { corruptedTo = s.corruptedTo, corruptLevelTo = s.corruptLevelTo }
			if s.corruptedFrom ~= s.corruptedTo then
				corruptionChange.corruptedFrom = s.corruptedFrom
			end
			if s.corruptLevelFrom ~= s.corruptLevelTo then
				corruptionChange.corruptLevelFrom = s.corruptLevelFrom
			end
			local supportCorruption = corruptionChangeText(corruptionChange)
			if supportCorruption then
				t_insert(lines, s_format("%s: %s %s", name, s.name, supportCorruption))
			end
		end
	end
end

--- Human summary of a diff: { headline, lines, deltas }. prevStats/nextStats are Stats.Extract tables;
-- stat deltas are included when both are given. opts.sep / opts.arrow override M.SEP / M.ARROW.
function M.Summarize(diff, prevStats, nextStats, opts)
	opts = opts or { }
	local sep, arrow = opts.sep or M.SEP, opts.arrow or M.ARROW
	local deltas = (prevStats and nextStats) and Stats.Deltas(prevStats, nextStats) or { }
	local lines = { }
	if diff.initial then
		local current = diff.current or { }
		local headline = s_format("Initial snapshot: Lv %s %s, %s, %s, %s", tostring(current.level or "?"), tostring(current.class or "?"),
			plural(current.passives or #diff.passivesAdded, "passive"), plural((current.items or 0) + (current.jewels or 0), "item"),
			plural(current.skills or 0, "skill"))
		t_insert(lines, headline)
		for _, entry in ipairs(Stats.LIST) do
			if nextStats and type(nextStats[entry.key]) == "number" then
				t_insert(lines, entry.label .. " " .. Stats.Format(entry.key, nextStats[entry.key]))
			end
		end
		return { headline = headline, lines = lines, deltas = deltas }
	end
	if diff.level then
		t_insert(lines, s_format("Level %s%s%s", tostring(diff.level.from or "?"), arrow, tostring(diff.level.to or "?")))
	end
	if diff.class then
		t_insert(lines, s_format("Class: %s%s%s", tostring(diff.class.from or "?"), arrow, tostring(diff.class.to or "?")))
	end
	if diff.alternateAscendancy then
		t_insert(lines, s_format("Alternate ascendancy: %s%s%s", tostring(diff.alternateAscendancy.from or "none"), arrow, tostring(diff.alternateAscendancy.to or "none")))
	end
	if #diff.passivesAdded > 0 then
		t_insert(lines, s_format("Passives +%d: %s", #diff.passivesAdded, names(diff.passivesAdded, "name")))
	end
	if #diff.passivesRemoved > 0 then
		t_insert(lines, s_format("Passives -%d: %s", #diff.passivesRemoved, names(diff.passivesRemoved, "name")))
	end
	for _, change in ipairs(diff.attributeChanges) do
		t_insert(lines, s_format("%s: %s%s%s", change.name, change.from, arrow, change.to))
	end
	for _, change in ipairs(diff.weaponSetChanges) do
		local function setName(set)
			return set == 0 and "main tree" or ("weapon set " .. set)
		end
		t_insert(lines, s_format("%s: %s%s%s", change.name, setName(change.from), arrow, setName(change.to)))
	end
	for _, stat in ipairs(diff.questStatsAdded) do
		t_insert(lines, "Quest reward: " .. stat)
	end
	for _, stat in ipairs(diff.questStatsRemoved) do
		t_insert(lines, "Quest reward removed: " .. stat)
	end
	for _, change in ipairs(diff.items) do
		itemLines(lines, change, arrow)
	end
	for _, change in ipairs(diff.skills) do
		skillLines(lines, change, arrow)
	end
	if diff.empty then
		t_insert(lines, "No build changes")
	end
	for _, d in ipairs(deltas) do
		t_insert(lines, Stats.FormatDeltaLine(d, arrow))
	end
	local parts = headlineParts(diff, deltas)
	if diff.empty then
		t_insert(parts, #deltas > 0 and "stats changed" or "no changes")
	end
	return { headline = t_concat(parts, sep), lines = lines, deltas = deltas }
end

return M
