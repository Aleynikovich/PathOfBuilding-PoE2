-- Fork feature: Ext/Engine. What a user interface shows beside the tree must be what PoB itself shows: its sidebar,
-- its skill groups, the text of its item tooltips and its configuration options. A change must do what PoB's own
-- controls do.
describe("Engine sheet", function()
	local dkjson = require("dkjson")
	local Engine
	local FIXTURE = "../spec/System/fixtures/Engine/witch61.xml"

	local function request(tbl)
		return dkjson.decode(Engine.Handle(dkjson.encode(tbl)))
	end

	local function ok(tbl)
		local answer = request(tbl)
		assert.is_true(answer.ok, answer.error)
		return answer
	end

	local function refused(tbl)
		local answer = request(tbl)
		assert.is_false(answer.ok)
		return answer.error
	end

	-- The configuration options by name
	local function options()
		local byVar = { }
		for _, section in ipairs(ok({ cmd = "sheet" }).sheet.config) do
			for _, option in ipairs(section.options) do
				byVar[option.var] = option
			end
		end
		return byVar
	end

	-- The first option, in PoB's order, that `wanted` accepts
	local function firstOption(wanted)
		for _, section in ipairs(ok({ cmd = "sheet" }).sheet.config) do
			for _, option in ipairs(section.options) do
				if wanted(option) then
					return option
				end
			end
		end
		error("the fixture shows no such option")
	end

	before_each(function()
		Engine = LoadModule("Ext/Engine/Engine")
		ok({ cmd = "load", file = FIXTURE, name = "Engine fixture" })
	end)

	it("gives the sidebar as PoB lists it", function()
		local summary = ok({ cmd = "summary" }).summary
		local list = build.controls.statBox.list
		assert.is_true(#list > 10)
		assert.are.equal(#list, #summary.sidebar)
		for index, row in ipairs(summary.sidebar) do
			if list[index][1] then
				assert.are.equal(tostring(list[index][1]), row[1])
				assert.are.equal(list[index][2] and tostring(list[index][2]) or "", row[2])
			else
				assert.is_false(row)
			end
		end
		assert.is_table(summary.warnings)
	end)

	it("lists the skill groups and makes another one the main skill", function()
		local skills = ok({ cmd = "sheet" }).sheet.skills
		assert.are.equal(#build.skillsTab.socketGroupList, #skills)
		local main, other
		for _, group in ipairs(skills) do
			local real = build.skillsTab.socketGroupList[group.index]
			assert.are.equal(#real.gemList, #group.gems)
			for index, gem in ipairs(group.gems) do
				assert.is_string(gem.name)
				assert.are.equal(real.gemList[index].level, gem.level)
			end
			if group.main then
				assert.is_nil(main)
				main = group.index
			elseif group.enabled and #group.gems > 0 then
				other = other or group.index
			end
		end
		assert.are.equal(build.mainSocketGroup, main)
		assert.is_truthy(other, "the fixture has one skill group only")

		local before = ok({ cmd = "summary" }).summary
		local answer = ok({ cmd = "skills.main", index = other })
		assert.are.equal(other, build.mainSocketGroup)
		assert.is_false(build.buildFlag)
		-- The numbers are those of the other skill
		assert.are_not.same(before.sidebar, answer.summary.sidebar)
		for _, group in ipairs(ok({ cmd = "sheet" }).sheet.skills) do
			assert.are.equal(group.index == other, group.main)
		end

		assert.matches("no skill group", refused({ cmd = "skills.main", index = #skills + 1 }))
		assert.are.equal(other, build.mainSocketGroup)
	end)

	it("gives every equipped item in the words of PoB's tooltip", function()
		local items = ok({ cmd = "sheet" }).sheet.items
		local equipped = 0
		for _, slot in ipairs(build.itemsTab.orderedSlots) do
			if build.itemsTab.items[slot.selItemId] then
				equipped = equipped + 1
			end
		end
		assert.is_true(equipped > 5)
		assert.are.equal(equipped, #items)
		for _, entry in ipairs(items) do
			local item = build.itemsTab.items[build.itemsTab.slots[entry.slot].selItemId]
			assert.are.equal(item.name, entry.name)
			assert.are.equal(item.rarity, entry.rarity)
			assert.is_true(#entry.lines > 2)
			local text = { }
			for _, line in ipairs(entry.lines) do
				if line then
					assert.is_number(line[2])
					text[#text + 1] = StripEscapes(line[1])
				end
			end
			assert.is_truthy(table.concat(text, "\n"):find(item.baseName, 1, true), entry.slot.." doesn't name its item")
		end
	end)

	it("gives the Calcs tab as PoB shows it", function()
		local tab = build.calcsTab
		local actor = tab.calcsEnv.player
		local calcs = ok({ cmd = "sheet" }).sheet.calcs
		assert.is_true(#calcs > 20)
		for _, section in ipairs(calcs) do
			assert.is_string(section.name)
			assert.is_true(#section.name > 0)
			assert.is_string(section.colour)
			assert.are.equal("^", section.colour:sub(1, 1))
			assert.is_boolean(section.collapsed)
			local labelled = false
			for _, row in ipairs(section.rows) do
				labelled = labelled or row.label ~= nil
				for _, cell in ipairs(row.cells) do
					assert.is_string(cell)
				end
			end
			assert.is_true(labelled, section.name.." has no row with a label")
		end

		-- The sections are PoB's, in PoB's order
		local shown, byLabel = { }, { }
		for _, section in ipairs(tab.sectionList) do
			if section.id ~= "SkillSelect" and tab:CheckFlag(section) then
				for _, subSection in ipairs(section.subSection) do
					shown[#shown + 1] = subSection.label
					byLabel[subSection.label] = subSection
				end
			end
		end
		local at = 1
		for _, section in ipairs(calcs) do
			assert.is_truthy(byLabel[section.name], section.name.." isn't a section of PoB")
			while shown[at] ~= section.name do
				at = at + 1
				assert.is_true(at <= #shown, section.name.." is out of PoB's order")
			end
			at = at + 1
		end

		-- A single value is written as PoB writes it
		local checked = 0
		for index = 1, 10 do
			local section = calcs[index]
			for _, row in ipairs(section.rows) do
				if row.label and #row.cells == 1 and row.cells[1] ~= "" then
					local colData
					for _, rowData in ipairs(byLabel[section.name].data) do
						if rowData.label == row.label and #rowData == 1 and rowData[1].format and tab:CheckFlag(rowData) then
							colData = rowData[1]
							break
						end
					end
					assert.is_truthy(colData, section.name..": "..row.label.." isn't a single value of PoB")
					assert.are.equal(formatCalcStr(colData.format, actor, colData), row.cells[1])
					checked = checked + 1
					break
				end
			end
		end
		assert.is_true(checked >= 5)

		-- After an edit that changes the numbers, the export follows
		local boss = options().enemyIsBoss
		ok({ cmd = "config.set", var = "enemyIsBoss", value = boss.selected == 1 and 2 or 1 })
		assert.are_not.same(calcs, ok({ cmd = "sheet" }).sheet.calcs)
	end)

	it("lists the configuration options PoB shows for the build", function()
		local tab = build.configTab
		local sections = ok({ cmd = "sheet" }).sheet.config
		assert.is_true(#sections >= 3)
		local seen, count = { }, 0
		for _, section in ipairs(sections) do
			assert.is_string(section.name)
			assert.is_true(#section.options > 0)
			for _, option in ipairs(section.options) do
				assert.is_nil(seen[option.var], option.var.." is listed twice")
				seen[option.var] = true
				count = count + 1
				local control = tab.varControls[option.var]
				assert.is_truthy(control, option.var.." isn't an option of PoB")
				assert.is_true(control.shown(control))
				assert.is_string(option.label)
				if option.kind == "check" then
					assert.are.equal(tab.input[option.var] and true or false, option.value)
				elseif option.kind == "number" then
					assert.are.equal(tab.input[option.var], option.value)
					assert.are.equal(tab.placeholder[option.var], option.placeholder)
				else
					assert.are.equal("list", option.kind)
					assert.are.equal(#control.list, #option.choices)
					local value = tab.input[option.var]
					if value == nil then
						value = tab:GetDefaultState(option.var)
					end
					assert.are.equal(value, control.list[option.selected].val)
				end
			end
		end
		assert.is_true(count > 30)
		-- PoB works out the enemy's level and stats when none are typed
		local level = options().enemyLevel
		assert.is_nil(level.value)
		assert.is_true(level.placeholder > 0)
	end)

	it("sets options the way PoB's Configuration tab does", function()
		local tab = build.configTab
		local before = ok({ cmd = "summary" }).summary

		-- A list is set by the number of the choice
		local boss = options().enemyIsBoss
		local choice = boss.selected == 1 and 2 or 1
		local answer = ok({ cmd = "config.set", var = "enemyIsBoss", value = choice })
		assert.are.equal(tab.varControls.enemyIsBoss.list[choice].val, tab.input.enemyIsBoss)
		assert.is_false(build.buildFlag)
		assert.are_not.same(before.stats, answer.summary.stats)
		assert.are.equal(choice, options().enemyIsBoss.selected)
		assert.is_true(options().enemyIsBoss.changed)

		-- A number is typed, or the field emptied again
		ok({ cmd = "config.set", var = "enemyLevel", value = 40 })
		assert.are.equal(40, tab.input.enemyLevel)
		assert.are.equal(40, tab.enemyLevel)
		assert.are.equal(40, options().enemyLevel.value)
		ok({ cmd = "config.set", var = "enemyLevel", value = "" })
		assert.is_nil(tab.input.enemyLevel)
		assert.is_nil(options().enemyLevel.value)

		-- A check is ticked or not
		local check = firstOption(function(option)
			return option.kind == "check" and option.value == false
		end)
		ok({ cmd = "config.set", var = check.var, value = true })
		assert.is_true(tab.input[check.var])
		assert.is_true(options()[check.var].value)
		ok({ cmd = "config.set", var = check.var, value = false })
		assert.is_false(tab.input[check.var])
	end)

	it("refuses values an option can't take, and changes nothing", function()
		local tab = build.configTab
		local before = ok({ cmd = "summary" }).summary
		local check = firstOption(function(option)
			return option.kind == "check"
		end)
		local checked = tab.input[check.var]

		assert.matches("no configuration option", refused({ cmd = "config.set", var = "noSuchOption", value = true }))
		assert.matches("true or false", refused({ cmd = "config.set", var = check.var, value = 1 }))
		assert.matches("isn't a number", refused({ cmd = "config.set", var = "enemyLevel", value = "high" }))
		assert.matches("isn't a number", refused({ cmd = "config.set", var = "enemyLevel", value = 40.5 }))
		assert.matches("no choice number", refused({ cmd = "config.set", var = "enemyIsBoss", value = 99 }))

		assert.are.equal(checked, tab.input[check.var])
		assert.is_nil(tab.input.enemyLevel)
		assert.are.same(before, ok({ cmd = "summary" }).summary)
	end)

	it("saves the configuration with the build", function()
		local boss = options().enemyIsBoss
		local choice = boss.selected == 1 and 2 or 1
		ok({ cmd = "config.set", var = "enemyIsBoss", value = choice })
		local edited = ok({ cmd = "config.set", var = "enemyLevel", value = 40 })

		local again = ok({ cmd = "load", xml = ok({ cmd = "save" }).xml, name = "Saved" })
		assert.are.same(edited.summary.stats, again.summary.stats)
		local saved = options()
		assert.are.equal(choice, saved.enemyIsBoss.selected)
		assert.are.equal(40, saved.enemyLevel.value)
	end)
end)
