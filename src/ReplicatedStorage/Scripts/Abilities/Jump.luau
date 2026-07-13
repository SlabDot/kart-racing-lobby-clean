--!strict
--@title: Abilities.Jump

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))
local MathUtil = require(script.Parent.Parent.Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local KartAnim = require(script.Parent.Parent.Kart:WaitForChild("KartAnim"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))

local CONFIG = {
	JumpImpulse = 110,
	ForwardKick = 1.0,
	JumpLaunch = 60,
	LateralBias = 0.55,
	HangGravityScale = 1.45,
	AirControl = 0.1,
	AirControlSideways = 2.2,
	SidewaysSpeedMult = 1.4,
	SidewaysImpulseBonus = 32,
	SidewaysGravity = 0.85,
	JumpBoostMult = 1.3,
	JumpBoostRefMag = 15,
	JumpBoostHold = 1.5,
	MaxJumpImpulse = 165,
	MaxLaunchSpeed = 150,
	AirSafetyCap = 8.0,
	-- Jumping DURING a low-gravity float (BalloonBoost) keeps the float's weak gravity, so the
	-- full JumpImpulse would rocket you skyward (~11x the normal apex). Give a gentle re-hop instead.
	FloatJumpImpulse = 34,
	Cooldown = 3.0,
}

local JUMP_IMPULSE = CONFIG.JumpImpulse
local FORWARD_KICK = CONFIG.ForwardKick
local JUMP_LAUNCH = CONFIG.JumpLaunch
local LATERAL_BIAS = CONFIG.LateralBias
local HANG_GRAVITY_SCALE = CONFIG.HangGravityScale
local AIR_CONTROL = CONFIG.AirControl
local AIR_CONTROL_SIDEWAYS = CONFIG.AirControlSideways
local SIDEWAYS_SPEED_MULT = CONFIG.SidewaysSpeedMult
local SIDEWAYS_IMPULSE_BONUS = CONFIG.SidewaysImpulseBonus
local SIDEWAYS_GRAVITY = CONFIG.SidewaysGravity
local JUMP_BOOST_MULT = CONFIG.JumpBoostMult
local JUMP_BOOST_REF_MAG = CONFIG.JumpBoostRefMag
local JUMP_BOOST_HOLD = CONFIG.JumpBoostHold
local MAX_JUMP_IMPULSE = CONFIG.MaxJumpImpulse
local MAX_LAUNCH_SPEED = CONFIG.MaxLaunchSpeed
local AIR_SAFETY_CAP = CONFIG.AirSafetyCap
local FLOAT_JUMP_IMPULSE = CONFIG.FloatJumpImpulse

return Runtime.compile({
	Id = "Jump",
	Name = "Jump",
	Icon = "⤴️",
	Image = "rbxassetid://130879402622384",
	Description = "Spring-loaded pogo hop — boing over bumps and short walls.",
	Cooldown = CONFIG.Cooldown,
	Shape = "self",

	Preview = function(kart, kit, ctx)
		-- Jump has TWO styles: a straight FORWARD-flip hop, and a SIDEWAYS barrel-roll hop (when you're
		-- steering — higher + arcs out to the side). Show BOTH so the preview isn't a single static hop.
		-- Authored LaunchPuff + Boing only — no code-generated VFX.
		local CROUCH, FLIGHT = 0.22, 0.8

		-- One hop: squat, launch arc with `spin` (an extra CFrame per progress), land. `lateral` arcs it
		-- out to a side and back for the sideways style. Puff + Boing fire at the launch, puff at landing.
		local function hop(apex: number, lateral: number, spin: (number) -> CFrame)
			kit.anim(CROUCH + FLIGHT, function(_, el)
				if el < CROUCH then
					return CFrame.new(0, -math.sin((el / CROUCH) * math.pi) * 1.6, 0)
				end
				local a = (el - CROUCH) / FLIGHT
				local arc = math.sin(a * math.pi)
				return CFrame.new(arc * lateral, arc * apex, 0) * spin(a)
			end)
			task.delay(CROUCH, function()
				kit.sound("Boing", 0.8)
				-- Quick airboost as it launches (same effect as the balloon's, but a single fast burst).
				kit.vfx("Air Up Effect", "center")
				kit.vfx("Wind Effects", "center")
			end)
		end

		-- 1) FORWARD: straight up, one forward flip (pitch about the lateral axis).
		hop(17, 0, function(a)
			return CFrame.Angles(a * math.pi * 2, 0, 0)
		end)
		-- 2) SIDEWAYS: higher, arcs out to the side with a barrel roll (roll about the fore-aft axis).
		task.delay(CROUCH + FLIGHT + 0.18, function()
			hop(14, 7, function(a)
				return CFrame.Angles(0, 0, a * math.pi * 2)
			end)
		end)
	end,

	Steps = {
		-- One driver step — the only legal way to mutate the caster's predicted KartState.
		{
			prim = "apply",
			on = "driver",
			fn = function(state: Types.KartState)
				-- Lift to register airborne, but clamp so the roof can't teleport through a low
				-- ceiling/overhang (the +Y bypasses the collision sweep).
				state.position = state.position + Vector3.new(0, Karts.ceilingClampedLift(state.position, 4), 0)
				state.onGround = false
				state.justLeftGround = true

				local inp = state.input
				local steer = if inp then inp.steer else 0
				local forwardSign = if inp ~= nil and inp.brake and not inp.throttle then -1 else 1
				local drifting = state.drift and state.driftDir ~= 0
				local sideways = not drifting and math.abs(steer) > 0.1
				local boostFrac = math.clamp((state.boostMagnitude or 0) / JUMP_BOOST_REF_MAG, 0, 1)
				local boosted = boostFrac > 0
				local boostMul = 1 + boostFrac * (JUMP_BOOST_MULT - 1)

				-- A floatier gravity window still live = a BalloonBoost float in progress.
				local floatLive = state.gravityScaleUntil ~= nil
					and os.clock() < state.gravityScaleUntil
					and (state.gravityScale or 1) < HANG_GRAVITY_SCALE

				if floatLive then
					-- Under the float's weak gravity, a gentle re-hop already carries far — never
					-- rocket. max() so it still adds lift if the float is already rising.
					state.verticalVel = math.max(state.verticalVel or 0, FLOAT_JUMP_IMPULSE)
				else
					state.verticalVel = math.min(
						(JUMP_IMPULSE + (if sideways then SIDEWAYS_IMPULSE_BONUS else 0)) * boostMul,
						MAX_JUMP_IMPULSE
					)
				end

				local move = MathUtil.forwardFromYaw(state.velDirAngle)
				local rightMove = Vector3.new(-move.Z, 0, move.X)
				local dir = move * forwardSign
				if not drifting then
					dir = dir + rightMove * (steer * LATERAL_BIAS)
				end
				if dir.Magnitude < 1e-3 then dir = move end
				dir = dir.Unit
				local speed = math.min(
					(math.max(state.velocity, 0) * FORWARD_KICK + JUMP_LAUNCH)
						* (if sideways then SIDEWAYS_SPEED_MULT else 1)
						* boostMul,
					MAX_LAUNCH_SPEED
				)
				state.airHorizontalVel = dir * speed

				if sideways and forwardSign > 0 then
					local launchYaw = math.atan2(dir.Z, -dir.X)
					state.yaw = launchYaw
					state.velDirAngle = launchYaw
				end

				if drifting then
					state.jumpFlipPitchDir = 0
					state.jumpFlipRollDir = state.driftDir
				else
					state.jumpFlipPitchDir = forwardSign
					state.jumpFlipRollDir = 0
				end
				-- Don't stomp the balloon's floaty gravity with the jump's heavier one — that would
				-- drop the kart fast for the rest of the balloon time. Keep the floatiest active window.
				local jumpGravity = if sideways then SIDEWAYS_GRAVITY else HANG_GRAVITY_SCALE
				if floatLive then
					-- Leave the balloon's own window untouched so low gravity ends when the balloons pop, not later.
				else
					state.gravityScale = jumpGravity
					state.gravityScaleUntil = os.clock() + AIR_SAFETY_CAP
				end
				-- Same guard for air control: keep the balloon's fuller steer if it's the freer one.
				local jumpAirControl = if sideways then AIR_CONTROL_SIDEWAYS else AIR_CONTROL
				local airLive = state.airControlUntil ~= nil and os.clock() < state.airControlUntil
				if airLive and (state.airControl or 0) > jumpAirControl then
					-- Leave the balloon's own air-control window untouched (ends with the float).
				else
					state.airControl = jumpAirControl
					state.airControlUntil = os.clock() + AIR_SAFETY_CAP
				end
				state.cameraFollowAirUntil = os.clock() + AIR_SAFETY_CAP
				local flipAxis = if (state.jumpFlipRollDir or 0) ~= 0 then "roll" else "pitch"
				local flipDir = if flipAxis == "roll" then state.jumpFlipRollDir else state.jumpFlipPitchDir
				KartAnim.stage(state, { name = "JumpFlip", duration = 1.0, axis = flipAxis, dir = flipDir })
				local chargedDrift = drifting and (state.driftTier or 0) > 0
				if (boosted or chargedDrift) and state.boostTimer < JUMP_BOOST_HOLD then
					state.boostTimer = JUMP_BOOST_HOLD
				end
			end,
		},
	},

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		local skinId = Karts.getSkin(kart, "Jump")
		local groundPos = (Karts.getPos(kart) or body.Position) - Vector3.new(0, 1.5, 0)

		-- Authored VFX only — quick airboost at the launch (same effect as the balloon's, one fast burst).
		local vfxParent = MatchScene.localVfxParent()
	Assets.spawnVFX("Jump", "Air Up Effect", vfxParent, CFrame.new(groundPos), 1.0, skinId)
		Assets.spawnVFX("Jump", "Wind Effects", vfxParent, CFrame.new(groundPos), 1.0, skinId)
		Assets.playSound("Jump", "Boing", body, 0.8, skinId)
	end,
})
