--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: CollisionFX
--[[ One-shot spark/smoke burst when this kart contacts another. Attached on both
	driver (state.collidedThisTick) and spectator (KartPoseBroadcast flag) sides so
	effects match. Emitters created non-emitting; trigger() calls Emit(N). ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local KartController = script:FindFirstAncestor("KartController")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local SoundKit = Import("Scripts/SoundKit")
local Log = Import("Scripts/Log")
local VfxGate = require(KartController.Effects.VfxGate)

local CollisionFX = {}

export type Handle = {
	trigger: (impactSpeed: number?) -> (),
	detach: () -> (),
}

-- Impact loudness ramp: closing speed (studs/s) -> 0..1. SOFT matches Tuning.KartImpactClosing, so a
-- paint-trade is a faint tick and only a near-top-speed ram hits full volume.
local SOFT_IMPACT = 16
local HARD_IMPACT = 120
-- The floor is what an everyday bump sounds like; at 0.08 it read as no sound at all.
local MIN_VOLUME = 0.3
local MAX_VOLUME = 0.9
local VOLUME_CURVE = 1
-- Someone else's collision is ambience, not feedback: quieter, and it fades out sooner.
local REMOTE_VOLUME_SCALE = 0.5
local OWN_ROLLOFF_MIN = 30
local REMOTE_ROLLOFF_MIN = 12
local COOLDOWN_S = 0.5
-- Harder hits play deeper; the jitter keeps repeated bumps from sounding like one clip on loop.
local PITCH_SOFT = 1.12
local PITCH_HARD = 0.85
local PITCH_JITTER = 0.08

local function intensity(impactSpeed: number?): number
	local v = impactSpeed or 0
	if v ~= v then return 0 end
	return math.clamp((v - SOFT_IMPACT) / (HARD_IMPACT - SOFT_IMPACT), 0, 1)
end

function CollisionFX.attach(kartModel: Model): Handle
	local logOn = function()
		return workspace:GetAttribute("Kart_CollisionLog") == true
	end
	local body = kartModel:FindFirstChild("Body") :: BasePart?
	if not body then
		warn(string.format(
			"[CollisionFX] attach FAILED for %s — Body part not found, collision FX disabled for this kart",
			kartModel.Name))
		return {
			trigger = function() end,
			detach = function() end,
		}
	end
	if logOn() then
		Log.printf("[CollisionFX] attach OK for %s (Body=%s)", kartModel.Name, body.Name)
	end

	-- No explicit Texture: Roblox's default renders, an asset URI might 404 invisible.
	local sparks = Instance.new("ParticleEmitter")
	sparks.Name = "_collisionSparks"
	sparks.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 255, 200)),
		ColorSequenceKeypoint.new(0.4, Color3.fromRGB(255, 160, 40)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(180, 60, 0)),
	})
	sparks.LightEmission = 1
	sparks.Lifetime = NumberRange.new(0.35, 0.7)
	sparks.Rate = 0
	sparks.Speed = NumberRange.new(30, 55)
	sparks.SpreadAngle = Vector2.new(180, 180)
	sparks.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 2.5),
		NumberSequenceKeypoint.new(1, 0.1),
	})
	sparks.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(1, 1),
	})
	sparks.Rotation = NumberRange.new(0, 360)
	sparks.RotSpeed = NumberRange.new(-180, 180)
	sparks.Acceleration = Vector3.new(0, -40, 0)
	sparks.Drag = 3
	sparks.Parent = body

	local smoke = Instance.new("ParticleEmitter")
	smoke.Name = "_collisionSmoke"
	smoke.Color = ColorSequence.new(Color3.fromRGB(200, 200, 200))
	smoke.LightEmission = 0.1
	smoke.Lifetime = NumberRange.new(0.5, 0.9)
	smoke.Rate = 0
	smoke.Speed = NumberRange.new(8, 16)
	smoke.SpreadAngle = Vector2.new(80, 80)
	smoke.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(0.6, 5),
		NumberSequenceKeypoint.new(1, 7),
	})
	smoke.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.1),
		NumberSequenceKeypoint.new(1, 1),
	})
	smoke.Drag = 2
	smoke.Parent = body

	-- Impact thud from the library ("Car Bump"); keep the old id as a fallback so
	-- collisions still sound if the library hasn't been authored yet.
	local sound: Sound = SoundKit.get("Car Bump") or SoundKit.fromId("")
	if sound.SoundId == "" then
		sound.SoundId = "rbxassetid://138081500"
	end
	sound.Name = "_collisionSfx"
	sound.RollOffMaxDistance = 200
	local own = kartModel:GetAttribute("OwnerUserId") == game:GetService("Players").LocalPlayer.UserId
	sound.RollOffMinDistance = if own then OWN_ROLLOFF_MIN else REMOTE_ROLLOFF_MIN
	local volumeScale = if own then 1 else REMOTE_VOLUME_SCALE
	sound.Parent = body

	local lastTriggered = 0

	local function trigger(impactSpeed: number?)
		-- Cross-layer kart (another match): no burst, it's not on our track.
		if VfxGate.suppressed(kartModel) then
			return
		end
		-- A cloaked kart must not emit FX or it reveals its position to opponents.
		local cloakUntil = kartModel:GetAttribute("Effect_Cloak_Until")
		if typeof(cloakUntil) == "number" and workspace:GetServerTimeNow() <= cloakUntil then
			return
		end
		local now = os.clock()
		local sinceLast = now - lastTriggered
		if sinceLast < COOLDOWN_S then
			if logOn() then
				Log.printf("[CollisionFX] trigger() SKIPPED (cooldown, %.2fs since last)", sinceLast)
			end
			return
		end
		lastTriggered = now
		if not body or not body.Parent then
			if logOn() then
				Log.print("[CollisionFX] trigger() SKIPPED — body unparented")
			end
			return
		end
		local t = intensity(impactSpeed)
		sparks:Emit(math.floor(10 + 30 * t))
		smoke:Emit(math.floor(4 + 11 * t))
		sound.Volume = (MIN_VOLUME + (MAX_VOLUME - MIN_VOLUME) * t ^ VOLUME_CURVE) * volumeScale
		sound.PlaybackSpeed = (PITCH_SOFT + (PITCH_HARD - PITCH_SOFT) * t) * (1 + (math.random() - 0.5) * PITCH_JITTER)
		sound:Play()
		if logOn() then
			Log.printf(
				"[CollisionFX] trigger(impact=%.1f, t=%.2f) FIRED on %s at (%.1f, %.1f, %.1f)",
				impactSpeed or 0, t, kartModel.Name, body.Position.X, body.Position.Y, body.Position.Z)
		end
	end

	local detached = false
	local function detach()
		if detached then return end
		detached = true
		if sparks then sparks:Destroy() end
		if smoke then smoke:Destroy() end
		if sound then sound:Destroy() end
	end

	return {
		trigger = trigger,
		detach = detach,
	}
end

return CollisionFX
