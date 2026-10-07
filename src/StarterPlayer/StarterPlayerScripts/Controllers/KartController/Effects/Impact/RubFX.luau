--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: RubFX
--[[ Sustained scrape while this kart leans on another (state.rubIntensity). The continuous
	counterpart to CollisionFX: that one bursts on a hit, this one holds for as long as the
	paint-trade lasts, so a soft contact is felt without a thud per tick. ]]

local KartController = script:FindFirstAncestor("KartController")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local SoundKit = Import("Scripts/SoundKit")
local VfxGate = require(KartController.Effects.VfxGate)

local RubFX = {}

export type Handle = {
	set: (intensity: number) -> (),
	detach: () -> (),
}

local MAX_VOLUME = 0.18
-- A light lean is silent: the scrape only starts past this intensity, then ramps from 0.
local AUDIBLE_FROM = 0.35
local REMOTE_VOLUME_SCALE = 0.4
local MAX_RATE = 26
-- Hold the level briefly past the last rubbing tick: contact strobes on and off as the two
-- hulls breathe against each other, and following it raw makes one long lean stutter.
local RELEASE_PER_SEC = 3.5
local PITCH_MIN = 0.85
local PITCH_MAX = 1.15

function RubFX.attach(kartModel: Model): Handle
	local body = kartModel:FindFirstChild("Body") :: BasePart?
	if not body then
		return { set = function() end, detach = function() end }
	end

	local sparks = Instance.new("ParticleEmitter")
	sparks.Name = "_rubSparks"
	sparks.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 245, 200)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(200, 90, 20)),
	})
	sparks.LightEmission = 1
	sparks.Lifetime = NumberRange.new(0.15, 0.3)
	sparks.Rate = 0
	sparks.Speed = NumberRange.new(10, 22)
	sparks.SpreadAngle = Vector2.new(140, 140)
	sparks.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1.1),
		NumberSequenceKeypoint.new(1, 0.05),
	})
	sparks.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.15),
		NumberSequenceKeypoint.new(1, 1),
	})
	sparks.Acceleration = Vector3.new(0, -30, 0)
	sparks.Drag = 4
	sparks.Parent = body

	local sound: Sound = SoundKit.get("Car Scrape") or SoundKit.fromId("rbxassetid://111539387147437")
	sound.Name = "_rubSfx"
	sound.Looped = true
	sound.Volume = 0
	sound.RollOffMaxDistance = 160
	sound.RollOffMinDistance = 25
	sound.Parent = body
	local own = kartModel:GetAttribute("OwnerUserId") == game:GetService("Players").LocalPlayer.UserId
	local volumeScale = if own then 1 else REMOTE_VOLUME_SCALE

	local level = 0
	local lastAt = os.clock()

	local function set(intensity: number)
		local now = os.clock()
		local dt = math.max(0, now - lastAt)
		lastAt = now

		local target = math.clamp(intensity, 0, 1)
		if VfxGate.suppressed(kartModel) then
			target = 0
		else
			local cloakUntil = kartModel:GetAttribute("Effect_Cloak_Until")
			if typeof(cloakUntil) == "number" and workspace:GetServerTimeNow() <= cloakUntil then
				target = 0
			end
		end

		if target >= level then
			level = target
		else
			level = math.max(target, level - RELEASE_PER_SEC * dt)
		end

		if not body or not body.Parent then return end
		if level <= 0.01 then
			sparks.Rate = 0
			if sound.IsPlaying then sound:Stop() end
			return
		end
		sparks.Rate = MAX_RATE * level
		local audible = math.clamp((level - AUDIBLE_FROM) / (1 - AUDIBLE_FROM), 0, 1)
		if audible <= 0 then
			if sound.IsPlaying then sound:Stop() end
			return
		end
		sound.Volume = MAX_VOLUME * audible * volumeScale
		sound.PlaybackSpeed = PITCH_MIN + (PITCH_MAX - PITCH_MIN) * level
		if not sound.IsPlaying then sound:Play() end
	end

	local detached = false
	local function detach()
		if detached then return end
		detached = true
		sparks:Destroy()
		sound:Destroy()
	end

	return { set = set, detach = detach }
end

return RubFX
