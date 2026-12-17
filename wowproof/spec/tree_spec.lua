local Layout = require("wowproof.layout")
local Tree = require("wowproof.tree")
local FakeScene = require("wowproof.spec.fake_scene")

describe("wowproof tree", function()
	local scene, frame

	before_each(function()
		scene = FakeScene.New()
		frame = scene.Node("Frame", scene.screen, {
			name = "Panel", width = 100, height = 40, strata = "HIGH", level = 3,
			points = { { point = "TOPLEFT", x = 10, y = -20 } },
		})
	end)

	local function Render(root, view)
		return Tree.Render(scene.adapter, Layout.New(scene.adapter, { width = 400, height = 300 }), root or frame, view)
	end

	it("prints each region with its rect, strata, level, shown state and anchors", function()
		scene.Node("Texture", frame, { layer = "BORDER", sublevel = 2, points = { { all = true } } })
		local text = Render(frame, { left = 2, top = 12, scale = 2 })
		assert.is_not_nil(text:find("# PNG pixel = (screen - (2, 12)) * 2", 1, true), text)
		assert.is_not_nil(text:find("Frame Panel  x=10 y=20 w=100 h=40  HIGH level=3  shown\n"
			.. "    anchor TOPLEFT to parent TOPLEFT 10,-20\n"
			.. "  Texture #3  x=10 y=20 w=100 h=40  BORDER:2  shown\n"
			.. "      anchor all points to parent\n", 1, true), text)
	end)

	it("leaves out a subtree skip(region) returns true for", function()
		local hidden = scene.Node("Frame", frame, { name = "Skipped", width = 10, height = 10, points = { { point = "TOPLEFT" } } })
		scene.Node("Frame", hidden, { name = "Inner", width = 5, height = 5, points = { { point = "TOPLEFT" } } })
		local layout = Layout.New(scene.adapter, { width = 400, height = 300 })
		local text = Tree.Render(scene.adapter, layout, frame, nil, function(region) return region == hidden end)
		assert.is_not_nil(text:find("Frame Panel", 1, true), text)
		assert.is_nil(text:find("Skipped", 1, true), text)
		assert.is_nil(text:find("Inner", 1, true), text)
	end)

	it("inherits strata, names targets and marks hidden parents and alpha", function()
		frame.shown = false
		local child = scene.Node("Frame", frame, { name = "Child", alpha = 0.5, width = 10, height = 10,
			points = { { point = "LEFT", relativeTo = frame, relativePoint = "RIGHT", x = 4 } } })
		local text = Render(child)
		assert.is_not_nil(text:find("Frame Child  x=114 y=35 w=10 h=10  HIGH level=0  shown, parent hidden  alpha=0.5\n"
			.. "    anchor LEFT to Panel RIGHT 4,0\n", 1, true), text)
	end)

	it("marks a stored size the anchors override, and unresolved rects", function()
		scene.Node("Texture", frame, { width = 50, height = 40, points = {
			{ point = "TOPLEFT" }, { point = "BOTTOMRIGHT" } } })
		scene.Node("Texture", frame, { width = 5, height = 5 })
		local text = Render()
		assert.is_not_nil(text:find("! size 50x40 stored, 100x40 from the anchors", 1, true), text)
		assert.is_not_nil(text:find("Texture #4  unresolved", 1, true), text)
	end)

	it("lists and counts the calls the adapter reports as gaps", function()
		local texture = scene.Node("Texture", frame, { points = { { all = true } } })
		local gaps = { [frame] = { "SetToplevel", "SetClampedToScreen", "SetClampedToScreen" }, [texture] = { "SetToplevel" } }
		scene.adapter.Gaps = function(node) return gaps[node] or {} end
		assert.is_not_nil(Render():find("! not implemented: SetClampedToScreen x2, SetToplevel", 1, true))
		assert.same({ { name = "SetClampedToScreen", count = 2 }, { name = "SetToplevel", count = 2 } },
			Tree.Gaps(scene.adapter, frame))
		scene.adapter.Gaps = nil
		assert.is_nil(Tree.Gaps(scene.adapter, frame))
	end)
end)
