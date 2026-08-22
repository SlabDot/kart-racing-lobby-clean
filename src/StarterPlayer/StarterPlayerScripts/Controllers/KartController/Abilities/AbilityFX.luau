--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: AbilityFX
--[[@description:
	Ability world / spectator VFX: every client (including the activator) sees an ability's cosmetic
	effect on the activator's kart, keyed off the AbilityActivated broadcast. Split out of the ability
	HUD so the visuals survive independently of any authored HUD frame (the InGameHUD ability row has no
	template to host this). Global listener, started once from KartController.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local AbilityConfigs = Import("Scripts/Abilities")
local MatchScene = Import("Scripts/MatchScene")
local AbilitySweep = Import("Scripts/Abilities/Util/AbilitySweep")
local AbilityCameraFX = Import("AbilityCameraFX")
local AbilityPredict = require(script.Parent:WaitForChild("AbilityPredict"))

local AbilityFX = {}

-- Fallback tint for abilities with no OnActivated of their own (the generic neon burst below).
local ABILITY_TINT: { [string]: Color3 } = {
	NitroBoost = Color3.fromRGB(255, 130, 40),
	Jump = Color3.fromRGB(120, 220, 255),
	Shield = Color3.fromRGB(100, 200, 255),
	Shockwave = Color3.fromRGB(180, 80, 255),
	BlackHole = Color3.fromRGB(60, 30, 90),
	Invisibility = Color3.fromRGB(200, 200, 220),
	BalloonBoost = Color3.fromRGB(255, 200, 100),
	MiniMode = Color3.fromRGB(200, 255, 180),
	TNTDrop = Color3.fromRGB(255, 80, 40),
	TripMine = Color3.fromRGB(255, 230, 60),
	OilSpill = Color3.fromRGB(30, 30, 30),
	SpikeStrip = Color3.fromRGB(180, 180, 200),
	SmokeScreen = Color3.fromRGB(200, 200, 200),
	Magnetizer = Color3.fromRGB(255, 200, 45),
	BEWARE = Color3.fromRGB(255, 200, 30),
	CutTheBrakes = Color3.fromRGB(255, 60, 60),
	SlimeThrow = Color3.fromRGB(100, 255, 100),
	CloneCar = Color3.fromRGB(160, 160, 255),
	FreakyFriday = Color3.fromRGB(255, 100, 200),
	Rocket = Color3.fromRGB(255, 140, 30),
	GiantMode = Color3.fromRGB(255, 170, 60),
}

local function findRemote(name: string): RemoteEvent?
	local events = ReplicatedStorage:FindFirstChild("Events")
	local r = events and events:FindFirstChild(name)
	return if r and r:IsA("RemoteEvent") then r else nil
end

-- Bind now, or as soon as the remote replicates (AbilityService creates it after client boot).
local function bindRemote(name: string, fn: (...any) -> ())
	local r = findRemote(name)
	if r then
		r.OnClientEvent:Connect(fn)
		return
	end
	local events = ReplicatedStorage:FindFirstChild("Events")
	if not events then
		return
	end
	local conn: RBXScriptConnection
	conn = events.ChildAdded:Connect(function(child)
		if child:IsA("RemoteEvent") and child.Name == name then
			conn:Disconnect()
			child.OnClientEvent:Connect(fn)
		end
	end)
end

local function playActivationFX(ownerId: number, abilityId: string, forcedVictimId: number?, act: any?)
	local kart = MatchScene.findByOwner(ownerId)
	local cfg = AbilityConfigs.get(abilityId)
	if cfg and cfg.OnActivated then
		local ctx = if forcedVictimId or act then { forcedVictimId = forcedVictimId, act = act } else nil
		local ok, err = pcall(cfg.OnActivated, ownerId, abilityId, kart, ctx)
		if not ok then
			warn(string.format("[AbilityFX] OnActivated for %s errored: %s", abilityId, tostring(err)))
		end
		return
	end
	if not kart then
		return
	end
	local body = kart:FindFirstChild("Body") :: BasePart?
	if not body then
		return
	end
	local color = ABILITY_TINT[abilityId] or Color3.fromRGB(255, 255, 255)
	local burst = Instance.new("Part")
	burst.Name = "_AbilityBurst"
	burst.Shape = Enum.PartType.Ball
	burst.Material = Enum.Material.Neon
	burst.Color = color
	burst.Size = Vector3.new(2, 2, 2)
	burst.Anchored = true
	burst.CanCollide = false
	burst.CanQuery = false
	burst.CanTouch = false
	burst.CFrame = body.CFrame
	burst.Transparency = 0.2
	AbilitySweep.mark(burst)
	burst.Parent = MatchScene.localVfxParent()
	local expand = TweenService:Create(burst, TweenInfo.new(
		0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out
	), {
		Size = Vector3.new(14, 14, 14),
		Transparency = 1,
	})
	expand:Play()
	task.delay(0.55, function()
		if burst and burst.Parent then
			burst:Destroy()
		end
	end)
end

local function play(ownerId: number, abilityId: string, victim: number?, act: any?)
	AbilityCameraFX.play(ownerId, abilityId, MatchScene.findByOwner(ownerId),
		ABILITY_TINT[abilityId] or Color3.fromRGB(255, 255, 255), victim)
	playActivationFX(ownerId, abilityId, victim, act)
end

-- The caster's own copy, played at the press instead of at the reply. See AbilityPredict.
function AbilityFX.playFor(ownerId: number, abilityId: string, act: any?)
	play(ownerId, abilityId, nil, if type(act) == "table" then act else nil)
end

local function onActivated(ownerId: any, abilityId: any, forcedVictimId: any, act: any, castId: any)
	if type(ownerId) ~= "number" or type(abilityId) ~= "string" then
		return
	end
	-- Our own press, already played locally: this is the server telling everyone else.
	if AbilityPredict.isEcho(ownerId, castId) then
		return
	end
	play(ownerId, abilityId, if type(forcedVictimId) == "number" then forcedVictimId else nil,
		if type(act) == "table" then act else nil)
end

local started = false

function AbilityFX.start()
	if started then
		return
	end
	started = true
	bindRemote("AbilityActivated", onActivated)
end

return AbilityFX
