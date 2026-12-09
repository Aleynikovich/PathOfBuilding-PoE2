-- Path of Building
--
-- Module: LiveSync Stats
-- The build stats a snapshot keeps (from build.calcsTab.mainOutput), their deltas and display strings.
-- Pure Lua.
--
local ipairs = ipairs
local type = type
local tostring = tostring
local m_abs = math.abs
local m_floor = math.floor
local s_format = string.format

local M = { }

-- key: output key (DPS is synthetic, see Extract). fmt: "d" (integer) or ".1f". percent: value is a percentage.
-- lowerIsBetter: a decrease is an improvement. showPct: deltas also show the relative change.
M.LIST = {
	{ key = "DPS", label = "DPS", fmt = ".1f", showPct = true },
	{ key = "TotalEHP", label = "Effective Hit Pool", fmt = "d", showPct = true },
	{ key = "Life", label = "Life", fmt = "d" },
	{ key = "EnergyShield", label = "Energy Shield", fmt = "d" },
	{ key = "Mana", label = "Mana", fmt = "d" },
	{ key = "Spirit", label = "Spirit", fmt = "d" },
	{ key = "FireResist", label = "Fire Resistance", fmt = "d", percent = true },
	{ key = "ColdResist", label = "Cold Resistance", fmt = "d", percent = true },
	{ key = "LightningResist", label = "Lightning Resistance", fmt = "d", percent = true },
	{ key = "ChaosResist", label = "Chaos Resistance", fmt = "d", percent = true },
	{ key = "Armour", label = "Armour", fmt = "d" },
	{ key = "Evasion", label = "Evasion", fmt = "d" },
	{ key = "Str", label = "Strength", fmt = "d" },
	{ key = "Dex", label = "Dexterity", fmt = "d" },
	{ key = "Int", label = "Intelligence", fmt = "d" },
}

M.BY_KEY = { }
for _, entry in ipairs(M.LIST) do
	M.BY_KEY[entry.key] = entry
end

M.thousandsSeparator = ","

local function round(value, decimals)
	local scale = 10 ^ (decimals or 0)
	return m_floor(value * scale + 0.5) / scale
end

local function decimalsOf(entry, value)
	if entry and entry.fmt then
		return entry.fmt == ".1f" and 1 or 0
	end
	return value == m_floor(value) and 0 or 1
end

local function withSeparators(text)
	local sign, int, frac = text:match("^([%-+]?)(%d+)(.*)$")
	if not int then
		return text
	end
	local sep = M.thousandsSeparator or ""
	if sep ~= "" then
		int = int:reverse():gsub("(%d%d%d)", "%1" .. sep:reverse()):reverse()
		if int:sub(1, #sep) == sep then
			int = int:sub(#sep + 1)
		end
	end
	return sign .. int .. frac
end

--- Flat { key = number } of the LIST stats found in a calcs output table.
-- DPS is FullDPS when present and > 0, otherwise CombinedDPS (or TotalDPS).
function M.Extract(output)
	local stats = { }
	if type(output) ~= "table" then
		return stats
	end
	for _, entry in ipairs(M.LIST) do
		local value
		if entry.key == "DPS" then
			if type(output.FullDPS) == "number" and output.FullDPS > 0 then
				value = output.FullDPS
			elseif type(output.CombinedDPS) == "number" then
				value = output.CombinedDPS
			else
				value = output.TotalDPS
			end
		else
			value = output[entry.key]
		end
		if type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge then
			stats[entry.key] = round(value, decimalsOf(entry, value))
		end
	end
	return stats
end

--- Display string of a stat value: "1,234", "857.4", "75%".
function M.Format(key, value)
	if type(value) ~= "number" then
		return "-"
	end
	local entry = M.BY_KEY[key]
	local decimals = decimalsOf(entry, value)
	local text = withSeparators(s_format("%." .. decimals .. "f", round(value, decimals)))
	if entry and entry.percent then
		text = text .. "%"
	end
	return text
end

--- Signed display string of a difference: "+66", "-5%", "+119.9".
function M.FormatDelta(key, delta)
	local text = M.Format(key, m_abs(delta))
	return (delta < 0 and "-" or "+") .. text
end

--- Signed relative change: "+12.3%".
function M.FormatPct(pct)
	return (pct < 0 and "-" or "+") .. s_format("%.1f%%", m_abs(pct))
end

--- Changed stats only, in list order: { key, label, from, to, delta, pct (nil when from == 0), better }.
-- A stat counts as changed when its displayed value changes. list defaults to LIST.
function M.Deltas(prev, nextStats, list)
	local out = { }
	if type(prev) ~= "table" or type(nextStats) ~= "table" then
		return out
	end
	for _, entry in ipairs(list or M.LIST) do
		local from, to = prev[entry.key], nextStats[entry.key]
		if type(from) == "number" and type(to) == "number" then
			local decimals = decimalsOf(entry, from) > 0 and 1 or decimalsOf(entry, to)
			if round(from, decimals) ~= round(to, decimals) then
				local delta = to - from
				local better
				if entry.lowerIsBetter then
					better = delta < 0
				else
					better = delta > 0
				end
				out[#out + 1] = {
					key = entry.key,
					label = entry.label or entry.key,
					from = from,
					to = to,
					delta = delta,
					pct = from ~= 0 and (delta * 100 / m_abs(from)) or nil,
					better = better,
					showPct = entry.showPct,
				}
			end
		end
	end
	return out
end

--- One line per delta: "Life 1,234 -> 1,300 (+66)", "DPS 857.4 -> 977.3 (+119.9, +14.0%)".
function M.FormatDeltaLine(d, arrow)
	local text = s_format("%s %s%s%s (%s", d.label, M.Format(d.key, d.from), arrow or " -> ", M.Format(d.key, d.to), M.FormatDelta(d.key, d.delta))
	if d.showPct and d.pct then
		text = text .. ", " .. M.FormatPct(d.pct)
	end
	return text .. ")"
end

return M
