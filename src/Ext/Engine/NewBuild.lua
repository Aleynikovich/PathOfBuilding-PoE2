-- Path of Building (fork)
--
-- Module: NewBuild
-- A blank build of a chosen class and ascendancy, as PoB's New does it and its class and ascendancy drop-downs
-- choose. The window asks which classes there are, then for the blank build as XML, and opens that like any build.
local NewBuild = { }

-- Class and ascendancy names in the tree PoB makes new builds with, in the drop-downs' order (by name)
function NewBuild.Classes()
	local classes = { }
	for _, class in pairs(main.tree[latestTreeVersion].classes) do
		local ascendancies = { }
		for index = 1, #class.classes do
			ascendancies[#ascendancies + 1] = class.classes[index].name
		end
		classes[#classes + 1] = { name = class.name, ascendancies = setmetatable(ascendancies, { __jsontype = "array" }) }
	end
	table.sort(classes, function(a, b) return a.name < b.name end)
	return setmetatable(classes, { __jsontype = "array" })
end

-- The XML of a new build of `className` with `ascendancy` (nil or "" for none). The engine holds it afterwards.
function NewBuild.Create(className, ascendancy)
	local tree = main.tree[latestTreeVersion]
	local classId = tree.classNameMap[className]
	if not classId then
		error("no class named '"..tostring(className).."'", 0)
	end
	local ascendClassId = 0
	if ascendancy and ascendancy ~= "" then
		for index = 1, #tree.classes[classId].classes do
			if tree.classes[classId].classes[index].name == ascendancy then
				ascendClassId = index
			end
		end
		if ascendClassId == 0 then
			error(className.." has no ascendancy named '"..tostring(ascendancy).."'", 0)
		end
	end
	newBuild()
	build.spec:SelectClass(classId)
	build.spec:SelectAscendClass(ascendClassId)
	build.buildFlag = true
	runCallback("OnFrame")
	local xml = build:SaveDB("Engine")
	if type(xml) ~= "string" then
		error("PoB couldn't write the new build", 0)
	end
	return xml
end

return NewBuild
