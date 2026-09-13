--!strict
--@title: KartGhostController
--[[@description:
	Draws a ghosted kart (KartGhostService) and its rider translucent. Only fades parts that are showing and
	only restores the parts it faded, so the roll, wreck and first-person hides (LTM 1) are never undone.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local Config = require(ReplicatedStorage.Config.KartGhostConfig)
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Conns = Import("Conns")
local BotRiderController = Import("BotRiderController")

local KartGhostController = {}

local OTHER_LTM = 0.55
-- Your own kart only hints at it: you still have to read the road through it.
local OWN_LTM = 0.35

local localPlayer = Players.LocalPlayer
local faded: { [Model]: { BasePart } } = {}

local function fade(root: Instance, ltm: number, into: { BasePart })
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") and d.Transparency < 1 and d.LocalTransparencyModifier < ltm then
			d.LocalTransparencyModifier = ltm
			table.insert(into, d)
		end
	end
end

local function restore(kart: Model)
	local parts = faded[kart]
	if not parts then
		return
	end
	faded[kart] = nil
	for _, p in parts do
		if p.Parent and p.LocalTransparencyModifier < 1 then
			p.LocalTransparencyModifier = 0
		end
	end
end

local function refresh(kart: Model)
	restore(kart)
	if kart:GetAttribute(Config.GhostedAttr) ~= true then
		return
	end
	local ltm = if kart:GetAttribute("OwnerUserId") == localPlayer.UserId then OWN_LTM else OTHER_LTM
	local parts: { BasePart } = {}
	fade(kart, ltm, parts)
	local rig = BotRiderController.rigFor(kart)
	if rig then
		fade(rig, ltm, parts)
	end
	faded[kart] = parts
end

local function watch(kart: Model)
	Conns.instance(kart, kart:GetAttributeChangedSignal(Config.GhostedAttr):Connect(function()
		refresh(kart)
	end))
	refresh(kart)
end

function KartGhostController:Init() end

function KartGhostController:Start()
	MatchScene.observeKarts(watch, function(kart: Model)
		faded[kart] = nil
	end)
end

return KartGhostController
