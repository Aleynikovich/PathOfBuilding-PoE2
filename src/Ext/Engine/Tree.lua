-- Path of Building (fork)
--
-- Module: Engine / Tree
-- The passive tree of the loaded build as plain data for a user interface: where every node is, what it does,
-- how the nodes connect, which are allocated and how to reach the others. Also the edits a tree view makes:
-- allocate, deallocate, undo and redo; and what an allocation would change, as PoB's node tooltip tells it.
--
-- Positions, paths and allocation rules are upstream's (PassiveTree, PassiveSpec); nothing is worked out twice
-- except the shape of the connecting lines, which upstream only has as textured quads (PassiveTree:BuildConnector).
--
-- The artwork is described the way PassiveTreeView:Draw uses it, so that a view can draw the same picture: which
-- image goes where, at what size, in which of its states. Sizes are half widths and half heights in tree units,
-- as in PassiveTreeView:DrawAsset. They are only right when the image handles know the size of their files, which
-- Ext/Engine/Boot sees to; under PoB's plain HeadlessWrapper every image counts as 1 by 1 pixel.
--
local m_abs = math.abs
local m_atan2 = math.atan2
local m_pi = math.pi
local m_floor = math.floor
local m_max = math.max
local m_sqrt = math.sqrt
local t_insert = table.insert
local t_sort = table.sort

local Tree = { }

-- The order of PassiveSpec:SwitchAttributeNode
Tree.ATTRIBUTES = { Str = 1, Dex = 2, Int = 3 }

local function round(value)
	return m_floor(value * 10 + 0.5) / 10
end

local function jsonArray(list)
	return setmetatable(list, { __jsontype = "array" })
end

-- Where the build's ascendancy is drawn. PoB's tree data has every ascendancy on a ring outside the tree, each on a
-- disc of its art (Export/Scripts/passivetree.lua moves them there); the game shows the chosen one inside the circle
-- in the middle, where PoB already draws its art. Moving its nodes by the distance between the two discs puts them
-- there, each start node just inside the class start. Only what a view gets moves: upstream's tree keeps its
-- positions, which jewel radii and paths are worked out from.
-- ascendancyName -> { dx, dy }; empty for a build without an ascendancy
local function ascendancyShifts(spec)
	local tree = spec.tree
	local class = tree.classes[spec.curClassId]
	local ascendClass = class and spec.curAscendClassId ~= 0 and class.classes[spec.curAscendClassId]
	local shifts = { }
	if ascendClass and ascendClass.id and ascendClass.background and class.background then
		local scale = tree.scaleImage
		local shift = { (class.background.x - ascendClass.background.x) * scale, (class.background.y - ascendClass.background.y) * scale }
		shifts[ascendClass.id] = shift
		-- One that takes another's place (Abyssal Lich for Lich) uses that one's nodes, which keep its name
		if ascendClass.replace then
			shifts[ascendClass.replace] = shift
		end
	end
	return shifts
end

local function shiftOf(shifts, ascendancyName)
	local shift = ascendancyName and shifts[ascendancyName]
	if shift then
		return shift[1], shift[2]
	end
	return 0, 0
end

-- Nodes a tree view shows: the ones upstream's view lets the cursor hover, plus the class and ascendancy starts
local function shown(node)
	return node.group and node.x and node.y and not node.isProxy and not node.group.isProxy and node.type ~= "OnlyImage"
end

-- Some nodes only appear once other nodes are allocated (PassiveTreeView:checkUnlockConstraints)
local function locked(spec, node)
	if node.unlockConstraint then
		for _, id in ipairs(node.unlockConstraint.nodes) do
			local needed = spec.nodes[id]
			if needed and not needed.alloc then
				return true
			end
		end
	end
	return false
end

local function isGlobal(node)
	return node.type == "Keystone" or node.type == "Socket" or node.containJewelSocket
end

-- The node with this id, or an error a person can read
local function findNode(spec, id)
	local node = spec.nodes[tonumber(id) or id]
	if not node then
		error("there is no passive node "..tostring(id).." in this tree", 0)
	end
	return node
end

-- Recalculates the build after an edit, the way PoB does on its next frame
local function rebuild(build)
	build.buildFlag = true
	runCallback("OnFrame")
end

-- Every connection between two shown nodes, once: { idA, idB } for a straight line, { idA, idB, cx, cy, r } for
-- the shorter arc between them on the circle around (cx, cy). Same rules as PassiveTree:BuildConnector.
local function links(spec, shifts)
	local tree = spec.tree
	local list, seen = { }, { }
	local ids = { }
	for id in pairs(tree.nodes) do
		t_insert(ids, id)
	end
	t_sort(ids, function(a, b)
		return tostring(a) < tostring(b)
	end)
	for _, id in ipairs(ids) do
		local node = tree.nodes[id]
		for _, connection in ipairs(node.connections or { }) do
			local other = tree.nodes[connection.id]
			local key = other and (node.id < other.id and node.id..":"..other.id or other.id..":"..node.id)
			if other and other ~= node and not seen[key] and shown(node) and shown(other)
				and node.ascendancyName == other.ascendancyName and not node.classesStart and not other.classesStart then
				seen[key] = true
				local link = { node.id, other.id }
				local sx, sy = shiftOf(shifts, node.ascendancyName)
				local orbit = connection.orbit or 0
				if orbit ~= 0 and tree.orbitRadii[m_abs(orbit) + 1] then
					local r = tree.orbitRadii[m_abs(orbit) + 1] * tree.scaleImage
					local dx, dy = other.x - node.x, other.y - node.y
					local dist = m_sqrt(dx * dx + dy * dy)
					if dist > 0 and dist < r * 2 then
						local perp = m_sqrt(r * r - dist * dist / 4) * (orbit > 0 and 1 or -1)
						link[3] = round(node.x + sx + dx / 2 + perp * (dy / dist))
						link[4] = round(node.y + sy + dy / 2 - perp * (dx / dist))
						link[5] = round(r)
					end
				elseif orbit == 0 and node.g == other.g and node.o == other.o and node.o > 0 then
					link[3] = round(node.group.x * tree.scaleImage + sx)
					link[4] = round(node.group.y * tree.scaleImage + sy)
					link[5] = round(tree.orbitRadii[node.o + 1] * tree.scaleImage)
				end
				t_insert(list, jsonArray(link))
			end
		end
	end
	return jsonArray(list)
end

-- Artwork ----------------------------------------------------------------------------------------------------------

local STATES = { "Normal", "Intermediate", "Active" }

local function findAsset(tree, name)
	return name and (tree.ddsMap[name] or tree.assets[name] or tree.spriteMap[name]) or nil
end

-- The name again when the tree has an image called that, or nil
local function assetName(tree, name)
	return findAsset(tree, name) and name or nil
end

-- Half width and half height of an image drawn at `size` (a targetSize entry) or, without one, at its own size
local function halfSize(tree, name, size)
	if size and size.width then
		return jsonArray({ size.width, size.height })
	end
	local asset = findAsset(tree, name)
	return asset and jsonArray({ asset.width * tree.scaleImage, asset.height * tree.scaleImage }) or nil
end

-- Every image of the tree: name -> { file, layer, u0, v0, u1, v1 }. `file` is an index into `files`, the files in
-- TreeData/<version>/. `layer` is the layer of a texture array, counted from 1, or 0 for a plain image.
-- The texture coordinates are only there when the image is a part of its layer.
-- Node icons exist twice, in "skills_..." and in "skills-disabled_...", with the same layers; they are listed under
-- the first.
local function images(tree)
	local files, fileIndex, assets = { }, { }, { }
	local function add(name, asset)
		local fileName = type(name) == "string" and type(asset) == "table" and asset.handle and asset.handle.fileName
		if not fileName then
			return
		end
		fileName = fileName:match("([^/\\]+)$"):gsub("^skills%-disabled_", "skills_")
		if not fileIndex[fileName] then
			t_insert(files, fileName)
			fileIndex[fileName] = #files
		end
		local entry = { fileIndex[fileName], 0 }
		if type(asset[2]) == "number" then
			entry[2] = asset[5] or 1
			entry[3], entry[4], entry[5], entry[6] = asset[1], asset[2], asset[3], asset[4]
		elseif type(asset[1]) == "number" then
			entry[2] = asset[1]
		end
		assets[name] = jsonArray(entry)
	end
	for name, asset in pairs(tree.spriteMap) do
		add(name, asset)
	end
	for name, asset in pairs(tree.assets) do
		add(name, asset)
	end
	for name, asset in pairs(tree.ddsMap) do
		add(name, asset)
	end
	return jsonArray(files), assets
end

-- The corners of a quad, x1, y1 ... x4, y4, moved by sx, sy
local function roundAll(list, sx, sy)
	local out = { }
	for index = 1, 8 do
		out[index] = round(list[index] + (index % 2 == 1 and sx or sy))
	end
	return jsonArray(out)
end

-- What doesn't change with allocation: group backgrounds, the faint images in the middle of groups, and the
-- connecting lines as the quads PassiveTree:BuildConnector made.
--   groups     = { { x, y, image, halfWidth, halfHeight, isHalf }, ... }   isHalf: the image is the top half; the
--                bottom half is the same image upside down
--   decor      = { { x, y, image, halfWidth, halfHeight, nodeId }, ... }   drawn at 15% opacity
--   connectors = { { idA, idB, ascendancy, images, quads, texture }, ... } images and quads per state in the order
--                Normal, Intermediate, Active; one quad when all three are the same. A quad is x1, y1 ... x4, y4;
--                texture is its s1, t1 ... s4, t4.
-- What belongs to the build's ascendancy is moved to the middle with its nodes (ascendancyShifts).
local function artwork(spec, shifts)
	local tree = spec.tree
	local scale = tree.scaleImage
	local groups, decor, connectors = { }, { }, { }

	for _, group in pairs(tree.groups) do
		local background = not group.isProxy and group.background
		local asset = background and findAsset(tree, background.image)
		if asset then
			local x, y = group.x * scale, group.y * scale
			if background.offsetX and background.offsetY then
				x, y = group.x + background.offsetX, group.y + background.offsetY
			end
			local sx, sy = shiftOf(shifts, group.ascendancyName)
			x, y = x + sx, y + sy
			t_insert(groups, jsonArray({ round(x), round(y), background.image, asset.width * scale, asset.height * scale, background.isHalfImage ~= nil }))
		end
	end
	t_sort(groups, function(a, b)
		if a[1] ~= b[1] then
			return a[1] < b[1]
		end
		return a[2] < b[2]
	end)

	for id, node in pairs(spec.nodes) do
		if node.type == "OnlyImage" and node.x and node.y and findAsset(tree, node.activeEffectImage) then
			local size = halfSize(tree, node.activeEffectImage, node.targetSize)
			local sx, sy = shiftOf(shifts, node.ascendancyName)
			t_insert(decor, jsonArray({ round(node.x + sx), round(node.y + sy), node.activeEffectImage, size[1], size[2], id }))
		end
	end
	t_sort(decor, function(a, b)
		return tostring(a[6]) < tostring(b[6])
	end)

	for _, connector in ipairs(tree.connectors) do
		local names, quads, same = { }, { }, true
		local sx, sy = shiftOf(shifts, connector.ascendancyName)
		for index, state in ipairs(STATES) do
			names[index] = assetName(tree, connector.assetNames[state]) or false
			quads[index] = roundAll(connector.vert[state], sx, sy)
			same = same and connector.vert[state] == connector.vert.Normal
		end
		local texture = { }
		for index = 1, 8 do
			texture[index] = connector.c[index + 8]
		end
		t_insert(connectors, jsonArray({
			connector.nodeId1, connector.nodeId2, connector.ascendancyName or false,
			jsonArray(names), same and quads[1] or jsonArray(quads), jsonArray(texture),
		}))
	end
	-- Two nodes can have two connectors: an arc of more than a quarter circle comes in two halves
	local function corner(connector, index)
		local quad = connector[5]
		return type(quad[1]) == "table" and quad[1][index] or quad[index]
	end
	t_sort(connectors, function(a, b)
		if a[1] ~= b[1] then
			return tostring(a[1]) < tostring(b[1])
		end
		if a[2] ~= b[2] then
			return tostring(a[2]) < tostring(b[2])
		end
		for index = 3, 8 do
			if corner(a, index) ~= corner(b, index) then
				return corner(a, index) < corner(b, index)
			end
		end
		return false
	end)

	local files, assets = images(tree)
	return { files = files, images = assets, groups = jsonArray(groups), decor = jsonArray(decor), connectors = jsonArray(connectors) }
end

-- The images of one node, for PassiveTreeView:Draw's three states of a node:
--   icon, iconSize       the picture in the middle
--   frame, frameSize     { allocated, on the path being hovered, unallocated }; a jewel socket is only its frame
--   effect, effectSize   the large pattern behind notables and keystones, faint until the node is allocated
--   size                 the radius within which the cursor is on the node
local function nodeArt(tree, node, entry)
	local target = node.targetSize or { }
	if node.type == "AscendClassStart" then
		local name = "AscendancyMiddle"
		if node.ascendancyName and tree.secondaryAscendNameMap and tree.secondaryAscendNameMap[node.ascendancyName] then
			name = "Azmeri"..name
		end
		if findAsset(tree, name) then
			entry.frame = jsonArray({ name, name, name })
			entry.frameSize = halfSize(tree, name, target.overlay)
		end
	elseif node.type ~= "ClassStart" then
		local overlay = node.overlay
		if overlay and findAsset(tree, overlay.alloc) then
			entry.frame = jsonArray({ overlay.alloc, assetName(tree, overlay.path) or overlay.alloc, assetName(tree, overlay.unalloc) or overlay.alloc })
			local isSocket = node.type == "Socket" or node.containJewelSocket
			entry.frameSize = halfSize(tree, overlay.alloc, isSocket and target or target.overlay)
		end
		if node.type ~= "Socket" and not node.containJewelSocket then
			if findAsset(tree, node.icon) then
				entry.icon = node.icon
				entry.iconSize = halfSize(tree, node.icon, target)
			end
			if findAsset(tree, node.activeEffectImage) then
				entry.effect = node.activeEffectImage
				entry.effectSize = halfSize(tree, node.activeEffectImage, target.effect)
			end
		end
	end
	entry.size = node.size
end

-- The large images behind the tree, in drawing order: the art of the class or ascendancy in the middle with its
-- frame, then the disc of every ascendancy on the ring around the tree. { image, x, y, halfWidth, halfHeight, angle,
-- brightness }. Also the ascendancies a view hides: those PoB leaves out because another one stands in their place,
-- and, once the build has an ascendancy, every other one, as in the game. The build's own has no disc: its nodes
-- are in the middle, on its art (ascendancyShifts).
local function backdrop(spec, shifts)
	local tree = spec.tree
	local scale = tree.scaleImage
	local sprites, hidden = { }, { }
	local class = tree.classes[spec.curClassId]
	if class and class.background then
		local background = class.background
		local x, y = background.x * scale, background.y * scale
		local name = background.image
		local ascendClass = spec.curAscendClassId ~= 0 and class.classes[spec.curAscendClassId]
		if ascendClass and ascendClass.background then
			name = ascendClass.background.image
		end
		if findAsset(tree, name) then
			t_insert(sprites, jsonArray({ name, round(x), round(y), background.width, background.height, 0, 1 }))
		end
		local startNode = spec.nodes[class.startNodeId]
		if startNode and background.active and findAsset(tree, "BGTreeActive") then
			local angle = m_pi / 2 + m_atan2(startNode.y - y, startNode.x - x)
			t_insert(sprites, jsonArray({ "BGTreeActive", round(x), round(y), background.active.width, background.active.height, angle, 1 }))
		end
		if background.bg and findAsset(tree, "BGTree") then
			t_insert(sprites, jsonArray({ "BGTree", round(x), round(y), background.bg.width, background.bg.height, 0, 1 }))
		end
	end
	local names = { }
	for name in pairs(tree.ascendNameMap) do
		t_insert(names, name)
	end
	t_sort(names)
	local ascended = next(shifts) ~= nil
	for _, name in ipairs(names) do
		local ascendancy = tree.ascendNameMap[name].ascendClass
		if shifts[name] or not ascendancy.id then
			-- The build's own, or the one whose nodes it uses (Lich for Abyssal Lich), or the "None" every class has
		elseif ascended or (ascendancy.replaceBy and ascendancy.replaceBy == spec.curAscendClassBaseName) or (ascendancy.replace and name ~= spec.curAscendClassBaseName) then
			t_insert(hidden, name)
		elseif ascendancy.background and findAsset(tree, ascendancy.background.image) then
			local background = ascendancy.background
			t_insert(sprites, jsonArray({
				background.image, round(background.x * scale), round(background.y * scale), background.width, background.height, 0,
				name == spec.curAscendClassBaseName and 1 or 0.5,
			}))
		end
	end
	return jsonArray(sprites), jsonArray(hidden)
end

-- Everything that changes when nodes are allocated:
--   alloc  = { id, ... }                 allocated nodes
--   reach  = { { id, points, via }, ... } unallocated nodes that can be reached: passive points needed, and the next
--            node on the way to the allocated tree (nil when the node touches it). Following `via` gives the path.
--   locked = { id, ... }                 nodes PoB doesn't show yet: they appear once certain other nodes are allocated
--   points = { used, max, ascendancyUsed, ascendancyMax }
--   depends = { { id, id2, ... }, ... }  for allocated nodes that others hang from: the nodes that go with it
--   jewels  = { { id, image }, ... }     the jewel shown in an allocated socket
--   backdrop, hiddenAscendancies         see backdrop() above
--   ownAscendancies = { name, ... }      the ascendancies whose nodes Tree.Export moved to the middle: the build's
--                                        own and the one whose nodes it uses (Abyssal Lich uses Lich's). Empty
--                                        without an ascendancy.
function Tree.State(build)
	local spec = build.spec
	local tree = spec.tree
	local alloc, reach, lockedIds, depends, jewels = { }, { }, { }, { }, { }
	for id, node in pairs(spec.nodes) do
		if shown(node) then
			if locked(spec, node) then
				t_insert(lockedIds, id)
			end
			if node.alloc then
				t_insert(alloc, id)
				if node.depends and #node.depends > 1 then
					local list = { id }
					for _, other in ipairs(node.depends) do
						if other ~= node then
							t_insert(list, other.id)
						end
					end
					t_insert(depends, jsonArray(list))
				end
				if node.type == "Socket" or node.containJewelSocket then
					local _, jewel = build.itemsTab:GetSocketAndJewelForNodeID(id)
					local name = jewel and (jewel.rarity == "UNIQUE" and assetName(tree, jewel.title) or assetName(tree, jewel.baseName))
					if name then
						t_insert(jewels, jsonArray({ id, name }))
					end
				end
			elseif node.path and node.pathDist and node.pathDist < 1000 then
				local nextNode = node.path[2]
				t_insert(reach, jsonArray({ id, node.pathDist, nextNode and not nextNode.alloc and nextNode.id or nil }))
			end
		end
	end
	t_sort(alloc)
	t_sort(lockedIds)
	local byId = function(a, b)
		return a[1] < b[1]
	end
	t_sort(reach, byId)
	t_sort(depends, byId)
	t_sort(jewels, byId)
	local shifts = ascendancyShifts(spec)
	local backdropSprites, hiddenAscendancies = backdrop(spec, shifts)
	local own = { }
	for name in pairs(shifts) do
		t_insert(own, name)
	end
	t_sort(own)

	-- The limits PoB warns about (buildMode:EstimatePlayerProgress). A node allocated in every weapon set is paid for
	-- once, so only the most used set costs points.
	local used, ascUsed, _, _, set1Used, set2Used, set3Used = spec:CountAllocNodes()
	local setUsed = { set1Used or 0, set2Used or 0, set3Used or 0 }
	local setCount = m_max(build.itemsTab:GetWeaponSetCount(), setUsed[3] > 0 and 3 or 2)
	local setPointsShared = -m_max(setUsed[1], setUsed[2], setUsed[3])
	for set = 1, setCount do
		setPointsShared = setPointsShared + setUsed[set]
	end
	local output = build.calcsTab.mainOutput or { }
	local attribute
	for name, index in pairs(Tree.ATTRIBUTES) do
		if index == (spec.attributeIndex or 1) then
			attribute = name
		end
	end
	return {
		alloc = jsonArray(alloc),
		reach = jsonArray(reach),
		locked = jsonArray(lockedIds),
		depends = jsonArray(depends),
		jewels = jsonArray(jewels),
		backdrop = backdropSprites,
		hiddenAscendancies = hiddenAscendancies,
		ownAscendancies = jsonArray(own),
		points = {
			used = used - setPointsShared,
			max = 99 + (build.maxWeaponSets or 0) + (output.ExtraPoints or 0),
			ascendancyUsed = ascUsed,
			ascendancyMax = 8,
		},
		className = spec.curClassName,
		ascendancy = spec.curAscendClassBaseName,
		ascendancyName = spec.curAscendClassName,
		secondaryAscendancy = spec.curSecondaryAscendClass and spec.curSecondaryAscendClass.id or nil,
		attribute = attribute,
		-- UndoHandler keeps the current state in undo[1]
		canUndo = spec.undo[2] ~= nil,
		canRedo = spec.redo[1] ~= nil,
	}
end

-- The whole tree: every shown node with its position, text and images, the connections, the artwork around the
-- nodes, and the state above. The build's ascendancy is in the middle (ascendancyShifts), so positions depend on
-- the ascendancy: a view must take the tree again when it changes.
function Tree.Export(build)
	local spec = build.spec
	local shifts = ascendancyShifts(spec)
	local nodes = { }
	for id, node in pairs(spec.nodes) do
		if shown(node) then
			local stats = { }
			for index, line in ipairs(node.sd or { }) do
				stats[index] = tostring(line)
			end
			local sx, sy = shiftOf(shifts, node.ascendancyName)
			local entry = {
				id = id,
				x = round(node.x + sx),
				y = round(node.y + sy),
				type = node.type,
				name = node.dn,
				stats = jsonArray(stats),
				ascendancy = node.ascendancyName,
				attribute = node.isAttribute and true or nil,
			}
			nodeArt(spec.tree, node, entry)
			t_insert(nodes, entry)
		end
	end
	t_sort(nodes, function(a, b)
		return a.id < b.id
	end)
	local class = spec.tree.classes[spec.curClassId]
	return {
		version = spec.treeVersion,
		nodes = jsonArray(nodes),
		links = links(spec, shifts),
		art = artwork(spec, shifts),
		classStart = class and class.startNodeId or nil,
		state = Tree.State(build),
	}
end

-- Allocates a node and the path to it. `attribute` ("Str", "Dex" or "Int") is what the attribute nodes on the
-- way become; it stays chosen for later calls.
function Tree.Alloc(build, id, attribute)
	local spec = build.spec
	local node = findNode(spec, id)
	if attribute ~= nil then
		local index = Tree.ATTRIBUTES[attribute]
		if not index then
			error("attribute is 'Str', 'Dex' or 'Int', not '"..tostring(attribute).."'", 0)
		end
		spec.attributeIndex = index
	end
	if node.alloc then
		error(tostring(node.dn).." is already allocated", 0)
	end
	if not shown(node) or node.type == "ClassStart" or node.type == "AscendClassStart" then
		error(tostring(node.dn).." can't be allocated", 0)
	end
	if not node.path then
		error(tostring(node.dn).." can't be reached from the allocated tree", 0)
	end
	-- As PassiveTreeView decides: an ascendancy that takes another's place (Abyssal Lich) has that one's nodes
	if node.ascendancyName and node.ascendancyName ~= (spec.curAscendClass and spec.curAscendClass.replace or spec.curAscendClassBaseName)
		and not (spec.curSecondaryAscendClass and node.ascendancyName == spec.curSecondaryAscendClass.id) then
		error(tostring(node.dn).." belongs to another ascendancy ("..tostring(node.ascendancyName)..")", 0)
	end
	-- PoB's tree view refuses this too: keystones and jewel sockets can't hang off weapon set passives
	if isGlobal(node) and (spec.allocMode > 0 or build.treeTab.viewer:IsConnectedToWeaponSetNodes(node)) then
		error(tostring(node.dn).." can only be allocated from the main tree, not through weapon set passives", 0)
	end
	spec:AllocNode(node)
	if not node.alloc then
		error("PoB didn't allocate "..tostring(node.dn), 0)
	end
	spec:AddUndoState()
	rebuild(build)
end

-- Deallocates a node and every node that is only connected to the tree through it.
function Tree.Dealloc(build, id)
	local spec = build.spec
	local node = findNode(spec, id)
	if not node.alloc then
		error(tostring(node.dn).." isn't allocated", 0)
	end
	if node.type == "ClassStart" or node.type == "AscendClassStart" then
		error(tostring(node.dn).." can't be deallocated", 0)
	end
	if isGlobal(node) and node.allocMode == 0 and spec.allocMode > 0 then
		error(tostring(node.dn).." can only be deallocated from the main tree", 0)
	end
	if node.isAttribute then
		spec.hashOverrides[node.id] = nil
	end
	spec:DeallocNode(node)
	spec:AddUndoState()
	rebuild(build)
end

-- The lines buildMode:AddStatComparesToTooltip writes for `output` against the build as it is, without `header`,
-- which it writes first. Tooltip() is what sets a new tooltip up.
local function statCompares(build, base, output, header, nodeCount)
	local tooltip = new("Tooltip"):Tooltip()
	build:AddStatComparesToTooltip(tooltip, base, output, header, nodeCount)
	local lines = { }
	for _, line in ipairs(tooltip.lines) do
		if line.text then
			t_insert(lines, tostring(line.text))
		end
	end
	if lines[1] == header then
		table.remove(lines, 1)
	end
	return jsonArray(lines)
end

-- What PoB's tree tooltip says a node would change (PassiveTreeView:AddNodeTooltip, "Mod differences"), without
-- changing the build: PoB's calculator runs with the node added or taken away, and
-- buildMode:AddStatComparesToTooltip words the difference.
--   mode       "allocate"; "deallocate" for an allocated node, previewed without it and what hangs off it;
--              "granted" for a node an item grants, previewed without it
--   node       what this node alone changes: one string per line, with PoB's colour codes, such as
--              "^x33FF77+5 Dexterity". PoB's heading sentence is not among the lines; it is in `headers`. When the
--              main skill has a minion, "^7Minion:" and "^7Player:" lines divide the list, as in PoB.
--   path       the same for the node with the whole path to it (for an allocated node: with everything that
--              depends on it). Empty when that is the node alone, or where PoB leaves it out: for a granted node
--              and for one an Intuitive Leap-like jewel lets you take without its path.
--   pathLength the nodes of that path, the node included, as PoB counts them for its "per point" figures;
--              0 for a node that can't be reached
--   headers    { node, path }: PoB's heading sentence for each block
-- Both lists are empty when nothing would change. Class starts and nodes PoB doesn't show yet are refused: PoB's
-- tree view has no tooltip for them.
function Tree.Preview(build, id)
	local spec = build.spec
	local node = findNode(spec, id)
	if not shown(node) or node.type == "ClassStart" or node.type == "AscendClassStart" then
		error(tostring(node.dn).." has no tooltip to preview", 0)
	end
	if locked(spec, node) then
		error(tostring(node.dn).." only appears once the nodes it needs are allocated", 0)
	end
	local calcFunc, calcBase = build.calcsTab:GetMiscCalculator(build)
	-- The nodes that go with it, picked as the tooltip picks them
	local path = (node.alloc and node.depends) or node.path or { }
	local pathLength = #path
	local pathNodes = { }
	for _, pathNode in pairs(path) do
		pathNodes[pathNode] = true
	end
	local isGranted = build.calcsTab.mainEnv.grantedPassives[node.id]
	local mode, headers, nodeOutput, pathOutput
	if node.alloc then
		mode = "deallocate"
		headers = { node = "^7Unallocating this node will give you:", path = "^7Unallocating this node and all nodes depending on it will give you:" }
		nodeOutput = calcFunc({ removeNodes = { [node] = true } })
		if pathLength > 1 then
			pathOutput = calcFunc({ removeNodes = pathNodes })
		end
	elseif isGranted then
		mode = "granted"
		headers = { node = "^7This node is granted by an item. Removing it will give you:" }
		-- Granted nodes are known to the calculator by id
		nodeOutput = calcFunc({ removeNodes = { [node.id] = true } })
	else
		mode = "allocate"
		headers = { node = "^7Allocating this node will give you:", path = "^7Allocating this node and all nodes leading to it will give you:" }
		nodeOutput = calcFunc({ addNodes = { [node] = true } })
		if pathLength > 1 then
			pathOutput = calcFunc({ addNodes = pathNodes })
		end
	end
	local nodeLines = statCompares(build, calcBase, nodeOutput, headers.node)
	local pathLines = jsonArray({ })
	if pathLength > 1 and not isGranted and (#node.intuitiveLeapLikesAffecting == 0 or node.alloc) then
		pathLines = statCompares(build, calcBase, pathOutput, headers.path, pathLength)
	else
		headers.path = nil
	end
	return { mode = mode, node = nodeLines, path = pathLines, pathLength = pathLength, headers = headers }
end

function Tree.Undo(build)
	if not build.spec.undo[2] then
		error("there is nothing to undo", 0)
	end
	build.spec:Undo()
	rebuild(build)
end

function Tree.Redo(build)
	if not build.spec.redo[1] then
		error("there is nothing to redo", 0)
	end
	build.spec:Redo()
	rebuild(build)
end

-- Every engine must visit the tree's nodes in the same order: PoB lists each node's neighbours in that order
-- (PassiveTree builds linkedId by pairs() over its nodes), and its path search tries the neighbours in that order
-- (PassiveSpec:BuildNodePathsToRootNodes), so of two equally short ways to a node it takes the first it tries: that is
-- the node's `via`, and the nodes an allocation takes.
-- Upstream's loading ends with `self.nodes.root = nil`, for an entry the tree data no longer has. LuaJIT makes room
-- for a missing key even when it is set to nil, at the place the key's hash points to, and the hash of a string comes
-- from a seed LuaJIT draws at random in every process. In about one process in eight that place holds a node that
-- isn't at its own, which LuaJIT moves, and pairs() visits the nodes in another order from then on. Setting a missing
-- key to nil changes nothing in Lua, so the node table ignores it while the tree loads, and every engine visits the
-- nodes in the order of the data file, as PoB does in most processes.
local NIL_FOR_MISSING_KEYS_CHANGES_NOTHING = {
	__newindex = function(nodes, key, value)
		if value ~= nil then
			rawset(nodes, key, value)
		end
	end,
}

-- Calls `load`. While it runs, the `nodes` table of whatever a chunk compiled with loadstring returns ignores nil for
-- keys it doesn't have (PassiveTree compiles its data with loadstring). Returns what `load` returns and how many node
-- tables did.
function Tree.LoadGuarded(load)
	local compile = loadstring
	local guarded = { }
	local function guard(result, ...)
		if type(result) == "table" and type(result.nodes) == "table" and not getmetatable(result.nodes) then
			setmetatable(result.nodes, NIL_FOR_MISSING_KEYS_CHANGES_NOTHING)
			t_insert(guarded, result.nodes)
		end
		return result, ...
	end
	loadstring = function(...)
		local chunk, err = compile(...)
		if not chunk then
			return chunk, err
		end
		return function(...)
			return guard(chunk(...))
		end
	end
	local ok, result = pcall(load)
	loadstring = compile
	for _, nodes in ipairs(guarded) do
		setmetatable(nodes, nil)
	end
	if not ok then
		error(result, 0)
	end
	return result, #guarded
end

-- Makes main:LoadTree load every tree that way, and loads the trees PoB loaded before this (the latest one, when it
-- started) again. Such a tree has `steadyNodes` set. `build`, made before, keeps the tree it was made with; every
-- build loaded afterwards gets the tree loaded again.
function Tree.LoadTreesSteadily(main, build)
	local upstream = main.upstreamLoadTree or main.LoadTree
	main.upstreamLoadTree = upstream
	function main:LoadTree(treeVersion)
		if self.tree[treeVersion] then
			return upstream(self, treeVersion)
		end
		local tree, guarded = Tree.LoadGuarded(function()
			return upstream(self, treeVersion)
		end)
		if tree then
			tree.steadyNodes = guarded > 0
		end
		return tree
	end
	local again = { }
	for treeVersion, tree in pairs(main.tree) do
		if not tree.steadyNodes then
			t_insert(again, treeVersion)
		end
	end
	t_sort(again)
	for _, treeVersion in ipairs(again) do
		main.tree[treeVersion] = nil
		main:LoadTree(treeVersion)
	end
	-- Loading a tree sets the jewel radii of its version (data.setJewelRadiiGlobally): back to the build's
	if #again > 0 and build and build.spec then
		main:LoadTree(build.spec.treeVersion)
	end
end

return Tree
