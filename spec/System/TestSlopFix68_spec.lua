-- Path of Slop #68 (src/Ext/Fixes/PassiveIds.lua): the 1.0 tree's nodes carry the game's passive ids, not their
-- names, and PoB's export to the game's build planner writes those ids.
describe("Path of Slop #68: the game's passive ids on the 1.0 tree", function()
	local BuildExportPoE2 = require("Modules.BuildExportPoE2")

	-- Passives of an Assassin build as the game names them in its .build file (Mobalytics' export), by node id,
	-- with the names the game shows for them
	local KNOWN = {
		[10364] = { "attack_speed25", "Attack Damage" },
		[42857] = { "attack_speed27", "Attack Damage" },
		[7576] = { "attack_damage1", "Attack Damage" },
		[49220] = { "shadow_monk_notable1", "Flow Like Water" },
		[36778] = { "lightning42", "Shock Chance" },
		[31288] = { "shadow_impale7", "Impale Magnitude" },
		[60184] = { "shadow_stealth24", "Ambush Damage" },
		[22517] = { "poison33", "Poison Damage" },
		[57230] = { "chaos8", "Physical Damage" },
		[39881] = { "physical32__", "Staggering Palm" },
		[12078] = { "projectiles13", "Projectile Damage" },
		[1053] = { "AscendancyShadow1Notable5", "Prospero's Blade" },
		[43404] = { "AscendancyShadow1Small6_", "Damage against Unique Targets" },
	}

	it("gives the nodes behind the game's ids those ids", function()
		local tree = main:LoadTree("1_0")
		for nodeId, known in pairs(KNOWN) do
			local node = tree.nodes[nodeId]
			assert.are.equal(known[2], node.dn)
			assert.are.equal(known[1], node.stringId)
			-- The internal name PoB shows in dev mode follows
			assert.are.equal(known[1], node.iname)
		end
	end)

	it("leaves no node of the 1.0 tree with its name as its id", function()
		local named, count = { }, 0
		for nodeId, node in pairs(main:LoadTree("1_0").nodes) do
			count = count + 1
			if node.stringId == node.dn then
				table.insert(named, nodeId)
			end
		end
		assert.is_true(count > 5000)
		assert.are.same({ }, named)
	end)

	it("changes only the trees it has ids for, and only nodes whose id is still their name", function()
		local fix = LoadModule("Ext/Fixes/PassiveIds")
		local older = { treeVersion = "0_5", nodes = { [36778] = { name = "Shock Chance", stringId = "Shock Chance" } } }
		fix(older)
		assert.are.equal("Shock Chance", older.nodes[36778].stringId)
		local fixed = { treeVersion = "1_0", nodes = { [36778] = { name = "Shock Chance", stringId = "lightning_upstream" }, [70000] = { name = "Made up", stringId = "Made up" } } }
		fix(fixed)
		assert.are.equal("lightning_upstream", fixed.nodes[36778].stringId)
		assert.are.equal("Made up", fixed.nodes[70000].stringId)
	end)

	it("writes the game's ids when it exports a 1.0 build to the game's build planner", function()
		newBuild()
		assert.are.equal("1_0", build.spec.treeVersion)
		build.spec:AllocNode(build.spec.nodes[10364])
		build.spec:AllocNode(build.spec.nodes[22517])
		local exported = BuildExportPoE2.BuildTable(build, { }, {
			specIndex = build.treeTab.activeSpec,
			skillSetId = build.skillsTab.activeSkillSetId,
			itemSetId = build.itemsTab.activeItemSetId,
		})

		local ids = LoadModule("Ext/Fixes/PassiveIds_1_0")
		local expected, written = { }, { }
		for nodeId, node in pairs(build.spec.allocNodes) do
			-- The exporter leaves out the nodes PoB makes up for jewels the same way (ids from 65536 up)
			if type(nodeId) == "number" and nodeId < 65536 then
				table.insert(expected, ids[nodeId])
			end
		end
		for _, passive in ipairs(exported.passives) do
			table.insert(written, passive.id)
		end
		table.sort(expected)
		table.sort(written)
		assert.is_true(#written > 2)
		assert.are.same(expected, written)
		local has = { }
		for _, id in ipairs(written) do
			has[id] = true
		end
		assert.is_true(has.attack_speed25)
		assert.is_true(has.poison33)
	end)
end)
