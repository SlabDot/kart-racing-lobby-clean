--!strict
--@title: Abilities.Jump

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")

local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))
local MathUtil = require(script.Parent.Parent.Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local KartAnim = require(script.Parent.Parent.Kart:WaitForChild("KartAnim"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))

local DUST_COLOR = Color3.fromRGB(220, 210, 180)
local PUFF_COLOR = Color3.fromRGB(250, 250, 250)
local SPRING_COLOR = Color3.fromRGB(255, 90, 160)

local CONFIG = {
	JumpImpulse = 82,
	ForwardKick = 1.0,
	JumpLaunch = 60,
	LateralBias = 0.55,
	HangGravityScale = 1.45,
	AirControl = 0.1,
	AirControlSideways = 2.2,
	SidewaysSpeedMult = 1.4,
	SidewaysImpulseBonus = 28,
	SidewaysGravity = 0.85,
	JumpBoostMult = 1.3,
	JumpBoostRefMag = 15,
	JumpBoostHold = 1.5,
	MaxJumpImpulse = 125,
	MaxLaunchSpeed = 150,
	AirSafetyCap = 8.0,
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

local function pogoSpring(groundPos: Vector3)
	local coil = Instance.new("Part")
	coil.Name = "JumpPogo"
	coil.Shape = Enum.PartType.Cylinder
	coil.Material = Enum.Material.Neon
	coil.Color = SPRING_COLOR
	coil.Transparency = 0.1
	coil.CanCollide = false
	coil.CanQuery = false
	coil.CanTouch = false
	coil.Anchored = true
	local START_H, FAT = 0.6, 2.4
	coil.Size = Vector3.new(START_H, FAT, FAT)
	coil.CFrame = CFrame.new(groundPos + Vector3.new(0, START_H / 2, 0))
		* CFrame.Angles(0, 0, math.rad(90))
	coil.Parent = MatchScene.localVfxParent()

	local EXT_H, THIN = 7, 1.0
	TweenService:Create(coil, TweenInfo.new(0.12, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
		Size = Vector3.new(EXT_H, THIN, THIN),
		CFrame = CFrame.new(groundPos + Vector3.new(0, EXT_H / 2, 0)) * CFrame.Angles(0, 0, math.rad(90)),
	}):Play()

	task.delay(0.16, function()
		if not coil.Parent then return end
		TweenService:Create(coil, TweenInfo.new(0.28, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			Size = Vector3.new(0.4, FAT, FAT),
			CFrame = CFrame.new(groundPos + Vector3.new(0, 0.2, 0)) * CFrame.Angles(0, 0, math.rad(90)),
			Transparency = 1,
		}):Play()
	end)

	Debris:AddItem(coil, 0.8)
end

local function dustPuff(pos: Vector3)
	local part = Instance.new("Part")
	part.Shape = Enum.PartType.Ball
	part.Size = Vector3.new(2, 2, 2)
	part.Material = Enum.Material.SmoothPlastic
	part.Color = PUFF_COLOR
	part.Transparency = 0.3
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CFrame = CFrame.new(pos)
	part.Parent = MatchScene.localVfxParent()

	local att = Instance.new("Attachment")
	att.Parent = part
	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/smoke_main.dds"
	pe.Color = ColorSequence.new(DUST_COLOR)
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.2),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(0.4, 0.7)
	pe.Rate = 0
	pe.Size = NumberSequence.new(1.2, 3)
	pe.Speed = NumberRange.new(3, 7)
	pe.SpreadAngle = Vector2.new(180, 180)
	pe.Parent = att
	pe:Emit(18)

	TweenService:Create(part, TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.new(5, 1, 5),
		Transparency = 1,
	}):Play()

	Debris:AddItem(part, 1.5)
end

return Runtime.compile({
	Id = "Jump",
	Name = "Jump",
	Icon = "⤴️",
	Description = "Spring-loaded pogo hop — boing over bumps and short walls.",
	Cooldown = CONFIG.Cooldown,
	Shape = "self",

	Preview = function(kart, kit, ctx)
		kit.lean(8, 0, 0.14, 0)
		task.delay(0.28, function()
			kit.bounce(13, 3, 1.1)
			kit.sound("Boing")
			if not kit.vfx("LaunchPuff", "ground") then
				kit.ring(DUST_COLOR, 1, 9, 0.45)
				task.delay(0.08, function()
					kit.ring(SPRING_COLOR, 0.7, 6, 0.35)
				end)
			end
		end)
	end,

	Steps = {
		-- One driver step — the only legal way to mutate the caster's predicted KartState.
		{
			prim = "apply",
			on = "driver",
			fn = function(state: Types.KartState)
				state.position = state.position + Vector3.new(0, 4, 0)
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

				state.verticalVel = math.min(
					(JUMP_IMPULSE + (if sideways then SIDEWAYS_IMPULSE_BONUS else 0)) * boostMul,
					MAX_JUMP_IMPULSE
				)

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
				state.gravityScale = if sideways then SIDEWAYS_GRAVITY else HANG_GRAVITY_SCALE
				state.gravityScaleUntil = os.clock() + AIR_SAFETY_CAP
				state.airControl = if sideways then AIR_CONTROL_SIDEWAYS else AIR_CONTROL
				state.airControlUntil = os.clock() + AIR_SAFETY_CAP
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
		local groundPos = body.Position - Vector3.new(0, 1.5, 0)

		pogoSpring(groundPos)
		if not Assets.spawnVFX("Jump", "LaunchPuff", workspace, CFrame.new(groundPos), 1.5, skinId) then
			dustPuff(groundPos)
			VFX.burstRing(groundPos, DUST_COLOR, 1, 8, 0.45)
			task.delay(0.08, function()
				VFX.burstRing(groundPos, SPRING_COLOR, 0.7, 6, 0.35)
			end)
		end

		Assets.playSound("Jump", "Boing", body, 0.8, skinId)
	end,
})
