--!strict
--@title: AbilityShopDisplay
--[[@description:
	Rotates what the lobby AbilityShop stands advertise. Every Display.RotateSeconds each
	AbilityPanelDisplay part gets a fresh AbilityId / PriceRobux attribute; the client controller of
	the same name repaints the authored SurfaceGui off those attributes.

	Server-owned on purpose: every client must see the same ability on the same panel at the same
	time, and a purchase has to be checkable against what the stand was actually offering.

	No panels (match place, or the lobby model absent) = silently does nothing.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Config = ReplicatedStorage.Config
local AbilityShopConfig = require(Config.AbilityShopConfig)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)

local PANEL_NAME = "AbilityPanelDisplay"
local SHOP_NAME = "AbilityShop"

local AbilityShopDisplay = {}

local panels: { BasePart } = {}
local pool: { string } = {}
local cursor = 0

-- Ordered by the part's height then depth so the rotation walks the stand predictably rather than in
-- GetDescendants order, which is arbitrary.
local function findPanels(): { BasePart }
	local shop = Workspace:FindFirstChild(SHOP_NAME, true)
	if not shop then
		return {}
	end
	local found: { BasePart } = {}
	for _, inst in shop:GetDescendants() do
		if inst.Name == PANEL_NAME and inst:IsA("BasePart") then
			table.insert(found, inst)
		end
	end
	table.sort(found, function(a, b)
		if math.abs(a.Position.Y - b.Position.Y) > 0.1 then
			return a.Position.Y > b.Position.Y
		end
		return a.Position.Z < b.Position.Z
	end)
	return found
end

-- Only what a player could actually be sold: starters (price 0) are already owned by everyone, and
-- playerIds() has dropped the disabled and admin-only ones.
local function buildPool(): { string }
	local out: { string } = {}
	for _, id in AbilityConfigs.playerIds() do
		if AbilityShopConfig.priceOf(id) > 0 then
			table.insert(out, id)
		end
	end
	return out
end

local function show(panel: BasePart, abilityId: string)
	panel:SetAttribute("AbilityId", abilityId)
	panel:SetAttribute("PriceRobux", AbilityShopConfig.robuxOf(abilityId))
	-- The gui lives on a DisplaySurface child (the panel mesh itself is angled), and the controller
	-- reads whichever it finds, so keep both in step.
	local surface = panel:FindFirstChild("DisplaySurface")
	if surface then
		surface:SetAttribute("AbilityId", abilityId)
		surface:SetAttribute("PriceRobux", AbilityShopConfig.robuxOf(abilityId))
	end
end

-- Each panel takes a different entry on every tick, so two stands never advertise the same ability.
local function rotate()
	if #pool == 0 then
		return
	end
	for index, panel in panels do
		local pick = pool[(cursor + index - 1) % #pool + 1]
		show(panel, pick)
	end
	cursor = (cursor + #panels) % #pool
end

function AbilityShopDisplay:Init() end

function AbilityShopDisplay:Start()
	panels = findPanels()
	if #panels == 0 then
		return
	end
	pool = buildPool()
	if #pool == 0 then
		warn("[AbilityShopDisplay] no purchasable abilities to advertise")
		return
	end

	rotate()
	task.spawn(function()
		while true do
			task.wait(AbilityShopConfig.Display.RotateSeconds)
			rotate()
		end
	end)
end

return AbilityShopDisplay
