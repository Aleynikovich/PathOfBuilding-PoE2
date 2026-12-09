-- Fork feature: Ext/Engine. The tree a user interface draws and edits must be PoB's own tree: same nodes, same
-- paths, and an edit must do what a click in PoB's tree view does.
describe("Engine tree", function()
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

	local function set(list)
		local out = { }
		for _, value in ipairs(list) do
			out[value] = true
		end
		return out
	end

	-- An unallocated notable of the main tree that is `points` or more away
	local function farNotable(state, tree, points)
		local typeOf = { }
		for _, node in ipairs(tree.nodes) do
			typeOf[node.id] = node
		end
		for _, entry in ipairs(state.reach) do
			local node = typeOf[entry[1]]
			if entry[2] >= points and node.type == "Notable" and not node.ascendancy then
				return entry[1], entry[2]
			end
		end
		error("the fixture has no notable "..points.." points away")
	end

	before_each(function()
		Engine = LoadModule("Ext/Engine/Engine")
		ok({ cmd = "load", file = FIXTURE, name = "Engine fixture" })
	end)

	it("exports every drawn node with its position, text and state", function()
		local tree = ok({ cmd = "tree" })
		assert.are.equal(build.spec.treeVersion, tree.version)
		assert.is_true(#tree.nodes > 3000)
		assert.are.equal("ClassStart", build.spec.nodes[tree.classStart].type)

		local seen = { }
		for _, node in ipairs(tree.nodes) do
			local real = build.spec.nodes[node.id]
			assert.is_truthy(real, "node "..tostring(node.id).." is not in PoB's tree")
			assert.is_nil(seen[node.id])
			seen[node.id] = true
			assert.are.equal(real.dn, node.name)
			assert.are.equal(real.type, node.type)
			assert.are.equal(real.ascendancyName, node.ascendancy)
			-- Positions come rounded to a tenth of a tree unit
			assert.is_true(math.abs(real.x - node.x) < 0.06 and math.abs(real.y - node.y) < 0.06)
			assert.are.equal(#real.sd, #node.stats)
			assert.are_not.equal("OnlyImage", node.type)
		end
		-- Nothing PoB lets you hover is missing
		for id, real in pairs(build.spec.nodes) do
			if real.rsq and real.group and not real.isProxy and not real.group.isProxy and real.type ~= "OnlyImage" then
				assert.is_true(seen[id], "node "..tostring(id).." is missing")
			end
		end
	end)

	it("reports allocation, reach and points as PoB has them", function()
		local state = ok({ cmd = "tree.state" }).state
		local alloc = set(state.alloc)
		local reach = { }
		for _, entry in ipairs(state.reach) do
			reach[entry[1]] = entry
		end
		local allocated = 0
		for id, real in pairs(build.spec.allocNodes) do
			if real.group and not real.isProxy then
				assert.is_true(alloc[id], "allocated node "..tostring(id).." is missing")
				allocated = allocated + 1
			end
		end
		assert.are.equal(allocated, #state.alloc)
		assert.is_true(#state.reach > 1000)

		-- Following `via` from any node walks PoB's own path to the allocated tree
		local checked = 0
		for id, entry in pairs(reach) do
			local real = build.spec.nodes[id]
			assert.is_false(real.alloc)
			assert.are.equal(real.pathDist, entry[2])
			local at, steps = id, 0
			while at do
				steps = steps + 1
				assert.are.equal(real.path[steps].id, at)
				at = reach[at][3]
			end
			assert.are.equal(entry[2], steps)
			checked = checked + 1
			if checked >= 400 then
				break
			end
		end

		-- A passive taken in both weapon sets costs one point (buildMode:EstimatePlayerProgress)
		local used, ascendancyUsed, _, _, set1, set2 = build.spec:CountAllocNodes()
		assert.are.equal(used - math.min(set1, set2), state.points.used)
		assert.are.equal(ascendancyUsed, state.points.ascendancyUsed)
		assert.is_true(state.points.max >= 99)
		assert.are.equal("Witch", state.className)
		assert.are.equal("Infernalist", state.ascendancy)
		assert.is_false(state.canUndo)
		assert.is_false(state.canRedo)
	end)

	it("draws the connections PoB draws, each once", function()
		local tree = ok({ cmd = "tree" })
		local shown = { }
		for _, node in ipairs(tree.nodes) do
			shown[node.id] = node
		end
		local expected = { }
		for _, connector in ipairs(build.spec.tree.connectors) do
			local a, b = connector.nodeId1, connector.nodeId2
			if shown[a] and shown[b] then
				expected[math.min(a, b)..":"..math.max(a, b)] = connector.type
			end
		end
		local found, arcs = { }, 0
		for _, link in ipairs(tree.links) do
			local a, b = link[1], link[2]
			local key = math.min(a, b)..":"..math.max(a, b)
			assert.is_nil(found[key], "connection "..key.." is there twice")
			found[key] = true
			assert.is_truthy(expected[key], "connection "..key.." is not one PoB draws")
			-- An arc where PoB uses an orbit texture, a straight line where it uses the line texture
			assert.are.equal(expected[key] ~= "LineConnector", link[3] ~= nil, "shape of connection "..key)
			if link[3] then
				arcs = arcs + 1
				-- Both ends lie on the circle
				for _, id in ipairs({ a, b }) do
					local dx, dy = shown[id].x - link[3], shown[id].y - link[4]
					assert.is_true(math.abs(math.sqrt(dx * dx + dy * dy) - link[5]) < 1, "node "..id.." is off the arc of "..key)
				end
			end
		end
		for key in pairs(expected) do
			assert.is_true(found[key], "connection "..key.." is missing")
		end
		assert.is_true(arcs > 1000)
	end)

	it("names the artwork PoB draws each node and connection with", function()
		local tree = ok({ cmd = "tree" })
		local art = tree.art
		local shown = { }
		local withIcon, notables = 0, 0
		for _, node in ipairs(tree.nodes) do
			shown[node.id] = node
			local real = build.spec.nodes[node.id]
			if node.icon then
				withIcon = withIcon + 1
				assert.are.equal(real.icon, node.icon)
				assert.is_true(node.iconSize[1] > 0 and node.iconSize[2] > 0)
			end
			if node.type == "Notable" and not node.ascendancy then
				notables = notables + 1
				-- Its frame, as PoB picks it: allocated, on the path of the pointer, unallocated
				assert.are.equal(real.overlay.alloc, node.frame[1])
				assert.are.equal(3, #node.frame)
				assert.is_true(node.frameSize[1] > 0 and node.frameSize[2] > 0)
				assert.is_truthy(node.icon, "notable "..node.name.." has no icon")
			end
			assert.are.equal(real.size, node.size)
		end
		assert.is_true(notables > 200)
		assert.is_true(withIcon > #tree.nodes * 0.9)

		-- Every connection PoB draws has its three textures (normal, on the path, allocated) and its corners
		local joined = { }
		for _, connector in ipairs(art.connectors) do
			local a, b, _, names, quad, texture = unpack(connector)
			assert.is_truthy(shown[a] and shown[b], "a connector joins nodes that aren't drawn")
			assert.are.equal(3, #names)
			assert.are.equal(8, #texture)
			if type(quad[1]) == "table" then
				assert.are.equal(3, #quad)
				assert.are.equal(8, #quad[3])
			else
				assert.are.equal(8, #quad)
			end
			joined[math.min(a, b)..":"..math.max(a, b)] = true
		end
		for _, link in ipairs(tree.links) do
			assert.is_true(joined[math.min(link[1], link[2])..":"..math.max(link[1], link[2])], "a connection has no artwork")
		end

		-- What is drawn behind the nodes: the class art in the middle and the ascendancies around it
		assert.is_true(#tree.state.backdrop > 3)
		for _, sprite in ipairs(tree.state.backdrop) do
			assert.is_string(sprite[1])
			assert.are.equal(7, #sprite)
		end
		local alloc = set(tree.state.alloc)
		for _, entry in ipairs(tree.state.depends) do
			for _, id in ipairs(entry) do
				assert.is_true(alloc[id], "something hangs off a node that isn't allocated")
			end
		end
		for _, entry in ipairs(tree.state.jewels) do
			assert.is_true(alloc[entry[1]])
			assert.is_string(entry[2])
		end
	end)

	it("allocates a node with its whole path and recalculates the build", function()
		local tree = ok({ cmd = "tree" })
		local before = ok({ cmd = "summary" }).summary
		local id, points = farNotable(tree.state, tree, 3)

		local answer = ok({ cmd = "tree.alloc", id = id })
		assert.is_true(build.spec.nodes[id].alloc)
		assert.are.equal(before.allocatedNodes + points, answer.summary.allocatedNodes)
		assert.are.equal(tree.state.points.used + points, answer.state.points.used)
		assert.is_true(set(answer.state.alloc)[id])
		assert.is_true(answer.state.canUndo)
		-- The numbers are those of a build with these nodes
		assert.are.equal(build.calcsTab.mainOutput.Life, answer.summary.stats.Life)
		assert.is_false(build.buildFlag)

		assert.matches("already allocated", refused({ cmd = "tree.alloc", id = id }))
	end)

	it("undoes and redoes an edit", function()
		local tree = ok({ cmd = "tree" })
		local before = ok({ cmd = "summary" }).summary
		local id = farNotable(tree.state, tree, 2)
		local after = ok({ cmd = "tree.alloc", id = id }).summary

		local undone = ok({ cmd = "tree.undo" })
		assert.are.same(before, undone.summary)
		assert.are.same(tree.state.alloc, undone.state.alloc)
		assert.is_false(undone.state.canUndo)
		assert.is_true(undone.state.canRedo)
		assert.matches("nothing to undo", refused({ cmd = "tree.undo" }))

		local redone = ok({ cmd = "tree.redo" })
		assert.are.same(after, redone.summary)
		assert.is_true(build.spec.nodes[id].alloc)
		assert.matches("nothing to redo", refused({ cmd = "tree.redo" }))
	end)

	it("deallocates a node together with what hangs off it", function()
		local tree = ok({ cmd = "tree" })
		local id = farNotable(tree.state, tree, 3)
		-- The way to it ends at the node next to the allocated tree, which then holds the rest of the path
		local via = { }
		for _, entry in ipairs(tree.state.reach) do
			via[entry[1]] = entry[3]
		end
		local first = id
		while via[first] do
			first = via[first]
		end
		assert.are_not.equal(id, first)
		ok({ cmd = "tree.alloc", id = id })
		assert.is_true(build.spec.nodes[first].alloc)

		local answer = ok({ cmd = "tree.dealloc", id = first })
		assert.is_false(build.spec.nodes[first].alloc)
		assert.is_false(build.spec.nodes[id].alloc)
		assert.are.same(tree.state.alloc, answer.state.alloc)
		assert.matches("isn't allocated", refused({ cmd = "tree.dealloc", id = id }))
	end)

	it("turns attribute nodes on a new path into the chosen attribute", function()
		local tree = ok({ cmd = "tree" })
		local attributeNode
		for _, node in ipairs(tree.nodes) do
			if node.attribute and not build.spec.nodes[node.id].alloc and build.spec.nodes[node.id].pathDist == 1 then
				attributeNode = node.id
				break
			end
		end
		assert.is_truthy(attributeNode, "the fixture has no attribute node next to the tree")
		local before = ok({ cmd = "summary" }).summary
		local answer = ok({ cmd = "tree.alloc", id = attributeNode, attribute = "Dex" })
		assert.are.equal(before.stats.Dex + 5, answer.summary.stats.Dex)
		assert.are.equal(before.stats.Str, answer.summary.stats.Str)
		assert.are.equal("Dex", answer.state.attribute)
		assert.matches("'Str', 'Dex' or 'Int'", refused({ cmd = "tree.alloc", id = attributeNode, attribute = "Luck" }))
	end)

	it("refuses what PoB's tree view refuses, and says why", function()
		local tree = ok({ cmd = "tree" })
		assert.matches("no passive node", refused({ cmd = "tree.alloc", id = -5 }))
		assert.matches("can't be deallocated", refused({ cmd = "tree.dealloc", id = tree.classStart }))
		local foreign
		for _, node in ipairs(tree.nodes) do
			if node.ascendancy and node.ascendancy ~= tree.state.ascendancy and node.type == "Notable" then
				foreign = node.id
				break
			end
		end
		assert.is_truthy(refused({ cmd = "tree.alloc", id = foreign }))
		-- A refused edit changes nothing
		assert.are.same(tree.state.alloc, ok({ cmd = "tree.state" }).state.alloc)
		assert.is_false(ok({ cmd = "tree.state" }).state.canUndo)
	end)

	it("saves the build with its edits, as a file PoB loads again", function()
		local tree = ok({ cmd = "tree" })
		local id = farNotable(tree.state, tree, 2)
		local edited = ok({ cmd = "tree.alloc", id = id })

		local xml = ok({ cmd = "save" }).xml
		assert.matches("^<%?xml", xml)
		assert.matches("<PathOfBuilding2>", xml)

		local again = ok({ cmd = "load", xml = xml, name = "Saved" })
		assert.is_true(build.spec.nodes[id].alloc)
		assert.are.equal(edited.summary.allocatedNodes, again.summary.allocatedNodes)
		assert.are.same(edited.summary.stats, again.summary.stats)
		assert.are.same(edited.state.alloc, ok({ cmd = "tree.state" }).state.alloc)
	end)

	-- Which way a preview line says the stat PoB labels `label` moves: 1 or -1, nil when the line is about another
	-- stat. A line is PoB's colour, the signed change, the label, then maybe a percentage and the per point figures.
	local function direction(line, label)
		local sign, rest = line:match("^%^x%x%x%x%x%x%x([%+%-])[%d,%.]+ (.*)$")
		if rest and (rest == label or rest:find(label.." (", 1, true) == 1 or rest:find(label.." ^8", 1, true) == 1) then
			return sign == "+" and 1 or -1
		end
	end

	it("previews allocating a node and its path as PoB's tooltip does, without allocating", function()
		local tree = ok({ cmd = "tree" })
		local before = ok({ cmd = "summary" }).summary
		local typeOf = { }
		for _, node in ipairs(tree.nodes) do
			typeOf[node.id] = node
		end
		-- The first notable a few points away whose path changes a stat of the summary
		local id, points, preview, moves
		for _, entry in ipairs(tree.state.reach) do
			local node = typeOf[entry[1]]
			if entry[2] >= 3 and node.type == "Notable" and not node.ascendancy then
				local candidate = ok({ cmd = "tree.preview", id = entry[1] }).preview
				local found = { }
				for _, line in ipairs(candidate.path) do
					for stat in pairs(before.stats) do
						for _, display in ipairs(build.displayStats) do
							if display.stat == stat and display.label and direction(line, display.label) then
								found[stat] = direction(line, display.label)
							end
						end
					end
				end
				if next(found) then
					id, points, preview, moves = entry[1], entry[2], candidate, found
					break
				end
			end
		end
		assert.is_truthy(id, "no notable of the fixture changes a stat of the summary")
		assert.are.equal("allocate", preview.mode)
		assert.are.equal(points, preview.pathLength)
		assert.matches("Allocating this node will give you", preview.headers.node)
		assert.matches("all nodes leading to it", preview.headers.path)
		for _, line in ipairs(preview.path) do
			assert.are_not.equal(preview.headers.path, line)
			assert.matches("per point%]$", line)
		end

		-- Nothing changed
		assert.is_false(build.spec.nodes[id].alloc)
		assert.is_false(build.buildFlag)
		assert.are.same(tree.state, ok({ cmd = "tree.state" }).state)
		assert.are.same(before, ok({ cmd = "summary" }).summary)

		-- PoB, allocating the same path, moves those stats the way the preview said
		local after = ok({ cmd = "tree.alloc", id = id }).summary
		for stat, sign in pairs(moves) do
			local change = after.stats[stat] - before.stats[stat]
			assert.is_true(change * sign > 0, stat.." moved by "..change..", the preview said "..sign)
		end
		assert.are.same(before, ok({ cmd = "tree.undo" }).summary)

		-- Next to the tree, the path is the node alone and PoB shows no second block
		for _, entry in ipairs(tree.state.reach) do
			if entry[2] == 1 and typeOf[entry[1]].type == "Notable" then
				local near = ok({ cmd = "tree.preview", id = entry[1] }).preview
				assert.are.equal(1, near.pathLength)
				assert.are.same({ }, near.path)
				break
			end
		end
	end)

	it("previews deallocating an allocated node with what hangs off it, and refuses what has no tooltip", function()
		local tree = ok({ cmd = "tree" })
		local before = ok({ cmd = "summary" }).summary
		local entry
		for _, depends in ipairs(tree.state.depends) do
			local kind = build.spec.nodes[depends[1]].type
			if kind ~= "ClassStart" and kind ~= "AscendClassStart" then
				entry = depends
				break
			end
		end
		assert.is_truthy(entry, "the fixture has no allocated node that others hang from")
		local preview = ok({ cmd = "tree.preview", id = entry[1] }).preview
		assert.are.equal("deallocate", preview.mode)
		assert.matches("Unallocating this node will give you", preview.headers.node)
		assert.matches("all nodes depending on it", preview.headers.path)
		assert.are.equal(#entry, preview.pathLength)
		assert.is_true(#preview.node + #preview.path > 0)
		assert.is_true(build.spec.nodes[entry[1]].alloc)
		assert.are.same(tree.state, ok({ cmd = "tree.state" }).state)
		assert.are.same(before, ok({ cmd = "summary" }).summary)

		assert.matches("no passive node", refused({ cmd = "tree.preview", id = -5 }))
		assert.matches("no tooltip", refused({ cmd = "tree.preview", id = tree.classStart }))
		if tree.state.locked[1] then
			assert.matches("only appears once", refused({ cmd = "tree.preview", id = tree.state.locked[1] }))
		end
	end)

	it("lists the stats node power can rank by", function()
		local stats = ok({ cmd = "power.stats" }).stats
		assert.is_true(#stats > 20)
		local names = { }
		for _, entry in ipairs(stats) do
			assert.is_string(entry.label)
			names[entry.stat] = true
			-- Each is a stat power.plan accepts
			assert.is_truthy(Engine.NodePower.FindStat(entry.stat))
		end
		assert.is_true(names.Life and names.CombinedDPS and names.TotalEHP)
	end)
end)
