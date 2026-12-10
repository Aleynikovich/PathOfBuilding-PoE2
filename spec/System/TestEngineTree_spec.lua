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

	local function distance(ax, ay, bx, by)
		return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2)
	end

	-- How far the build's ascendancy is moved: from its disc on the ring of PoB's tree data to the class art in the
	-- middle. Nothing for a build without one.
	local function shift()
		local tree = build.spec.tree
		local class = tree.classes[build.spec.curClassId]
		local ascendClass = class.classes[build.spec.curAscendClassId]
		if build.spec.curAscendClassId == 0 then
			return 0, 0
		end
		return (class.background.x - ascendClass.background.x) * tree.scaleImage, (class.background.y - ascendClass.background.y) * tree.scaleImage
	end

	-- The fixture's XML with another ascendancy of its class ("None" for none), and without the nodes of its own
	-- ascendancy, as a build of that ascendancy would be saved
	local function variant(name)
		local file = io.open(FIXTURE, "r")
		local xml = file:read("*a")
		file:close()
		local class = build.spec.tree.classes[build.spec.curClassId]
		local ascendClassId, internalId = 0, ""
		for id, ascendClass in pairs(class.classes) do
			if id ~= 0 and ascendClass.id == name then
				ascendClassId, internalId = id, ascendClass.internalId
			end
		end
		assert.is_true(name == "None" or ascendClassId > 0, "the class has no ascendancy "..name)
		local own = { }
		for id, node in pairs(build.spec.allocNodes) do
			if node.ascendancyName then
				own[tostring(id)] = true
			end
		end
		xml = xml:gsub('%f[%w]ascendClassName="[^"]*"', 'ascendClassName="'..name..'"')
		xml = xml:gsub('%f[%w]ascendClassId="[^"]*"', 'ascendClassId="'..ascendClassId..'"')
		xml = xml:gsub('%f[%w]ascendancyInternalId="[^"]*"', 'ascendancyInternalId="'..internalId..'"')
		xml = xml:gsub('(<Spec [^>]-%f[%w]nodes=")([^"]*)"', function(start, list)
			local kept = { }
			for id in list:gmatch("[^,]+") do
				if not own[id] then
					table.insert(kept, id)
				end
			end
			return start..table.concat(kept, ",")..'"'
		end)
		return xml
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
		local own = set(tree.state.ownAscendancies)
		assert.are.same({ "Infernalist" }, tree.state.ownAscendancies)
		local dx, dy = shift()
		for _, node in ipairs(tree.nodes) do
			local real = build.spec.nodes[node.id]
			assert.is_truthy(real, "node "..tostring(node.id).." is not in PoB's tree")
			assert.is_nil(seen[node.id])
			seen[node.id] = true
			assert.are.equal(real.dn, node.name)
			assert.are.equal(real.type, node.type)
			assert.are.equal(real.ascendancyName, node.ascendancy)
			-- Positions come rounded to a tenth of a tree unit; the build's ascendancy is moved to the middle
			local x, y = real.x, real.y
			if own[real.ascendancyName] then
				x, y = x + dx, y + dy
			end
			assert.is_true(math.abs(x - node.x) < 0.06 and math.abs(y - node.y) < 0.06, "node "..tostring(node.id).." is not where PoB has it")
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

	-- Of two equally short paths PoB takes the one through the neighbour it tries first, in the order pairs() visits
	-- the tree's nodes. Every engine of a pool must take the same.
	it("visits the tree's nodes in the order of its data file, whatever LuaJIT's string hashes are", function()
		local function order(nodes)
			local ids = { }
			for id in pairs(nodes) do
				table.insert(ids, id)
			end
			return ids
		end
		local tree = build.spec.tree
		assert.is_true(tree.steadyNodes)
		assert.are.equal(main.tree[build.spec.treeVersion], tree)
		local file = io.open("TreeData/"..build.spec.treeVersion.."/tree.lua", "r")
		local text = file:read("*a")
		file:close()
		assert.are.same(order(loadstring(text)().nodes), order(tree.nodes))

		-- Why it needs doing: setting a missing key to nil makes room for the key where its hash points. Where that
		-- place holds a node that isn't at its own, the node moves (for about one key in eight). LuaJIT seeds the
		-- hashes of strings at random in every process, so upstream's `self.nodes.root = nil` moves a node in some
		-- engines and not in others. Numbers have no seed: a number that moves a node here moves it in every process,
		-- so the spec shows the problem every time, whatever this process's seed is.
		local parts = { "return { nodes = {" }
		for _, id in ipairs(order(tree.nodes)) do
			table.insert(parts, "["..id.."] = { },")
		end
		table.insert(parts, "} }")
		local source = table.concat(parts, "\n")
		local chunk = loadstring(source)
		local plain = order(chunk().nodes)
		local function moves(key)
			local data = chunk()
			data.nodes[key] = nil
			local ids = order(data.nodes)
			for index, id in ipairs(plain) do
				if ids[index] ~= id then
					return true
				end
			end
			return false
		end
		local function firstMoving(keyOf)
			for try = 1, 3000 do
				if moves(keyOf(try)) then
					return keyOf(try)
				end
			end
		end
		-- Halves, which are never node ids
		local number = firstMoving(function(try)
			return try + 0.5
		end)
		assert.is_truthy(number, "no number key moved a node")
		-- And a string key like upstream's, when one moves a node with this process's seed. All of 300 seeds tried had
		-- one, but some only after 1400 keys and nothing promises it, so without one only the number is checked below.
		local name = firstMoving(function(try)
			return string.char(97 + try % 26, 97 + math.floor(try / 26) % 26, 97 + math.floor(try / 676) % 26)..try
		end)
		-- Loaded the way the engine loads trees, the same keys move nothing
		for _, key in ipairs({ number, name }) do
			local data, guarded = Engine.Tree.LoadGuarded(function()
				local loaded = loadstring(source)()
				loaded.nodes[key] = nil
				return loaded
			end)
			assert.are.equal(1, guarded)
			assert.are.same(plain, order(data.nodes))
			assert.is_nil(getmetatable(data.nodes))
		end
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

		-- What is drawn behind the nodes: the art of the build's ascendancy in the middle with its frame. The other
		-- ascendancies are hidden, so their discs around the tree aren't there.
		assert.are.equal(3, #tree.state.backdrop)
		assert.are.equal("ClassesInfernalist", tree.state.backdrop[1][1])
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

	-- Half the size of the class or ascendancy art in the middle of the tree
	local function artRadius()
		local background = build.spec.tree.classes[build.spec.curClassId].background
		assert.are.equal(0, background.x)
		assert.are.equal(0, background.y)
		return background.width
	end

	-- The nodes of the export by id, and those of the given ascendancies
	local function nodesOf(tree, ascendancies)
		local byId, list = { }, { }
		for _, node in ipairs(tree.nodes) do
			byId[node.id] = node
			if node.ascendancy and ascendancies[node.ascendancy] then
				table.insert(list, node)
			end
		end
		return byId, list
	end

	-- The build's ascendancy sits inside the art in the middle, its start just inside the class start, and nothing
	-- else of the tree but the class starts is that close to the middle
	local function assertInTheMiddle(tree)
		local own = set(tree.state.ownAscendancies)
		local byId, list = nodesOf(tree, own)
		assert.is_true(#list > 5, "the build's ascendancy has hardly any nodes")
		local classStart = byId[tree.classStart]
		local start, farthest = nil, 0
		for _, node in ipairs(list) do
			farthest = math.max(farthest, distance(node.x, node.y, 0, 0))
			if node.type == "AscendClassStart" then
				start = node
			end
		end
		assert.is_true(farthest < artRadius(), "an ascendancy node is outside the art in the middle: "..farthest)
		assert.is_truthy(start, "the ascendancy has no start node")
		assert.is_true(distance(start.x, start.y, 0, 0) < distance(classStart.x, classStart.y, 0, 0))
		assert.is_true(distance(start.x, start.y, classStart.x, classStart.y) < 200, "the ascendancy doesn't start at the class start")
		for _, node in ipairs(tree.nodes) do
			if not own[node.ascendancy] and node.type ~= "ClassStart" then
				assert.is_true(distance(node.x, node.y, 0, 0) > farthest, tostring(node.name).." is in the middle with the ascendancy")
			end
		end
		return list
	end

	-- PoB's own picture of a connection of the given ascendancies, moved by dx, dy, is the exported one: every
	-- corner of its quads lies where it lies in PoB's tree from both its nodes. The others aren't moved at all.
	-- Answers with the number of connectors that moved.
	local function assertConnectorsMoved(tree, own, dx, dy)
		local byId = nodesOf(tree, { })
		local pobs = { }
		for _, real in ipairs(build.spec.tree.connectors) do
			local key = real.nodeId1..":"..real.nodeId2
			pobs[key] = pobs[key] or { }
			table.insert(pobs[key], real)
		end
		local moved = 0
		for _, connector in ipairs(tree.art.connectors) do
			local a, b, ascendancy, _, quad = unpack(connector)
			local quads = type(quad[1]) == "table" and quad or { quad, quad, quad }
			local sx, sy = 0, 0
			if ascendancy and own[ascendancy] then
				moved = moved + 1
				sx, sy = dx, dy
			end
			-- An arc of more than a quarter circle has two connectors with the same nodes: one of them fits
			local found = false
			for _, real in ipairs(pobs[a..":"..b] or { }) do
				local same = true
				for index, state in ipairs({ "Normal", "Intermediate", "Active" }) do
					for corner = 1, 8, 2 do
						for _, id in ipairs({ a, b }) do
							local node, realNode = byId[id], build.spec.nodes[id]
							same = same and math.abs((quads[index][corner] - node.x) - (real.vert[state][corner] - realNode.x)) < 0.11
								and math.abs((quads[index][corner + 1] - node.y) - (real.vert[state][corner + 1] - realNode.y)) < 0.11
						end
						same = same and math.abs(real.vert[state][corner] + sx - quads[index][corner]) < 0.06
							and math.abs(real.vert[state][corner + 1] + sy - quads[index][corner + 1]) < 0.06
					end
				end
				found = found or same
			end
			assert.is_true(found, "connector "..a..":"..b.." didn't move with its nodes")
		end
		return moved
	end

	it("puts the build's ascendancy in the circle in the middle, beside the class start", function()
		local tree = ok({ cmd = "tree" })
		local state = tree.state
		assert.are.same({ "Infernalist" }, state.ownAscendancies)
		local list = assertInTheMiddle(tree)

		-- As in the game, the other ascendancies aren't shown once the build has one, and theirs is no disc
		local hidden = set(state.hiddenAscendancies)
		for name, entry in pairs(build.spec.tree.ascendNameMap) do
			if entry.ascendClass.id then
				assert.are.equal(name ~= "Infernalist", hidden[name] == true, name)
			end
		end
		assert.are.equal(3, #state.backdrop)
		assert.are.same({ "ClassesInfernalist", 0, 0 }, { unpack(state.backdrop[1], 1, 3) })

		-- Its connections moved with it: arcs still go through both ends
		local own = { Infernalist = true }
		local byId = nodesOf(tree, own)
		local arcs = 0
		for _, link in ipairs(tree.links) do
			if own[byId[link[1]].ascendancy] and link[3] then
				arcs = arcs + 1
				assert.is_true(math.abs(distance(byId[link[1]].x, byId[link[1]].y, link[3], link[4]) - link[5]) < 1)
				assert.is_true(math.abs(distance(byId[link[2]].x, byId[link[2]].y, link[3], link[4]) - link[5]) < 1)
			end
		end
		assert.is_true(arcs > 5)
		local dx, dy = shift()
		assert.is_true(assertConnectorsMoved(tree, own, dx, dy) >= #list - 1)

		-- Only the export moves: PoB's tree, which jewel radii and paths are worked out from, keeps its ring
		for _, node in ipairs(list) do
			assert.is_true(distance(build.spec.nodes[node.id].x, build.spec.nodes[node.id].y, 0, 0) > 10000)
		end
	end)

	it("puts every ascendancy of every class in the middle when it is the build's", function()
		local tree = build.spec.tree
		local checked = 0
		for classId, class in pairs(tree.classes) do
			for ascendClassId, ascendClass in pairs(class.classes) do
				if ascendClassId ~= 0 then
					build.spec:SelectClass(classId)
					build.spec:SelectAscendClass(ascendClassId)
					local export = Engine.Tree.Export(build)
					local own = set(export.state.ownAscendancies)
					assert.is_true(own[ascendClass.id], ascendClass.id.." isn't moved")
					assert.are.equal(ascendClass.replace and 2 or 1, #export.state.ownAscendancies)
					assertInTheMiddle(export)
					checked = checked + 1
				end
			end
		end
		assert.is_true(checked >= 20)
	end)

	it("keeps PoB's positions and the ring of ascendancies for a build without an ascendancy", function()
		ok({ cmd = "load", xml = variant("None"), name = "No ascendancy" })
		assert.are.equal(0, build.spec.curAscendClassId)
		local tree = ok({ cmd = "tree" })
		local state = tree.state
		assert.are.same({ }, state.ownAscendancies)
		for _, node in ipairs(tree.nodes) do
			local real = build.spec.nodes[node.id]
			assert.is_true(math.abs(real.x - node.x) < 0.06 and math.abs(real.y - node.y) < 0.06, "node "..tostring(node.id).." moved")
		end
		assertConnectorsMoved(tree, { }, 0, 0)

		-- The class art in the middle, then the discs PassiveTreeView:Draw draws, at their places on the ring
		local class = build.spec.tree.classes[build.spec.curClassId]
		assert.are.same({ class.background.image, 0, 0 }, { unpack(state.backdrop[1], 1, 3) })
		local discs, hidden = { }, { }
		for name, entry in pairs(build.spec.tree.ascendNameMap) do
			local ascendancy = entry.ascendClass
			local drawn = not (ascendancy.replaceBy and ascendancy.replaceBy == build.spec.curAscendClassBaseName)
				and not (ascendancy.replace and name ~= build.spec.curAscendClassBaseName)
			if not drawn then
				hidden[name] = true
			elseif ascendancy.background then
				discs[ascendancy.background.image] = ascendancy.background
			end
		end
		assert.is_truthy(next(discs))
		assert.are.same(hidden, set(state.hiddenAscendancies))
		local count = 0
		for index = 4, #state.backdrop do
			local sprite = state.backdrop[index]
			local background = discs[sprite[1]]
			assert.is_truthy(background, sprite[1].." isn't a disc PoB draws")
			assert.is_true(math.abs(background.x * build.spec.tree.scaleImage - sprite[2]) < 0.06 and math.abs(background.y * build.spec.tree.scaleImage - sprite[3]) < 0.06)
			assert.are.equal(0.5, sprite[7])
			count = count + 1
		end
		local expected = 0
		for _ in pairs(discs) do
			expected = expected + 1
		end
		assert.are.equal(expected, count)
	end)

	it("shows an Abyssal Lich build its own Lich nodes, in the middle, and lets it take them", function()
		ok({ cmd = "load", xml = variant("Abyssal Lich"), name = "Abyssal Lich" })
		assert.are.equal("Abyssal Lich", build.spec.curAscendClassBaseName)
		local tree = ok({ cmd = "tree" })
		local state = tree.state
		-- Abyssal Lich uses Lich's nodes, which keep the name "Lich"
		assert.are.same({ "Abyssal Lich", "Lich" }, state.ownAscendancies)
		local hidden = set(state.hiddenAscendancies)
		assert.is_nil(hidden.Lich)
		assert.is_nil(hidden["Abyssal Lich"])
		assert.is_true(hidden.Infernalist)
		assert.are.same({ "ClassesAbyssal Lich", 0, 0 }, { unpack(state.backdrop[1], 1, 3) })
		assert.are.equal(3, #state.backdrop)
		local list = assertInTheMiddle(tree)
		for _, node in ipairs(list) do
			assert.are.equal("Lich", node.ascendancy)
		end
		local dx, dy = shift()
		assert.is_true(assertConnectorsMoved(tree, set(state.ownAscendancies), dx, dy) > 5)

		-- Its nodes can be taken, as in PoB
		local byId = nodesOf(tree, { })
		local id, points
		for _, entry in ipairs(state.reach) do
			if byId[entry[1]].ascendancy == "Lich" and byId[entry[1]].type == "Notable" then
				id, points = entry[1], entry[2]
				break
			end
		end
		assert.is_truthy(id, "no Lich notable can be reached")
		local answer = ok({ cmd = "tree.alloc", id = id })
		assert.is_true(build.spec.nodes[id].alloc)
		assert.are.equal(state.points.ascendancyUsed + points, answer.state.points.ascendancyUsed)
		assert.are.same(state.ownAscendancies, answer.state.ownAscendancies)
	end)

	it("edits and previews ascendancy nodes and answers with the state of the moved tree", function()
		local tree = ok({ cmd = "tree" })
		local byId = nodesOf(tree, { })
		local id, points
		for _, entry in ipairs(tree.state.reach) do
			if byId[entry[1]].ascendancy == "Infernalist" and byId[entry[1]].type == "Notable" and entry[2] >= 2 then
				id, points = entry[1], entry[2]
				break
			end
		end
		assert.is_truthy(id, "no Infernalist notable two points away")

		local preview = ok({ cmd = "tree.preview", id = id }).preview
		assert.are.equal("allocate", preview.mode)
		assert.are.equal(points, preview.pathLength)

		local allocated = ok({ cmd = "tree.alloc", id = id }).state
		assert.is_true(set(allocated.alloc)[id])
		assert.are.equal(tree.state.points.ascendancyUsed + points, allocated.points.ascendancyUsed)
		assert.are.same(tree.state.ownAscendancies, allocated.ownAscendancies)
		assert.are.same(tree.state.backdrop, allocated.backdrop)
		assert.are.same(tree.state.hiddenAscendancies, allocated.hiddenAscendancies)
		-- The tree is where it was
		local again = ok({ cmd = "tree" })
		assert.are.same(tree.nodes, again.nodes)
		assert.are.same(tree.links, again.links)
		assert.are.same(tree.art.connectors, again.art.connectors)

		local deallocated = ok({ cmd = "tree.dealloc", id = id }).state
		assert.is_false(build.spec.nodes[id].alloc)
		assert.is_nil(set(deallocated.alloc)[id])
		assert.are.equal(allocated.points.ascendancyUsed - 1, deallocated.points.ascendancyUsed)
		assert.are.same(tree.state.ownAscendancies, deallocated.ownAscendancies)

		local undone = ok({ cmd = "tree.undo" }).state
		assert.is_true(build.spec.nodes[id].alloc)
		assert.are.same(allocated.alloc, undone.alloc)
		assert.are.equal("deallocate", ok({ cmd = "tree.preview", id = id }).preview.mode)
		local redone = ok({ cmd = "tree.redo" }).state
		assert.is_false(build.spec.nodes[id].alloc)
		assert.are.same(deallocated.alloc, redone.alloc)
		assert.are.same(tree.state.backdrop, redone.backdrop)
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
