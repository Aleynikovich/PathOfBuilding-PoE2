-- Fork feature: Ext/Engine. Node power split into slices must give exactly the numbers of upstream's PowerBuilder.
describe("Engine node power", function()
	local dkjson = require("dkjson")
	local Engine, NodePower
	local FIXTURE = "../spec/System/fixtures/Engine/witch61.xml"
	local POWER_FIELDS = { "distance", "singleStat", "pathPower", "offence", "defence" }

	local function request(tbl)
		return dkjson.decode(Engine.Handle(dkjson.encode(tbl)))
	end

	-- NaN never equals itself, so compare it by name
	local function norm(value)
		if value ~= value then
			return "nan"
		end
		return value
	end

	-- What PoB itself works out: upstream's PowerBuilder over the whole tree, untouched
	local function upstream(stat, maxDepth)
		local calcsTab = build.calcsTab
		calcsTab.powerStat = NodePower.FindStat(stat)
		calcsTab.nodePowerMaxDepth = maxDepth
		calcsTab.powerMax = nil
		calcsTab.pathPowerQueue = nil
		local builder = coroutine.create(calcsTab.PowerBuilder)
		while coroutine.status(builder) ~= "dead" do
			assert(coroutine.resume(builder, calcsTab))
		end
		-- PowerBuilder only queues the whole-path calculations; the power report runs them next
		if calcsTab.pathPowerQueue then
			builder = coroutine.create(calcsTab.PathPowerBuilder)
			while coroutine.status(builder) ~= "dead" do
				assert(coroutine.resume(builder, calcsTab))
			end
		end
		local nodes, count = { }, 0
		for nodeId, node in pairs(build.spec.nodes) do
			if next(node.power) ~= nil then
				local entry = { }
				for _, field in ipairs(POWER_FIELDS) do
					entry[field] = node.power[field]
				end
				nodes[nodeId] = entry
				count = count + 1
			end
		end
		local powerMax = { }
		for _, field in ipairs(NodePower.MAX_FIELDS) do
			powerMax[field] = calcsTab.powerMax[field]
		end
		calcsTab.powerStat, calcsTab.nodePowerMaxDepth, calcsTab.powerMax = nil, nil, nil
		calcsTab.pathPowerQueue = nil
		return { nodes = nodes, count = count, powerMax = powerMax }
	end

	local function sliced(sliceCount, stat, maxDepth)
		local results = { }
		for index, ids in ipairs(NodePower.Plan(build, sliceCount, stat)) do
			results[index] = NodePower.RunSlice(build, ids, { stat = stat, maxDepth = maxDepth, cluster = index == 1 })
		end
		return NodePower.Merge(results)
	end

	local function assertSame(expected, merged)
		assert.are.equal(expected.count, #merged.nodes)
		for _, entry in ipairs(merged.nodes) do
			local want = expected.nodes[entry.id]
			assert.is_truthy(want, "node " .. tostring(entry.id) .. " has power only when sliced")
			for _, field in ipairs(POWER_FIELDS) do
				assert.are.equal(norm(want[field]), norm(entry[field]), field .. " of node " .. tostring(entry.id))
			end
		end
		for _, field in ipairs(NodePower.MAX_FIELDS) do
			assert.are.equal(norm(expected.powerMax[field]), norm(merged.powerMax[field]), "powerMax." .. field)
		end
	end

	setup(function()
		Engine = LoadModule("Ext/Engine/Engine")
		NodePower = Engine.NodePower
		local answer = request({ cmd = "load", file = FIXTURE, name = "Engine fixture" })
		assert.is_true(answer.ok, answer.error)
	end)

	teardown(function()
		-- newBuild() takes care of resetting everything in setup()
	end)

	it("loads a build from XML and reports a summary", function()
		local answer = request({ cmd = "summary" })
		assert.is_true(answer.ok, answer.error)
		assert.are.equal("Witch", answer.summary.className)
		assert.are.equal("Infernalist", answer.summary.ascendancy)
		assert.are.equal(61, answer.summary.level)
		assert.is_true(answer.summary.allocatedNodes > 10)
		assert.is_true(answer.summary.stats.Life > 0)
		assert.is_true(answer.summary.stats.CombinedDPS > 0)
	end)

	it("plans every node with modifiers into exactly one slice, same modifiers together", function()
		for _, stat in ipairs({ false, "Life" }) do
			local slices = NodePower.Plan(build, 5, stat or nil)
			assert.are.equal(5, #slices)
			local sliceOf, sliceOfKey, planned = { }, { }, 0
			for index, ids in ipairs(slices) do
				assert.is_true(#ids > 0)
				for _, nodeId in ipairs(ids) do
					assert.is_nil(sliceOf[nodeId])
					sliceOf[nodeId] = index
					planned = planned + 1
					local modKey = build.spec.nodes[nodeId].modKey
					sliceOfKey[modKey] = sliceOfKey[modKey] or index
					assert.are.equal(sliceOfKey[modKey], index)
				end
			end
			local expected = 0
			for nodeId, node in pairs(build.spec.nodes) do
				if node.modKey ~= "" then
					expected = expected + 1
					assert.is_truthy(sliceOf[nodeId])
				end
			end
			assert.are.equal(expected, planned)
		end
	end)

	it("gives the same plan every time", function()
		local first = dkjson.encode(NodePower.Plan(build, 4, "Life"))
		assert.are.equal(first, dkjson.encode(NodePower.Plan(build, 4, "Life")))
	end)

	it("matches upstream for combined offence/defence over the whole tree", function()
		local expected = upstream(nil)
		assert.is_true(expected.count > 1000)
		assertSame(expected, sliced(4, nil))
	end)

	it("matches upstream for a single stat, including path power", function()
		local expected = upstream("CombinedDPS", 4)
		assert.is_true(expected.count > 1000)
		local merged = sliced(3, "CombinedDPS", 4)
		assertSame(expected, merged)
		local withPath = 0
		for _, entry in ipairs(merged.nodes) do
			if entry.pathPower and entry.distance > 1 then
				withPath = withPath + 1
			end
		end
		assert.is_true(withPath > 0)
	end)

	it("matches upstream when one engine takes the whole tree", function()
		local expected = upstream("Life", 3)
		assertSame(expected, NodePower.Merge({ NodePower.RunAll(build, { stat = "Life", maxDepth = 3 }) }))
	end)

	it("leaves the build as it was", function()
		local calcsTab, spec = build.calcsTab, build.spec
		local nodes, clusterMap = spec.nodes, spec.tree.clusterNodeMap
		calcsTab.powerStat = NodePower.FindStat("Mana")
		calcsTab.nodePowerMaxDepth = 7
		NodePower.RunSlice(build, NodePower.Plan(build, 8, "Life")[1], { stat = "Life", maxDepth = 2 })
		assert.are.equal(nodes, spec.nodes)
		assert.are.equal(clusterMap, spec.tree.clusterNodeMap)
		assert.are.equal("Mana", calcsTab.powerStat.stat)
		assert.are.equal(7, calcsTab.nodePowerMaxDepth)
		assert.is_nil(getmetatable(spec.nodes))
		-- also after a failure inside the run
		assert.has_error(function()
			NodePower.RunSlice(build, { -12345 }, { })
		end)
		assert.are.equal(nodes, spec.nodes)
		calcsTab.powerStat, calcsTab.nodePowerMaxDepth = nil, nil
	end)

	it("answers power requests as JSON, slice by slice", function()
		local plan = request({ cmd = "power.plan", slices = 3, stat = "Life" })
		assert.is_true(plan.ok, plan.error)
		assert.are.equal(3, #plan.slices)
		local results = { }
		for index, ids in ipairs(plan.slices) do
			local answer = request({ cmd = "power.run", ids = ids, stat = "Life", maxDepth = 2, cluster = index == 1 })
			assert.is_true(answer.ok, answer.error)
			results[index] = answer
		end
		local merged = NodePower.Merge(results)
		local expected = upstream("Life", 2)
		assert.are.equal(expected.count, #merged.nodes)
		for _, entry in ipairs(merged.nodes) do
			local want = expected.nodes[entry.id]
			assert.are.equal(want.distance, entry.distance)
			if want.singleStat then
				assert.is_true(math.abs(want.singleStat - entry.singleStat) < 1e-6)
			end
			assert.is_string(entry.name)
		end
	end)

	it("collects garbage on request", function()
		local answer = request({ cmd = "gc" })
		assert.is_true(answer.ok, answer.error)
		assert.is_true(answer.heapMB > 1)
	end)

	it("reports problems as an answer instead of raising", function()
		local unknown = request({ cmd = "nope" })
		assert.is_false(unknown.ok)
		assert.is_truthy(unknown.error:match("unknown cmd"))
		local badStat = request({ cmd = "power.plan", slices = 2, stat = "NoSuchStat" })
		assert.is_false(badStat.ok)
		assert.is_truthy(badStat.error:match("unknown power stat"))
		local badIds = request({ cmd = "power.run", ids = { -12345 } })
		assert.is_false(badIds.ok)
		assert.is_truthy(badIds.error:match("different builds"))
		local notJson = dkjson.decode(Engine.Handle("not json"))
		assert.is_false(notJson.ok)
		local badLoad = request({ cmd = "load", xml = "hello" })
		assert.is_false(badLoad.ok)
		-- the build is still there after the failed requests
		assert.is_true(request({ cmd = "summary" }).ok)
	end)
end)
