--@title: LayerVisibilityController
--[[@description:
	Client half of match instancing ("layers"): hides karts that belong to a different layer
	than the one the local player is viewing (their own match, or a spectated one). Uses
	`LocalTransparencyModifier` — a client-only knob that never replicates and is never
	overwritten by the server's real Transparency — plus toggling other-layer nametags. The
	local player's OWN kart is left alone (KartController manages its view). Collision/abilities/
	VFX scoping live elsewhere; this is purely "what you see". See MatchLayer.
]]

local Players = game:GetService("Players")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)

local LayerVisibilityController = {}

local player = Players.LocalPlayer
local OWNER_ATTR = "OwnerUserId"

local kartConns: { [Instance]: { RBXScriptConnection } } = {}

local function applyKart(kart: Instance)
	-- Never touch the local player's own kart — its view is owned by KartController.
	if kart:GetAttribute(OWNER_ATTR) == player.UserId then
		return
	end
	local hidden = not MatchLayer.shares(MatchLayer.kartLayer(kart), MatchLayer.viewLayer(player))
	local mod = if hidden then 1 else 0
	for _, d in kart:GetDescendants() do
		if d:IsA("BasePart") then
			d.LocalTransparencyModifier = mod
		elseif d:IsA("BillboardGui") then
			d.Enabled = not hidden
		end
	end
end

local function trackKart(kart: Instance)
	if not kart:IsA("Model") then
		return
	end
	local conns = {}
	table.insert(conns, kart.DescendantAdded:Connect(function()
		applyKart(kart)
	end))
	table.insert(conns, kart:GetAttributeChangedSignal(MatchLayer.KART_ATTR):Connect(function()
		applyKart(kart)
	end))
	kartConns[kart] = conns
	applyKart(kart)
end

local function untrackKart(kart: Instance)
	local conns = kartConns[kart]
	if conns then
		for _, c in conns do
			c:Disconnect()
		end
		kartConns[kart] = nil
	end
end

local function applyAll(folder: Instance)
	for _, kart in folder:GetChildren() do
		applyKart(kart)
	end
end

function LayerVisibilityController:Init() end

function LayerVisibilityController:Start()
	local folder = workspace:WaitForChild("Karts", 30)
	if not folder then
		return -- no kart system in this place
	end
	for _, kart in folder:GetChildren() do
		trackKart(kart)
	end
	folder.ChildAdded:Connect(trackKart)
	folder.ChildRemoved:Connect(untrackKart)

	-- Switching the layer you're viewing (entering a match / changing spectate target)
	-- re-evaluates every kart.
	player:GetAttributeChangedSignal(MatchLayer.VIEW_ATTR):Connect(function()
		applyAll(folder)
	end)
end

return LayerVisibilityController
