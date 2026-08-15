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
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local RarityVfx = {}

-- Kept alive past the stop for a rig whose particles are all short-lived, so the last few still fade
-- rather than blinking out with the model.
local FADE_FLOOR = 0.5

-- THE PLATFORM. Every rig carries the podium it was drawn around -- a `Platform` / `Vfx` mesh wearing
-- the tier's glow decals. Those are surfaces, not emitters, so run-then-stop never reached them: they
-- were at full strength on the first frame and then destroyed outright with the model. Under a garage
-- podium that is invisible, because the podium is already there and stays there. Under a prize rising
-- out of a wheel it is a disc appearing from nowhere and blinking out while the thing it lights is
-- still being looked at. So the surfaces arrive and leave with the effect.
local FADE_IN = 0.22
local FADE_OUT = 0.45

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

type Surface = { inst: Instance, base: number }

-- Anything with an authored opacity to ramp. A part already at 1 is the invisible mount an emitter
-- hangs off and has nothing to show, so ramping it would only cost a tween.
local function surfacesOf(rig: Instance): { Surface }
	local list: { Surface } = {}
	for _, d in rig:GetDescendants() do
		if d:IsA("Decal") or d:IsA("Texture") then
			table.insert(list, { inst = d, base = (d :: Decal).Transparency })
		elseif d:IsA("BasePart") and (d :: BasePart).Transparency < 1 then
			table.insert(list, { inst = d, base = (d :: BasePart).Transparency })
		end
	end
	return list
end

-- `alpha` 0 = exactly as authored, 1 = gone. Relative to the authored value, never absolute: these
-- decals ship at 0.95 and 0.8 and driving them to a flat 0 would light the platform far brighter than
-- the tier's author ever drew it.
local function fadeSurfaces(list: { Surface }, alpha: number, duration: number)
	for _, s in list do
		local target = s.base + (1 - s.base) * alpha
		if duration <= 0 then
			(s.inst :: any).Transparency = target
		else
			TweenService:Create(s.inst, TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
				Transparency = target,
			}):Play()
		end
	end
end

-- A played rig is scenery, never physics. The tier rigs were exported with a loose `Car stand` in them
-- (unanchored, invisible), and parented into the world that drops out of the scene and takes whatever
-- it lands on with it.
local function anchorAll(rig: Instance)
	for _, d in rig:GetDescendants() do
		if d:IsA("BasePart") then
			local part = d :: BasePart
			part.Anchored = true
			part.CanCollide = false
			part.CanQuery = false
			part.CanTouch = false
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
	anchorAll(rig)
	local skin = surfacesOf(rig)
	fadeSurfaces(skin, 1, 0) -- hidden BEFORE it is in the world, or the first frame is the pop
	rig.Parent = parent or Workspace
	fadeSurfaces(skin, 0, FADE_IN)
	task.delay(duration, function()
		if rig.Parent then
			stopEmitting(rig)
			fadeSurfaces(skin, 1, FADE_OUT)
		end
	end)
	-- The platform now has to be given time to leave as well as the last particles.
	Debris:AddItem(rig, duration + math.max(longestParticle(rig), FADE_OUT) + 0.25)
	return rig
end

return RarityVfx
