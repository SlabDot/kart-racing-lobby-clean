--!strict
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")

local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))

local DUST_COLOR = Color3.fromRGB(220, 210, 180)
local PUFF_COLOR = Color3.fromRGB(250, 250, 250)
local SPRING_COLOR = Color3.fromRGB(255, 90, 160)

-- Tuning. A real JUMP, not a balloon glide: a punchy pop, HEAVIER-than-normal
-- gravity so it crests quickly and drops back fast (committed ballistic arc),
-- and barely any air steer so you commit to the hop instead of piloting it.
-- Momentum is preserved (nudged forward a hair) so it reads as a hop FORWARD.
local JUMP_IMPULSE = 82 -- punchy pop
local FORWARD_KICK = 1.0 -- carry current speed 1:1 (don't amplify it -- it's ballistic, no air drag)
-- Flat launch speed along your TRAVEL direction (the way you're going), so the
-- hop leaps forward even from a standstill instead of going straight up.
local JUMP_LAUNCH = 60
-- How much A/D LEANS the jump off your travel line. < 1 so steering only angles
-- the leap (W+A = a forward-left diagonal); it never becomes a pure sideways hop.
local LATERAL_BIAS = 0.55
-- > 1 = stronger than ground gravity: snappy rise, fast fall, no float. This
-- is the main thing that makes Jump feel like a jump and not the balloons.
local HANG_GRAVITY_SCALE = 1.45
local AIR_CONTROL = 0.1 -- straight jump: committed, almost no mid-air steer
-- A LEANED (A/D) jump is the skill move: it leaps the way you're going but
-- bigger, faster, floatier and WAY more steerable -- a long controllable
-- glide-dodge. The straight jump stays a snappy committed hop.
local AIR_CONTROL_SIDEWAYS = 2.2 -- well past ground-feel: steering visibly drags your momentum mid-air
local SIDEWAYS_SPEED_MULT = 1.4 -- faster/farther horizontal launch
local SIDEWAYS_IMPULSE_BONUS = 28 -- noticeably higher pop
local SIDEWAYS_GRAVITY = 0.85 -- floatier = goes up more + hangs
-- Jumping WITH a boost active (drift-release nitro / NitroBoost / panel) is a
-- SUPER jump: amplified height + distance, and we hold the boost alive so the
-- nitro pipe flames keep burning through the whole hop (NitroFlames lights off
-- boostTimer > 0).
local JUMP_BOOST_MULT = 1.3 -- amplification at a FULL boost
local JUMP_BOOST_REF_MAG = 15 -- boost magnitude that earns the full amplification
local JUMP_BOOST_HOLD = 1.5 -- seconds of boost/flames kept alive into the jump
-- HARD CEILINGS. The sideways and boost multipliers (and your current speed)
-- could otherwise COMPOUND into a launch to the moon -- this is what made a
-- post-drift / NitroBoost jump fling you absurdly. Everything is clamped here
-- regardless of how it was built up.
local MAX_JUMP_IMPULSE = 125 -- vertical ceiling (raised so the higher sideways pop isn't clipped)
local MAX_LAUNCH_SPEED = 150 -- horizontal ceiling
-- The air-float modifiers run UNTIL LANDING, not on a timer: the integrator
-- clears gravityScale / airControl / cameraFollowAir on the airborne->grounded
-- edge (Integrator ~1366). So we set these deadlines to a generous backstop the
-- hop can't outlast (covers any reachable hang time); touchdown is the real
-- terminator. The cap only matters if the kart somehow never lands (fell off
-- the map, etc.), where respawn takes over anyway.
local AIR_SAFETY_CAP = 8.0

-- The gag: a pogo coil that SPROINGs out of the ground at the kart's
-- wheels. Starts squashed + fat, snaps tall + thin (the "launch"), then
-- recoils and vanishes. Purely cosmetic, anchored at the ground, never
-- touches physics.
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
	-- Cylinder's length is its local X, so stand it upright with a roll.
	-- Start compressed: short and fat, sitting on the ground.
	local START_H, FAT = 0.6, 2.4
	coil.Size = Vector3.new(START_H, FAT, FAT)
	coil.CFrame = CFrame.new(groundPos + Vector3.new(0, START_H / 2, 0))
		* CFrame.Angles(0, 0, math.rad(90))
	coil.Parent = workspace

	-- SPROING out: snap tall and skinny.
	local EXT_H, THIN = 7, 1.0
	TweenService:Create(coil, TweenInfo.new(0.12, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
		Size = Vector3.new(EXT_H, THIN, THIN),
		CFrame = CFrame.new(groundPos + Vector3.new(0, EXT_H / 2, 0)) * CFrame.Angles(0, 0, math.rad(90)),
	}):Play()

	-- ...then recoil back down and fade, leaving the kart in the air.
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
	part.Parent = workspace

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

	local game_TweenService = game:GetService("TweenService")
	game_TweenService:Create(part, TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.new(5, 1, 5),
		Transparency = 1,
	}):Play()

	Debris:AddItem(part, 1.5)
end

return {
	Id = "Jump",
	Name = "Jump",
	Icon = "⤴️",
	Description = "Spring-loaded pogo hop — boing over bumps and short walls.",
	Cooldown = 3.0,
	Apply = function(state: Types.KartState)
		-- Lift the kart a few studs FIRST so the next integrator
		-- tick's surface raycast registers airborne. Without this,
		-- surface.onGround = true on the same tick → the grounded
		-- branch zeroes verticalVel (Integrator line ~804) and the
		-- jump never happens.
		state.position = state.position + Vector3.new(0, 4, 0)
		state.onGround = false
		state.justLeftGround = true

		-- Read held input (steer / forward-back / drift).
		local inp = state.input
		local steer = if inp then inp.steer else 0
		-- Backward only when actively braking (S) without throttle; else forward.
		local forwardSign = if inp ~= nil and inp.brake and not inp.throttle then -1 else 1
		local drifting = state.drift and state.driftDir ~= 0
		-- SIDEWAYS = a leaned (A/D, not drifting) jump: the skill move. It leaps
		-- the way you're going but bigger, faster, floatier and way more
		-- steerable. A straight jump stays a snappy committed hop.
		local sideways = not drifting and math.abs(steer) > 0.1
		-- BOOSTED jump: amplification SCALES with how big your boost is (capped),
		-- so a tiny tier-1 drift barely bumps the hop while a full drift /
		-- NitroBoost earns the big launch -- no more "sometimes way bigger" from
		-- whatever boost happened to be lingering.
		local boostFrac = math.clamp((state.boostMagnitude or 0) / JUMP_BOOST_REF_MAG, 0, 1)
		local boosted = boostFrac > 0
		local boostMul = 1 + boostFrac * (JUMP_BOOST_MULT - 1)

		-- Vertical pop -- higher when sideways, amplified when boosted, then
		-- CLAMPED so the compounding can't fling you to orbit.
		state.verticalVel = math.min(
			(JUMP_IMPULSE + (if sideways then SIDEWAYS_IMPULSE_BONUS else 0)) * boostMul,
			MAX_JUMP_IMPULSE
		)

		-- Leap ALONG the travel direction (velDirAngle = "where you're going"),
		-- so it goes the way you're driving. A/D only LEAN it (W+A = forward-left
		-- diagonal), never a pure sideways hop. A drift jump leaps straight ahead.
		local move = Vector3.new(-math.cos(state.velDirAngle), 0, math.sin(state.velDirAngle))
		local rightMove = Vector3.new(-move.Z, 0, move.X)
		local dir = move * forwardSign
		if not drifting then
			dir = dir + rightMove * (steer * LATERAL_BIAS)
		end
		if dir.Magnitude < 1e-3 then dir = move end
		dir = dir.Unit
		-- Faster horizontal launch when sideways; amplified again when boosted;
		-- then CLAMPED (air motion is ballistic / no drag, so an uncapped speed
		-- * a long floaty airtime = flying across the map).
		local speed = math.min(
			(math.max(state.velocity, 0) * FORWARD_KICK + JUMP_LAUNCH)
				* (if sideways then SIDEWAYS_SPEED_MULT else 1)
				* boostMul,
			MAX_LAUNCH_SPEED
		)
		state.airHorizontalVel = dir * speed

		-- On a sideways leap, TURN the kart to FACE the leap direction so you
		-- fly AND land going that way -- not crabbing sideways while still
		-- pointing forward. Heading + motion both snap to `dir`, so the steer
		-- now matches the direction you're actually going and you land straight.
		if sideways and forwardSign > 0 then
			local launchYaw = math.atan2(dir.Z, -dir.X)
			state.yaw = launchYaw
			state.velDirAngle = launchYaw
		end

		-- Rotation (set for ChassisTilt): a drift jump barrel-rolls toward the
		-- slide (sideways spin while you still travel ahead); a normal jump
		-- somersaults (S = backflip). One axis = clean.
		if drifting then
			state.jumpFlipPitchDir = 0
			state.jumpFlipRollDir = state.driftDir
		else
			state.jumpFlipPitchDir = forwardSign
			state.jumpFlipRollDir = 0
		end
		-- Gravity + air steer last until touchdown (the landing edge clears them;
		-- the cap is just a backstop). Straight jump falls fast and commits;
		-- a sideways jump floats longer (more air) and is highly steerable.
		state.gravityScale = if sideways then SIDEWAYS_GRAVITY else HANG_GRAVITY_SCALE
		state.gravityScaleUntil = os.clock() + AIR_SAFETY_CAP
		state.airControl = if sideways then AIR_CONTROL_SIDEWAYS else AIR_CONTROL
		state.airControlUntil = os.clock() + AIR_SAFETY_CAP
		-- Camera tracks altitude until landing too, so you can see where you're
		-- steering instead of the camera holding ground level.
		state.cameraFollowAirUntil = os.clock() + AIR_SAFETY_CAP
		-- Mario-style trick flip: ChassisTilt spins the chassis a full flip
		-- while airborne. The flip itself runs ~FLIP_DURATION; this window just
		-- has to be live at takeoff (and the flip gates on being airborne, so
		-- landing ends it). Cosmetic, own-kart only.
		state.jumpTrickUntil = os.clock() + 1.0
		-- Hold the boost alive so the nitro pipe flames (NitroFlames lights off
		-- boostTimer > 0) keep burning through the whole hop.
		-- Flames burn through the jump when you have a boost OR are jumping out
		-- of a CHARGED drift. A drift-jump's release boost only lands a tick
		-- AFTER takeoff (and lasts just the short tier duration), so while you're
		-- still holding shift the flames would otherwise get skipped -- we
		-- anticipate it via driftTier so the nitro reliably shows off your shift.
		local chargedDrift = drifting and (state.driftTier or 0) > 0
		if (boosted or chargedDrift) and state.boostTimer < JUMP_BOOST_HOLD then
			state.boostTimer = JUMP_BOOST_HOLD
		end
	end,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		if not kart then return end
		local body = Karts.getBody(kart)
		if not body then return end

		-- Anchor visuals at the wheels (slightly below body center).
		local groundPos = body.Position - Vector3.new(0, 1.5, 0)

		-- The pogo spring is the gag; the dust kicks up under it.
		pogoSpring(groundPos)
		if not Assets.spawnVFX("Jump", "LaunchPuff", workspace, CFrame.new(groundPos), 1.5) then
			dustPuff(groundPos)
			-- Two quick staggered rings = a cartoon "sproing" off the ground.
			VFX.burstRing(groundPos, DUST_COLOR, 1, 8, 0.45)
			task.delay(0.08, function()
				VFX.burstRing(groundPos, SPRING_COLOR, 0.7, 6, 0.35)
			end)
		end

		Assets.playSound("Jump", "Boing", body, 0.8)
	end,
}
