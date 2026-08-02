--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: NitroFlames
--[[@description:
	Per-kart pipe-flame controller, driven by kart STATE, not any one ability. A live boost
	(state.boostTimer > 0) burns the nitro VFX in the skin's own colours; a drift instead
	burns a small steady jet in the charge-tier tint, and the boost that follows within
	RELEASE_WINDOW wears that tier's release colour. The chosen VFX is cloned+welded onto
	both pipe mounts (PipeLeft / PipeRight); when it ends the emitters cut and the clones
	burn out.
]]

local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local AbilUtil = Shared:WaitForChild("Abilities"):WaitForChild("Util")
local Assets = require(AbilUtil:WaitForChild("Assets"))
local AbilityConfigs = require(game:GetService("ReplicatedStorage").Scripts.Abilities)
local Karts = require(AbilUtil:WaitForChild("Karts"))
local Types = require(Shared:WaitForChild("Kart"):WaitForChild("Types"))
local VfxGate = require(script.Parent:WaitForChild("VfxGate"))

local NitroFlames = {}

export type Handle = { detach: () -> () }

-- Left + right exhaust mounts on the kart (authored attachments, named per the model).
local MOUNTS = { "PipeLeft", "PipeRight" }
local SPECTATOR_RATE = 0.6 -- lighter emission on other players' karts
-- A drift is a charge, not a boost: the same flames run as a small steady jet. Rate stays
-- near full (a thinned rate spatters instead of burning) and the size does the shrinking.
local DRIFT_RATE = 0.9
local DRIFT_SIZE = 0.4
local DRIFT_MIN_SPEED = 5
-- A boost landing this soon after a drift IS that drift's release, so it wears the tier's
-- colour instead of the skin's.
local RELEASE_WINDOW = 0.35

-- Charge-tier ramps (warm white -> blue -> orange -> pink). Written straight onto the
-- emitters (not through recolourVFX) so a tier step is a live recolour of a flame that
-- never stops burning.
local DRIFT_TINTS: { [number]: { Color3 } } = {
	[0] = { Color3.fromRGB(255, 245, 215), Color3.fromRGB(255, 190, 90) },
	[1] = { Color3.fromRGB(190, 225, 255), Color3.fromRGB(60, 120, 255) },
	[2] = { Color3.fromRGB(255, 220, 150), Color3.fromRGB(255, 110, 20) },
	[3] = { Color3.fromRGB(255, 200, 255), Color3.fromRGB(200, 50, 255) },
}
-- The release burst: the same hue pushed hot, so the payoff colour still says which tier
-- you banked. Tier 0 releases nothing, so it has no entry and the skin's flames stand.
local RELEASE_TINTS: { [number]: { Color3 } } = {
	[1] = { Color3.fromRGB(235, 250, 255), Color3.fromRGB(40, 140, 255), Color3.fromRGB(20, 60, 200) },
	[2] = { Color3.fromRGB(255, 250, 220), Color3.fromRGB(255, 140, 30), Color3.fromRGB(210, 60, 0) },
	[3] = { Color3.fromRGB(255, 235, 255), Color3.fromRGB(225, 70, 255), Color3.fromRGB(140, 20, 210) },
}

type Emitter = { pe: ParticleEmitter, rate: number, size: NumberSequence }

local function scaleSeq(seq: NumberSequence, k: number): NumberSequence
	local kps = {}
	for _, kp in seq.Keypoints do
		table.insert(kps, NumberSequenceKeypoint.new(kp.Time, kp.Value * k, kp.Envelope * k))
	end
	return NumberSequence.new(kps)
end

-- Which VFX part to mount, and how to tint it. An AUTHORED pack (VFX/<SkinId>) wins outright;
-- otherwise the skin is a COLOUR over the shared DefaultNitro pack, taken from the palette the
-- ability owns. Same resolution the garage Preview runs, so the two can't drift apart.
local function resolveFlames(skin: string?): (string, { Color3 }?)
	if skin and #skin > 0 and Assets.has("NitroBoost", "VFX/" .. skin) then
		return skin, nil
	end
	local palette = AbilityConfigs.get("NitroBoost")
	palette = palette and palette.Config and palette.Config.FlamePalette
	return "DefaultNitro", if skin and palette then palette[skin] else nil
end

local function scrub(part: BasePart)
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Massless = true
end

-- Clone the nitro VFX onto one mount, welded so it rides the kart. Pushes the clone into
-- `roots` and every emitter (with its authored rate/size, the baseline the caller scales
-- from) into `emitters`.
local function mountNitro(
	kart: Model,
	body: BasePart,
	mountName: string,
	vfxName: string,
	roots: { Instance },
	emitters: { Emitter },
	tint: { Color3 }?
)
	local clone = Assets.get("NitroBoost", "VFX/" .. vfxName)
	if not clone then
		return
	end
	if tint then
		Assets.recolourVFX(clone, tint)
	end
	clone.Name = "_NitroFX"

	-- Position the flame at the kart's real pipe attachment (authored at the rear, +X), falling
	-- back to the Models/Default offset, then a rough rear-corner offset. Orientation is NOT taken
	-- from those attachments: every pipe attachment is authored Look=-Z while kart forward is local
	-- -X (MathUtil.forwardFromYaw), so a raw body.CFrame*offset vents the Back-emitting flames out
	-- the side. Instead aim the clone's front (-Z) down the kart's forward, so Back fires out the rear.
	local pos: Vector3
	local kmount = kart:FindFirstChild(mountName, true)
	if kmount and kmount:IsA("Attachment") then
		pos = kmount.WorldPosition
	else
		local offsetAtt = Assets.get("NitroBoost", "Models/Default/" .. mountName)
		if offsetAtt and offsetAtt:IsA("Attachment") then
			pos = (body.CFrame * offsetAtt.CFrame).Position
			offsetAtt:Destroy()
		else
			if offsetAtt then
				offsetAtt:Destroy()
			end
			local sideSign = if mountName == "PipeLeft" then -1 else 1
			pos = (body.CFrame * CFrame.new(5, -1.5, sideSign * 1.5)).Position
		end
	end
	local placeCF = CFrame.lookAt(pos, pos - body.CFrame.RightVector, body.CFrame.UpVector)

	-- Weld to the body so it rides the kart, parented under the body.
	if clone:IsA("BasePart") then
		scrub(clone)
		clone.Transparency = 1 -- the VFX root is just an emitter carrier (authored as a solid block)
		clone.Anchored = false
		clone.CFrame = placeCF
		local w = Instance.new("WeldConstraint")
		w.Part0 = body
		w.Part1 = clone
		w.Parent = clone
		clone.Parent = body
	elseif clone:IsA("Attachment") then
		clone.Parent = body
		clone.WorldCFrame = placeCF
	else
		clone.Parent = body
	end

	if clone:IsA("ParticleEmitter") then
		table.insert(emitters, { pe = clone, rate = clone.Rate, size = clone.Size })
	end
	for _, d in clone:GetDescendants() do
		if d:IsA("BasePart") then
			scrub(d)
		elseif d:IsA("ParticleEmitter") then
			table.insert(emitters, { pe = d, rate = d.Rate, size = d.Size })
		end
	end
	table.insert(roots, clone)
end

function NitroFlames.attach(kartModel: Model, state: Types.KartState, isSelf: boolean): Handle
	local vfxName, tint = resolveFlames(Karts.getSkin(kartModel, "NitroBoost"))
	local baseRate = if isSelf then 1 else SPECTATOR_RATE
	-- nil = nothing burning; "boost" = a live boost; "drift" = the charge jet. A tier step
	-- recolours in place rather than re-mounting, so the drift flame never breaks.
	local activeKind: string? = nil
	local activeTier = -1
	local roots: { Instance } = {}
	local emitters: { Emitter } = {}
	-- Tier being charged and when it was last seen, so a boost that lands inside
	-- RELEASE_WINDOW knows which drift released it.
	local lastDriftTier = 0
	local lastDriftAt = -math.huge

	local function tintDrift(tier: number)
		local ramp = DRIFT_TINTS[tier] or DRIFT_TINTS[0]
		local seq = ColorSequence.new(ramp[1], ramp[2])
		for _, e in emitters do
			e.pe.Color = seq
		end
	end

	local function startFlames(kind: string, tier: number)
		local body = Karts.getBody(kartModel)
		if not body then
			return
		end
		roots, emitters = {}, {}
		local colours = tint
		if kind == "boost" and (os.clock() - lastDriftAt) <= RELEASE_WINDOW then
			colours = RELEASE_TINTS[lastDriftTier] or tint
		end
		for _, name in MOUNTS do
			mountNitro(kartModel, body, name, vfxName, roots, emitters, if kind == "drift" then nil else colours)
		end
		if #roots == 0 then
			return
		end
		local rate = if kind == "drift" then baseRate * DRIFT_RATE else baseRate
		for _, e in emitters do
			if rate ~= 1 then
				e.pe.Rate = e.rate * rate
			end
			if kind == "drift" then
				e.pe.Size = scaleSeq(e.size, DRIFT_SIZE)
			end
		end
		if kind == "drift" then
			tintDrift(tier)
		end
		activeKind, activeTier = kind, tier
	end

	local function stopFlames()
		if not activeKind then
			return
		end
		activeKind, activeTier = nil, -1
		emitters = {}
		-- Cut emission and let the live particles burn out before freeing the clone.
		for _, r in roots do
			if r.Parent then
				if r:IsA("ParticleEmitter") then
					(r :: any).Enabled = false
				end
				for _, d in r:GetDescendants() do
					if d:IsA("ParticleEmitter") then
						d.Enabled = false
					end
				end
				Debris:AddItem(r, 1.2)
			end
		end
		roots = {}
	end

	local conn = RunService.Heartbeat:Connect(function()
		if not kartModel.Parent then
			stopFlames()
			return
		end
		-- Cross-layer kart (another match): cut its flames so they don't leak.
		if VfxGate.suppressed(kartModel) then
			stopFlames()
			return
		end

		local tier = math.clamp(state.driftTier or 0, 0, 3)
		local wantKind: string?
		if (state.boostTimer or 0) > 0 then
			wantKind = "boost"
		elseif state.drift and state.onGround and math.abs(state.velocity) > DRIFT_MIN_SPEED then
			wantKind = "drift"
			lastDriftTier = tier
			lastDriftAt = os.clock()
		end

		if wantKind == activeKind then
			if wantKind == "drift" and tier ~= activeTier then
				tintDrift(tier)
				activeTier = tier
			end
			return
		end
		stopFlames()
		if wantKind then
			startFlames(wantKind, tier)
		end
	end)

	local bound = true
	local function detach()
		if not bound then
			return
		end
		bound = false
		conn:Disconnect()
		stopFlames()
	end
	return { detach = detach }
end

return NitroFlames
