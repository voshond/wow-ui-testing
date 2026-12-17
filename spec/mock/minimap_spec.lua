local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock
local State = require("wowmock.state")
local Blizzard = require("wowmock.blizzard")

-- Half the yards across the client's Minimap shows at each zoom.
local OUTDOORS = { 233.33, 200, 166.67, 133.33, 100, 66.67 }
local INDOORS = { 150, 120, 90, 60, 40, 25 }

describe("wowmock Minimap engine", function()
	local seen

	before_each(function()
		Mock.Install()
		seen = {}
		local frame = CreateFrame("Frame")
		for _, event in ipairs({ "MINIMAP_PING", "MINIMAP_UPDATE_TRACKING", "MINIMAP_UPDATE_ZOOM" }) do
			frame:RegisterEvent(event)
		end
		frame:SetScript("OnEvent", function(_, event, ...) seen[#seen + 1] = { event, ... } end)
	end)

	it("zooms through the client's outdoor and indoor view radii, one zoom for each", function()
		assert.equals(6, Minimap:GetZoomLevels())
		for zoom, radius in ipairs(OUTDOORS) do
			Minimap:SetZoom(zoom - 1)
			assert.equals(zoom - 1, Minimap:GetZoom())
			assert.near(radius, C_Minimap.GetViewRadius(), 0.01)
		end
		State.SetIndoors(true)
		assert.equals(0, Minimap:GetZoom())
		for zoom, radius in ipairs(INDOORS) do
			Minimap:SetZoom(zoom - 1)
			assert.near(radius, C_Minimap.GetViewRadius(), 0.01)
		end
		Minimap:SetZoom(2)
		State.SetIndoors(false)
		assert.equals(5, Minimap:GetZoom())
		assert.same({ "5", "2" }, { C_CVar.GetCVar("minimapZoom"), C_CVar.GetCVar("minimapInsideZoom") })
		-- Out of range clamps.
		Minimap:SetZoom(9)
		assert.equals(5, Minimap:GetZoom())
		Minimap:SetZoom(-1)
		assert.equals(0, Minimap:GetZoom())
		assert.same({ zoom = 0, insideZoom = 2 }, { zoom = State.GetMinimap().zoom, insideZoom = State.GetMinimap().insideZoom })
	end)

	it("fires MINIMAP_PING for a ping and answers its position", function()
		assert.same({ 0, 0 }, { Minimap:GetPingPosition() })
		Minimap:PingLocation(10, -5)
		assert.same({ { "MINIMAP_PING", "player", -5, 10 } }, seen)
		assert.same({ 10, -5 }, { Minimap:GetPingPosition() })
		Minimap:PingLocation(1, 2)
		assert.same({ { x = 10, y = -5 }, { x = 1, y = 2 } }, State.GetMinimap().pings)
	end)

	it("keeps the blob settings, the rotate CVar and the Minimap switches", function()
		Minimap:SetQuestBlobRingScalar(0.5)
		Minimap:SetArchBlobRingScalar(0)
		Minimap:SetTaskBlobRingAlpha(0.25)
		Minimap:SetQuestBlobInsideTexture("Interface\\Minimap\\Inside")
		assert.same({ Quest = { RingScalar = 0.5, InsideTexture = "Interface\\Minimap\\Inside" },
			Arch = { RingScalar = 0 }, Task = { RingAlpha = 0.25 } }, State.GetMinimap().blobs)

		assert.equals("0", C_CVar.GetCVar("rotateMinimap"))
		C_CVar.SetCVar("rotateMinimap", "1")
		assert.equals("1", C_CVar.GetCVar("rotateMinimap"))

		assert.is_false(C_Minimap.IsRotateMinimapIgnored())
		C_Minimap.SetIgnoreRotateMinimap(true)
		assert.is_true(C_Minimap.IsRotateMinimapIgnored())
		assert.is_true(C_Minimap.GetDrawGroundTextures())
		C_Minimap.SetDrawGroundTextures(false)
		assert.is_false(C_Minimap.GetDrawGroundTextures())
		C_Minimap.SetMinimapInsetInfo(0, 1.5, 0.8)
		assert.same({ minAngle = 0, maxAngle = 1.5, scalar = 0.8 }, State.GetMinimap().inset)
		C_Minimap.ClearMinimapInsetInfo()
		assert.is_nil(State.GetMinimap().inset)
		assert.equals(C_Map.GetBestMapForUnit("player"), C_Minimap.GetUiMapID())
	end)

	it("keeps the tracking types and turns one tracking spell on at a time", function()
		assert.equals(0, C_Minimap.GetNumTrackingTypes())
		State.SetTracking({
			{ name = "Flight Master", filterID = Enum.MinimapTrackingFilter.TaxiNode, active = true },
			{ name = "Find Herbs", spellID = 2383, texture = 133939, active = true },
			{ name = "Find Minerals", spellID = 2580, active = false },
		})
		assert.same({ { "MINIMAP_UPDATE_TRACKING" } }, seen)
		assert.equals(3, C_Minimap.GetNumTrackingTypes())
		assert.same({ name = "Find Herbs", texture = 133939, active = true, type = "spell", subType = -1, spellID = 2383 },
			C_Minimap.GetTrackingInfo(2))
		assert.same({ filterID = Enum.MinimapTrackingFilter.TaxiNode }, C_Minimap.GetTrackingFilter(1))
		assert.is_nil(C_Minimap.GetTrackingInfo(4))

		C_Minimap.SetTracking(3, true)
		assert.is_false(C_Minimap.GetTrackingInfo(2).active)
		assert.is_true(C_Minimap.GetTrackingInfo(3).active)
		assert.is_true(C_Minimap.GetTrackingInfo(1).active)
		assert.equals(2, #seen)

		assert.is_false(C_Minimap.IsFilteredOut(Enum.MinimapTrackingFilter.TaxiNode))
		C_Minimap.SetTracking(1, false)
		assert.is_true(C_Minimap.IsFilteredOut(Enum.MinimapTrackingFilter.TaxiNode))
		C_Minimap.ClearAllTracking()
		assert.is_false(C_Minimap.GetTrackingInfo(3).active)
		assert.equals(4, #seen)
	end)

	describe("unverified client details", function()
		local playerY, playerX

		before_each(function()
			Minimap:SetPoint("CENTER", UIParent, "CENTER")
			playerY, playerX = UnitPosition("player")
			-- 33.33 yards is 10 Minimap units at zoom 0 outdoors (233.33 yards over 70 units).
			State.SetMinimapBlips({
				{ name = "North", y = playerY + 100 / 3, x = playerX },
				{ name = "West", y = playerY, x = playerX + 100 / 3 },
				{ name = "Far", y = playerY + 300, x = playerX },
			})
		end)

		local function At(dx, dy)
			local x, y = Minimap:GetCenter()
			Mock.MoveCursor(x + dx, y + dy)
			local data = C_TooltipInfo.GetMinimapMouseover()
			return data and data.lines[1].leftText
		end

		it("stay off by default: the radius follows a zoom at once and no blip answers", function()
			assert.is_false(Mock.minimapUnverified)
			Minimap:SetZoom(1)
			assert.near(200, C_Minimap.GetViewRadius(), 0.01)
			Minimap:SetZoom(0)
			assert.is_nil(At(0, 10))
		end)

		it("make the view radius 0 for two frames after a zoom", function()
			Mock.minimapUnverified = true
			Minimap:SetZoom(1)
			assert.equals(0, C_Minimap.GetViewRadius())
			Mock.Advance(0.1)
			assert.equals(0, C_Minimap.GetViewRadius())
			Mock.Advance(0.1)
			assert.near(200, C_Minimap.GetViewRadius(), 0.01)
			-- The same zoom again changes nothing.
			Minimap:SetZoom(1)
			assert.near(200, C_Minimap.GetViewRadius(), 0.01)
		end)

		it("hit blips within the hit square, turned with the player while the Minimap rotates", function()
			Mock.minimapUnverified = true
			assert.equals("North", At(0, 10))
			assert.equals("North", At(Mock.MINIMAP_BLIP_HIT - 0.1, 10.1 - Mock.MINIMAP_BLIP_HIT))
			assert.is_nil(At(Mock.MINIMAP_BLIP_HIT + 0.5, 10))
			assert.equals("West", At(-10, 0))
			-- Outside the view radius a blip is not on the Minimap.
			assert.is_nil(At(0, 90))

			-- Facing west with rotation on, west is up.
			State.SetFacing(math.pi / 2)
			C_CVar.SetCVar("rotateMinimap", "1")
			assert.equals("West", At(0, 10))
			C_Minimap.SetIgnoreRotateMinimap(true)
			assert.equals("North", At(0, 10))

			-- The soft cursor reads its own point.
			Minimap:SetUsingSoftCursor(true)
			local x, y = Minimap:GetCenter()
			Minimap:UpdateMouseoverAtPoint(x - 10, y)
			assert.equals("West", C_TooltipInfo.GetMinimapMouseover().lines[1].leftText)
		end)
	end)

	it("loads Blizzard_Minimap's cluster frames from the pinned source, when present", function()
		local version = io.open(".client-source/forever/version.txt")
		if not version then
			assert.is_nil(os.getenv("WUT_REQUIRE_CLIENT_SOURCE"), "run bash scripts/update-client-source.sh --sync")
			return
		end
		version:close()
		local standIn = Minimap
		Blizzard.Load("Blizzard_Settings_Shared", { files = { "Blizzard_Settings.lua" } })
		Blizzard.Load("Blizzard_Minimap")
		assert.is_false(standIn:IsShown())
		assert.equals(MinimapCluster.MinimapContainer.Minimap, Minimap)
		assert.equals("Minimap", Minimap:GetObjectType())
		assert.equals(MinimapCluster, GameTimeFrame:GetParent())
		assert.equals("DropdownButton", AddonCompartmentFrame:GetObjectType())

		-- Blizzard's zoom buttons drive the engine.
		Minimap.ZoomIn:RunScript("OnClick")
		assert.equals(1, Minimap:GetZoom())
		assert.near(200, C_Minimap.GetViewRadius(), 0.01)
		Minimap.ZoomOut:RunScript("OnClick")
		assert.equals(0, Minimap:GetZoom())
		assert.is_false(Minimap.ZoomOut:IsEnabled())
	end)
end)
