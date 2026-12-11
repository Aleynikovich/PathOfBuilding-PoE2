-- Path of Slop #68: the game's passive ids on PoB's 1.0 tree
--
-- Take this fix out when upstream's TreeData/1_0/tree.lua has the game's ids (a nightly merge will bring them once
-- upstream fixes its exporter). First take out the line that calls it in Fixes.lua and check that the tree and export
-- tests of spec/System/TestSlopFix68_spec.lua still pass; then delete this file, PassiveIds_1_0.lua, that spec and
-- the fix's entry in FORK.md.
--
-- PoB's 1.0 tree is made from GGG's published tree file by Export/Scripts/passivetree_ggg.lua, which gives each node
-- its name as its stringId ("Shock Chance") where the game's id belongs (PassiveSkills.Id, "lightning14"). PoB's
-- export to the game's build planner (Modules/BuildExportPoE2.lua) writes stringId as the passive's id, so for a
-- 1.0 build it wrote names the game can't find, and the game's .build files couldn't be matched to the 1.0 tree.
--
-- This puts the game's ids on the nodes, from a table of node id to passive id made from the game's own data
-- (PassiveIds_<version>.lua, made by app/gameart/examples/passive_ids.rs). It runs before PassiveTree builds the
-- nodes, so node.iname, the internal name PoB shows in a node's tooltip in dev mode, is the game's id too.
-- Only trees that have a table are changed, only nodes the table has, and only while a node's stringId is still
-- its name: ids that came from upstream are left as they are.
--

-- The tables of passive ids, by tree version
local TABLES = {
	["1_0"] = "Ext/Fixes/PassiveIds_1_0",
}

return function(tree)
	local file = TABLES[tree.treeVersion]
	if not file or not tree.nodes then
		return
	end
	local ids = LoadModule(file)
	for nodeId, node in pairs(tree.nodes) do
		local id = ids[nodeId]
		if id and node.stringId == node.name then
			node.stringId = id
		end
	end
end
