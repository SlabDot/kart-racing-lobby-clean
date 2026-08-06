--!strict
--@title: RarityVfx
--[[@description:
	Plays the authored per-tier stand effect (Assets.RarityVFX.<Tier>, one rig per RarityConfig tier)
	at a world point. These rigs are AMBIENT -- their emitters ship Enabled=true because they were
	built to sit under a garage podium forever -- so a "play" is run-then-stop, not the EmitCount
	one-shot the ability rigs use (Abilities/Util/VFX). Their origin is the top of the stand they were
	authored around, which is the surface a podium reports as its centre: pivot one straight onto
	`pad.center` and it lands at the height it was drawn at.
]]

local Debris = game:GetService("Debris")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local RarityVfx = {}

-- Kept alive past the stop for a rig whose particles are all short-lived, so the last few still fade
-- rather than blinking out with the model.
local FADE_FLOOR = 0.5

function RarityVfx.template(rarity: string?): Model?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local folder = assets and assets:FindFirstChild("RarityVFX")
	if not folder then
		return nil
	end
	local rig = (rarity and folder:FindFirstChild(rarity)) or folder:FindFirstChild("Common")
	return if rig and rig:IsA("Model") then rig else nil
end

local function longestParticle(rig: Instance): number
	local longest = 0
	for _, d in rig:GetDescendants() do
		if d:IsA("ParticleEmitter") then
			longest = math.max(longest, d.Lifetime.Max)
		end
	end
	return math.max(longest, FADE_FLOOR)
end

-- Only ever called to STOP. Switching everything on instead would light the emitters a tier's author
-- deliberately left off (Legendary's second lightning pass), which is a different effect.
local function stopEmitting(rig: Instance)
	for _, d in rig:GetDescendants() do
		if d:IsA("ParticleEmitter") or d:IsA("Beam") or d:IsA("Trail") then
			d.Enabled = false
		end
	end
end

-- nil when the tier has no rig to play, so a caller can fall back to whatever it did before.
function RarityVfx.play(cframe: CFrame, rarity: string?, duration: number, parent: Instance?): Model?
	local template = RarityVfx.template(rarity)
	if not template then
		return nil
	end
	local rig = template:Clone()
	rig:PivotTo(cframe)
	rig.Parent = parent or Workspace
	task.delay(duration, function()
		if rig.Parent then
			stopEmitting(rig)
		end
	end)
	Debris:AddItem(rig, duration + longestParticle(rig) + 0.25)
	return rig
end

return RarityVfx
