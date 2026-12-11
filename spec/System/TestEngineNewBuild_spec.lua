-- Fork feature: Ext/Engine. A new build must be what PoB's New and its class drop-downs make.
describe("Engine new build", function()
	local dkjson = require("dkjson")
	local Engine

	local function request(tbl)
		return dkjson.decode(Engine.Handle(dkjson.encode(tbl)))
	end

	before_each(function()
		Engine = LoadModule("Ext/Engine/Engine")
	end)

	it("lists the classes with their ascendancies", function()
		local answer = request({ cmd = "classes" })
		assert.is_true(answer.ok, answer.error)
		local witch
		for _, class in ipairs(answer.classes) do
			if class.name == "Witch" then witch = class end
		end
		assert.is_truthy(witch)
		assert.is_true(#witch.ascendancies > 0)
	end)

	it("makes a blank build of the class and ascendancy, which loads", function()
		local witch
		for _, class in ipairs(request({ cmd = "classes" }).classes) do
			if class.name == "Witch" then witch = class end
		end
		local ascendancy = witch.ascendancies[1]
		local made = request({ cmd = "new", class = "Witch", ascendancy = ascendancy })
		assert.is_true(made.ok, made.error)
		local loaded = request({ cmd = "load", xml = made.xml, name = "New build" })
		assert.is_true(loaded.ok, loaded.error)
		assert.are.equal("Witch", loaded.summary.className)
		assert.are.equal(ascendancy, loaded.summary.ascendancy)
		assert.is_true(loaded.summary.allocatedNodes <= 2) -- the class start and the ascendancy start
	end)

	it("makes one without an ascendancy, and refuses names that aren't there", function()
		local made = request({ cmd = "new", class = "Witch" })
		assert.is_true(made.ok, made.error)
		assert.is_false(request({ cmd = "new", class = "Nobody" }).ok)
		assert.is_false(request({ cmd = "new", class = "Witch", ascendancy = "Nobody" }).ok)
	end)
end)
