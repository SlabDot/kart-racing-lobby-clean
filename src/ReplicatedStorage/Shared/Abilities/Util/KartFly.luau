--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: Abilities.Util.KartFly
--[[@description:
	Admin "fly" mode as a self-contained Effects kind (the documented Effects.register
	extension point). The server stamps Effect_Fly_Speed / Effect_Fly_Until on a kart
	Model; those attributes replicate to the OWNER client, whose OwnKartView already
	calls Effects.apply(state, kartModel, stats) once per fixed sim tick — which now
	pumps this kind too.

	While the Fly window is live, the kind OVERRIDES the integrator's output for that
	tick: Effects.apply runs AFTER Tick.run in OwnKartView.fixedStep, so we simply
	rewrite state.position / state.yaw and clobber the velocity + airborne fields the
	grounded/airborne branches just touched. Net effect: gravity, ground-snap and the
	normal drive model are all bypassed and the kart moves freely from raw WASD +
	Space/Shift at the stamped speed (up/down included). No edits to the sim core.

	Key map (read off state.input, the live held input the tick stashes):
	  throttle (W) = forward,  brake (S) = back,  steer (A/D) = yaw turn,
	  slow (Space) = up,       drift (Shift) = down.

	Require this module ONCE on the owner client (KartFlyFX.start does it) so the kind
	is registered into that process's Effects.apply loop. Requiring it on the server is
	harmless (the kind just never fires there); the server only ever calls the stamp
	helpers below.

	EXPLOIT RISK: see the README block at the bottom of stamp().
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Kart = Shared:WaitForChild("Kart")
local MathUtil = require(Kart:WaitForChild("MathUtil"))

local Effects = require(script.Parent:WaitForChild("Effects"))

local KartFly = {}

-- Yaw turn rate while flying (rad/sec) at full steer. Independent of the drive
-- model so flying steers crisply regardless of the kart's ground handling stats.
local FLY_YAW_RATE = math.rad(150)
-- Vertical move speed is the horizontal speed scaled by this (a hair slower up/down
-- so altitude control feels deliberate, not twitchy).
local FLY_VERTICAL_SCALE = 0.85
-- Hard ceiling on the stamped speed so a spoofed/huge amount can't fling the kart
-- across the map in one tick (also clamped server-side; defence in depth).
local FLY_MAX_SPEED = 600

local registered = false

-- Register the Fly kind into THIS process's Effects loop. Idempotent so multiple
-- requires (client controllers) don't double-register.
function KartFly.register()
	if registered then return end
	registered = true
	Effects.register({
		name = "Fly",
		order = 25, -- before Boost(30)/Slow(40): we fully own the pose, so their
		            -- velocity tweaks this tick are moot once we clobber below.
		attrs = { "Effect_Fly_Speed", "Effect_Fly_Until" },
		apply = function(state: any, kartModel: Model, stats: any)
			local speed = kartModel:GetAttribute("Effect_Fly_Speed")
			local until_ = kartModel:GetAttribute("Effect_Fly_Until")
			if typeof(speed) ~= "number" or typeof(until_) ~= "number" then return end
			if workspace:GetServerTimeNow() > until_ then
				Effects.clear(kartModel, "Fly")
				return
			end
			speed = math.clamp(speed, 0, FLY_MAX_SPEED)

			local input = state.input
			local steer = if input then input.steer or 0 else 0
			local throttle = if input then input.throttle == true else false
			local brake = if input then input.brake == true else false
			local up = if input then input.slow == true else false   -- Space
			local down = if input then input.drift == true else false -- Shift

			local dt = stats.FixedDt

			-- Free-look yaw: A/D rotate the heading directly (no momentum, no
			-- auto-centre fight — flying is a direct-control mode).
			state.yaw = state.yaw - steer * FLY_YAW_RATE * dt

			-- Planar move along the (new) heading from throttle/brake.
			local fwd = MathUtil.forwardFromYaw(state.yaw)
			local drive = (if throttle then 1 else 0) - (if brake then 1 else 0)
			local vertical = (if up then 1 else 0) - (if down then 1 else 0)

			local delta = Vector3.new(
				fwd.X * drive * speed * dt,
				vertical * speed * FLY_VERTICAL_SCALE * dt,
				fwd.Z * drive * speed * dt
			)
			state.position = state.position + delta

			-- Clobber everything the integrator's branch wrote this tick so it can't
			-- pull the kart back to the ground or re-apply gravity next tick.
			state.velocity = 0
			state.verticalVel = 0
			state.airHorizontalVel = nil
			state.onGround = false
			state.drift = false
			state.driftDir = 0
			state.driftCharge = 0
			state.driftTier = 0
			state.boostTimer = 0
			state.boostMagnitude = 0
			-- Keep the chassis-render spring pinned at the flown Y so the render
			-- suspension (OwnKartView) doesn't lag/snap while airborne-by-fiat.
			state.chassisY = state.position.Y
			state.chassisYVel = 0
		end,
	})
end

-- Server stamp: turn fly mode ON for `durationSec` at `speed` studs/sec. Re-stamp
-- (longer than the keep-alive interval) to HOLD it on; see AdminActions' keep-alive
-- loop. clearImmunity not needed — fly is a self-buff, not a hostile effect.
function KartFly.start(kart: Model, speed: number, durationSec: number)
	kart:SetAttribute("Effect_Fly_Speed", math.clamp(speed, 0, FLY_MAX_SPEED))
	kart:SetAttribute("Effect_Fly_Until", workspace:GetServerTimeNow() + durationSec)
end

-- Server stamp: turn fly mode OFF immediately (drops the kart; gravity resumes next
-- tick because the kind stops clobbering verticalVel/onGround).
function KartFly.stop(kart: Model)
	Effects.clear(kart, "Fly")
end

KartFly.MAX_SPEED = FLY_MAX_SPEED

return KartFly
