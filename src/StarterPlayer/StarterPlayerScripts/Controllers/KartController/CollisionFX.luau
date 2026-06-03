--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: CollisionFX
--[[
	One-shot spark / smoke burst fired when this kart contacts another.
	Same module is attached on driver side (fires from local
	state.collidedThisTick) and spectator side (fires from collision
	flag in KartPoseBroadcast), so both viewer's effects match.

	Particle emitter is created in code, attached to Body, set to
	non-emitting. Trigger calls Emit(N) for a single burst. No
	per-frame state machine, no replication.
]]

local CollisionFX = {}

export type Handle = {
	trigger: () -> (),
	detach: () -> (),
}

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
		print(string.format("[CollisionFX] attach OK for %s (Body=%s)", kartModel.Name, body.Name))
	end

	-- Bright yellow-orange spark burst. No explicit Texture so we use
	-- Roblox's default (known-renders) rather than an asset URI that
	-- might silently 404 to invisible.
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

	-- Big grey smoke puff for visible mass / impact feel.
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

	-- Audible thud — short, only present on local triggers (server
	-- replicates the broadcast so both sides hear it locally).
	local sound = Instance.new("Sound")
	sound.Name = "_collisionSfx"
	sound.SoundId = "rbxassetid://138081500"  -- generic impact thud
	sound.Volume = 0.6
	sound.RollOffMaxDistance = 120
	sound.RollOffMinDistance = 8
	sound.Parent = body

	-- Throttle: 1.2s — at racing speeds you can rack up multiple
	-- collisions per second when bumping aggressively. Without this the
	-- particle burst + thud sound stack into a continuous mess. Long
	-- cooldown reads each "encounter" as one event, not a string of
	-- micro-bumps.
	local COOLDOWN_S = 1.2
	local lastTriggered = 0

	local function trigger()
		-- A cloaked (invisible) kart must not emit collision sparks/smoke/thud —
		-- that would reveal its position to opponents. Synced clock matches the
		-- Effect_Cloak_Until stamp (Effects.luau).
		local cloakUntil = kartModel:GetAttribute("Effect_Cloak_Until")
		if typeof(cloakUntil) == "number" and workspace:GetServerTimeNow() <= cloakUntil then
			return
		end
		local now = os.clock()
		local sinceLast = now - lastTriggered
		if sinceLast < COOLDOWN_S then
			if logOn() then
				print(string.format("[CollisionFX] trigger() SKIPPED (cooldown, %.2fs since last)", sinceLast))
			end
			return
		end
		lastTriggered = now
		if not body or not body.Parent then
			if logOn() then
				print("[CollisionFX] trigger() SKIPPED — body unparented")
			end
			return
		end
		sparks:Emit(40)
		smoke:Emit(15)
		sound:Play()
		if logOn() then
			print(string.format(
				"[CollisionFX] trigger() FIRED on %s at (%.1f, %.1f, %.1f)",
				kartModel.Name, body.Position.X, body.Position.Y, body.Position.Z))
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
