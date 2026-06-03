--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: NitroFlames
--[[@description:
	Per-kart boost-flame controller. Mounts the authored Default nitro pipe
	flames whenever the kart is BOOSTING (state.boostTimer > 0) -- a drift-
	release boost, a speed panel, the NitroBoost ability, anything. Flames are a
	function of boost STATE, not tied to one ability: a quick drift boost shows
	"a bit" of nitro (mostly red), a long ability boost shows the full
	red -> blue build.

	The asset's PipeLeft/Right/Middle attachments (AbilityAssets/NitroBoost/
	VFX/Default) are mounted onto the kart's matching Body > Pipes > Pipe*
	mounts, rig preserved (so the authored aim survives) and snapped to the
	mount's WorldCFrame. Each emitter ramps up after its colour cue (red leads,
	blue follows), holds while boosting, and burns out on release. The kart's
	own Pipe* mounts are permanent -- only the cloned rig is added/removed.

	attach(kartModel, state, isSelf) -> Handle{ detach }. Mirror of the other
	cosmetic controllers; one Heartbeat per kart.
]]

local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local AbilUtil = Shared:WaitForChild("Abilities"):WaitForChild("Util")
local Assets = require(AbilUtil:WaitForChild("Assets"))
local Karts = require(AbilUtil:WaitForChild("Karts"))
local Types = require(Shared:WaitForChild("Kart"):WaitForChild("Types"))

local NitroFlames = {}

export type Handle = { detach: () -> () }

local PIPES = { "PipeLeft", "PipeRight", "PipeMiddle" }

-- Ramp shape, in ABSOLUTE seconds since the boost started (not a fraction of
-- duration, since the boost length is unknown up front). A flame stays dark
-- until its colour cue, then grows to full over RAMP_UP and holds. Red leads
-- from t=0; blue waits, so short boosts only ever show red ("a bit").
local RAMP_UP = 0.5
local RED_CUE = 0.0
local OTHER_CUE = 0.1
local BLUE_CUE = 0.45
local MAX_INTENSITY = 1.3

type Rec = { e: ParticleEmitter, rate: number, speed: NumberRange, size: NumberSequence, cue: number }

local function scaleSeq(seq: NumberSequence, k: number): NumberSequence
	local kps = {}
	for _, kp in seq.Keypoints do
		table.insert(kps, NumberSequenceKeypoint.new(kp.Time, kp.Value * k, kp.Envelope * k))
	end
	return NumberSequence.new(kps)
end

local function cueFor(name: string): number
	local n = string.lower(name)
	if string.find(n, "red", 1, true) then return RED_CUE end
	if string.find(n, "blue", 1, true) then return BLUE_CUE end
	return OTHER_CUE
end

-- Mount one pipe's authored rig (preserved, snapped to the kart mount).
-- Pushes its emitters into `emitters` and the rig root into `roots`.
local function mountPipe(
	kart: Model,
	body: BasePart,
	name: string,
	skin: string?,
	isSelf: boolean,
	emitters: { Rec },
	roots: { Instance }
)
	local clone = Assets.get("NitroBoost", "VFX/Default/" .. name, skin)
	if not clone then return end
	clone.Name = "_NitroPipeFX" -- never shadow the kart's own mount in lookups

	local mount = kart:FindFirstChild(name, true)
	if clone:IsA("Attachment") and mount and mount:IsA("Attachment") then
		clone.Parent = mount:FindFirstAncestorWhichIsA("BasePart") or body
		clone.WorldCFrame = mount.WorldCFrame
	elseif clone:IsA("Attachment") and mount and mount:IsA("BasePart") then
		clone.Parent = mount
		clone.CFrame = CFrame.identity
	else
		clone.Parent = body
	end
	table.insert(roots, clone)

	local function note(e: ParticleEmitter)
		if not isSelf then e.Rate = e.Rate * 0.6 end -- lighter on spectators
		table.insert(emitters, { e = e, rate = e.Rate, speed = e.Speed, size = e.Size, cue = cueFor(e.Name) })
	end
	if clone:IsA("ParticleEmitter") then note(clone) end
	for _, d in clone:GetDescendants() do
		if d:IsA("ParticleEmitter") then note(d) end
	end
end

function NitroFlames.attach(kartModel: Model, state: Types.KartState, isSelf: boolean): Handle
	local skin = Karts.getSkin(kartModel, "NitroBoost")
	local active = false
	local elapsed = 0
	local emitters: { Rec } = {}
	local roots: { Instance } = {}

	local function startFlames()
		if active then return end
		local body = Karts.getBody(kartModel)
		if not body then return end
		emitters = {}
		roots = {}
		for _, name in PIPES do
			mountPipe(kartModel, body, name, skin, isSelf, emitters, roots)
		end
		if #emitters == 0 then
			-- No authored Default rig on this kart -- nothing to do.
			for _, r in roots do r:Destroy() end
			roots = {}
			return
		end
		for _, rec in emitters do
			rec.e.Rate = 0
			rec.e.Size = scaleSeq(rec.size, 0)
		end
		elapsed = 0
		active = true
	end

	local function stopFlames()
		if not active then return end
		active = false
		-- Disable so particles burn out, then Debris the cloned rig (the kart's
		-- own Pipe* mounts are untouched).
		for _, rec in emitters do
			if rec.e.Parent then rec.e.Enabled = false end
		end
		for _, r in roots do
			if r.Parent then Debris:AddItem(r, 1.2) end
		end
		emitters = {}
		roots = {}
	end

	local conn = RunService.Heartbeat:Connect(function(dt)
		if not kartModel.Parent then
			stopFlames()
			return
		end
		local boosting = (state.boostTimer or 0) > 0
		if boosting and not active then
			startFlames()
		elseif (not boosting) and active then
			stopFlames()
		end
		if active then
			elapsed += dt
			for _, rec in emitters do
				local e = rec.e
				if e.Parent then
					local f
					if elapsed < rec.cue then
						f = 0
					else
						f = math.min(MAX_INTENSITY, (elapsed - rec.cue) / RAMP_UP * MAX_INTENSITY)
					end
					e.Rate = rec.rate * f
					e.Speed = NumberRange.new(rec.speed.Min * f, rec.speed.Max * f)
					e.Size = scaleSeq(rec.size, f)
				end
			end
		end
	end)

	local bound = true
	local function detach()
		if not bound then return end
		bound = false
		conn:Disconnect()
		stopFlames()
	end
	return { detach = detach }
end

return NitroFlames
