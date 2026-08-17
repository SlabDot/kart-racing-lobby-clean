--!strict
--@title: Abilities.Jump

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))
local MathUtil = require(script.Parent.Parent.Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local KartAnim = require(script.Parent.Parent.Kart:WaitForChild("KartAnim"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))

local Players = game:GetService("Players")

-- A LEAP, not a hop. The arc is deliberately low and long: at race pace the horizontal speed is
-- pinned at the airborne clamp (see trap 2) whatever ForwardKick and JumpLaunch say, so the ONLY way
-- to cover more ground is to stay off the floor longer — distance is speed x airtime and speed is
-- already maxed. Hence the low impulse with the much weaker gravity: apex DROPS from 23.8 to 17.1
-- while airtime rises 0.90 -> 1.21, which is ~175 studs travelled against the old ~131.
-- JumpLaunch is the one number that still bites under the clamp, at low speed — a hop from a crawl
-- now carries 85 studs/s of its own instead of 60.
local CONFIG = {
	JumpImpulse = 60,
	ForwardKick = 1.0,
	JumpLaunch = 85,
	LateralBias = 0.55,
	HangGravityScale = 0.60,
	AirControl = 0.1,
	-- The sideways twins are a DODGE, not a second, bigger jump: A/D changes where the hop goes, not
	-- how big it is. They used to be 32 / 0.85 / 1.4 / 2.2, which is apex 67.8 and 1.93s of airtime
	-- against the straight hop's 23.8 / 0.90 — nearly three times the jump for touching a steer key,
	-- with 22x the air authority. Re-pinned alongside the flatter arc above (trap 1: steering swaps
	-- ALL FOUR of these in, so leaving them would have made A/D the old tall, short hop again):
	-- apex 19.1, airtime 1.22, still within a whisker of the straight leap's 17.1 / 1.21.
	AirControlSideways = 0.35,
	SidewaysSpeedMult = 1.1,
	SidewaysImpulseBonus = 6,
	SidewaysGravity = 0.65,
	JumpBoostMult = 1.3,
	JumpBoostRefMag = 15,
	JumpBoostHold = 1.5,
	-- Sized to the arc it now guards: a boosted sideways launch is (60 + 6) * 1.3 = 85.8, so the old
	-- 165 was never reachable and the cap had stopped meaning anything.
	MaxJumpImpulse = 92,
	MaxLaunchSpeed = 150,
	AirSafetyCap = 8.0,
	-- Jumping DURING a low-gravity float (BalloonBoost) keeps the float's weak gravity, so the
	-- full JumpImpulse would rocket you skyward (~11x the normal apex). Give a gentle re-hop instead.
	FloatJumpImpulse = 34,
	Cooldown = 8.0,

	-- Trick shape. Kind "flip" = the pitch/roll somersault; "spin" = a yaw pirouette (DriftSpin's
	-- renderer, reused); "none" = stays upright. A variant may also set TrickAxis ("pitch"/"roll")
	-- to force one; unset, the axis comes from the drift state as the stock jump does.
	--
	-- The vertical somersault is the STOCK jump's signature and stays that way: a skin that
	-- somersaults reads as the default with different numbers. Skins spin (yaw), roll (barrel), or
	-- hold upright — Pogo and Anvil are pure vertical motion, and a flip fights what they're saying.
	TrickKind = "flip",
	TrickTurns = 1,
	TrickTime = 0.85,

	FallGravityScale = 1, -- >1 = heavier on the way DOWN only (Anvil)
	Bounces = 0, -- extra auto re-launches on touchdown (Pogo)
	BounceDecay = 0.55, -- each bounce's share of the one before
}

-- Jump skins are STYLES OF JUMPING, not reskins: each one re-shapes the arc and the trick, so the
-- values live here where the module (not an editable art attribute) owns them. See docs/skins.md.
-- Anything a variant omits falls back to CONFIG.
--
-- Read on the DRIVER, which is where this ability's physics already lives — a jump is fully
-- client-predicted with no server step to validate it. That's pre-existing (a hacked client can
-- already write any verticalVel it likes); these variants don't widen it. Kept modest regardless:
-- every one trades something for what it gains.
--
-- Cooldown is deliberately NOT a lever here: AbilityService reads it off the static ability
-- descriptor, so a per-skin value would silently do nothing. Balance within the arc instead.
--
-- FOUR TRAPS, every one of which these values were caught by. Read before adding a skin:
--
-- 1. STEER CHANGES EVERYTHING. `sideways` (steering, not drifting) swaps in SidewaysGravity,
--    SidewaysImpulseBonus, SidewaysSpeedMult and AirControlSideways. A skin setting only
--    HangGravityScale/AirControl silently becomes a different jump the moment you touch A/D, and
--    inherits CONFIG's four for the steered case. Every skin below pins the twins deliberately.
-- 2. AirControl > 0 CAPS YOUR SPEED. AirborneStep clamps horizontal to BaseTopSpeed * 1.05 = 144.9
--    on the first airborne tick, so any MaxLaunchSpeed above that is dead config. AirControl = 0
--    skips that block entirely and makes MaxLaunchSpeed real — the only way to build a genuinely
--    fast jump, and the reason Cannonball has no air control.
-- 3. A SPIN THAT OUTLASTS THE AIRTIME KEEPS SPINNING ON THE GROUND: Integrator clears the flip
--    window on touchdown but not driftSpinUntil. Keep TrickTime <= airtime.
-- 4. TrickTurns = 0 DOES NOT MEAN "no trick" — KartAnim.sanitize clamps turns to >= 1. Use
--    TrickKind = "none".
--
-- Arc maths for an ability jump. jumpArc / Kart_JumpGravityScale do NOT apply: the step sets
-- onGround = false itself, so AirborneStep's takeoff block never runs.
--    g_up = 175 * HangGravityScale ;  apex = v0^2 / (2*g_up) ;  t_up = v0 / g_up
--    g_down = g_up * FallGravityScale ;  airtime = t_up + sqrt(2*(apex + 4) / g_down)
-- Stock baseline: apex 17.1, airtime 1.21, ~175 studs travelled at race pace. Steering (the sideways
-- twins) is deliberately close to it — apex 19.1, airtime 1.22 — so A/D aims the leap, not resizes it.
local SKIN_PLAY: { [string]: { [string]: any } } = {
	-- CHOPPER — the rotor. Longest airtime (1.44s) and by far the most steering authority: you fly
	-- this one, and where you land is a decision. It pays for that with the lowest launch speed in the
	-- game (85, well under the cap) — it is deliberately NOT also the highest or the longest, or it
	-- would be a strict upgrade on the stock jump rather than a trade.
	Jump_Chopper = {
		JumpImpulse = 88,
		JumpLaunch = 30,
		ForwardKick = 0.55,
		HangGravityScale = 0.72,
		SidewaysGravity = 0.72,
		SidewaysImpulseBonus = 0,
		SidewaysSpeedMult = 1.0,
		AirControl = 0.34,
		AirControlSideways = 0.34,
		TrickKind = "spin",
		TrickTurns = 2,
		TrickTime = 1.1, -- 1.8 rev/s, and a spin runs grounded, so keep it inside the 1.44s
	},
}

-- Per-KART jump styles, keyed by the spawned model's name (so a kart skin can restyle the hop the
-- way SKIN_PLAY restyles it per ability skin). Same traps apply -- read the four above before adding
-- one; these values were checked against all of them.
--
-- Layered UNDER SKIN_PLAY: an equipped jump skin is an explicit choice and wins, so a Chopper on a
-- Tank flies like a Chopper. The kart layer is the vehicle's default character, not an override.
local KART_PLAY: { [string]: { [string]: any } } = {
	-- TANK — 40 tonnes of it, and the whole point is that it does NOT do tricks. It goes up, it stays
	-- level, it comes down hard. A tank that somersaults or barrel-rolls stops reading as heavy
	-- instantly, which is why TrickKind is "none" (trap 4: TrickTurns = 0 would NOT have done this --
	-- KartAnim.sanitize clamps a 0 back up to 1). The only thing that moves is the gun, which
	-- TurretAnimator elevates while the wheels are off the ground.
	--
	-- Arc, by the maths in the block above:
	--   g_up = 175 * 1.35 = 236.25 ; apex = 105^2 / (2*236.25) = 23.3 ; t_up = 0.444
	--   g_down = 236.25 * 1.9 = 448.9 ; t_down = sqrt(2*(23.3+4)/448.9) = 0.349 ; airtime = 0.79s
	-- Deliberately NOT a big hop: apex about level with stock (23.8) but SHORTER in the air than it
	-- (0.90) because it falls 1.9x faster than it rose. It doesn't hang -- it drops. That fall also
	-- comfortably clears TankSlam's 7-stud threshold, so a jump always lands with the ground smash.
	Tank = {
		JumpImpulse = 105,
		JumpLaunch = 45,
		ForwardKick = 1.1,
		HangGravityScale = 1.35,
		FallGravityScale = 1.9,
		AirControl = 0.03,
		-- Trap 1: pin the sideways twins deliberately. A tank does not get a bigger, wider hop for
		-- touching a steer key -- steering aims it and nothing else.
		SidewaysGravity = 1.35,
		SidewaysImpulseBonus = 0,
		SidewaysSpeedMult = 1.0,
		AirControlSideways = 0.06,
		TrickKind = "none",
	},
}

local function playVariant(skinId: string?, kartName: string?): { [string]: any }
	local kartV = kartName and KART_PLAY[kartName]
	local skinV = skinId and SKIN_PLAY[skinId]
	if not kartV and not skinV then
		return CONFIG
	end
	local merged = table.clone(CONFIG) :: any
	for key, val in kartV or {} do
		merged[key] = val
	end
	for key, val in skinV or {} do
		merged[key] = val
	end
	return merged
end

-- Garage choreography: the hops the showcase plays, so a skin demos ITS arc rather than the stock
-- one. `lateral` stands in for distance (the podium kart can't travel), so a long flat skin reads as
-- a wide low arc. Changing a `flight` changes the clip length, which PreviewInfo derives and the
-- garage reads straight off — there is no second copy to keep in step.
-- `rise` is the fraction of the flight spent going UP: < 0.5 = snaps up and falls slow, > 0.5 =
-- floats up and drops hard (Anvil). `crouch` is the anticipation squat, which is what sells the
-- weight of the launch that follows.
--
-- The TRICK is deliberately not here: axis, turn count and spin speed are read from the same
-- SKIN_PLAY entry the real jump uses, so the garage can't advertise a flip the ability doesn't do.
-- `axis` is the one per-hop override, for the single case a variant can't express: the stock jump
-- switches to a barrel roll when you're steering, so its second demo hop rolls.
type Hop = {
	apex: number,
	lateral: number,
	flight: number,
	rise: number,
	crouch: number,
	axis: string?,
	dip: number?, -- landing squash; defaults to one derived from how hard the hop comes down
}

local PREVIEW_HOPS: { [string]: { Hop } } = {
	-- Apex and lateral are each ONE scale factor applied to the verified race numbers, so the garage
	-- ranking can't drift from the race ranking.
	--
	-- The stock jump's second hop is the steering one, which rolls instead of flipping — the one place
	-- a hop overrides the variant's axis, because the ABILITY switches axis on steer. It's also taller
	-- AND wider, because the real steer case genuinely out-jumps the straight one.
	Default = {
		{ apex = 14, lateral = 0, flight = 0.90, rise = 0.5, crouch = 1.8 },
		{ apex = 15, lateral = 13, flight = 0.90, rise = 0.5, crouch = 1.8, axis = "roll" },
	},
	-- higher AND wider AND longer in the air than stock, because that is exactly its race profile —
	-- the rotor's cost is launch speed, which a fixed podium can't show.
	Jump_Chopper = {
		{ apex = 18, lateral = 14, flight = 1.30, rise = 0.5, crouch = 1.3 },
		{ apex = 17, lateral = -13, flight = 1.30, rise = 0.5, crouch = 1.3 },
	},
}

-- Garage framing per style, in the podium camera's own studs: {up, back, tilt}. Derived, not
-- eyeballed: `back` is the smallest distance whose frustum still holds the hop's worst corner (the
-- body at apex + full lateral, and at the bottom of the crouch), leaving ~8% of the half-frame for
-- the idle drift, checked across the fit range 0.85-1.15 and aspect 4:3-16:9 at CINEMATIC_FOV 44.
--
-- The non-obvious part, and why the previous tilts were all far too large: `back` is NOT horizontal.
-- The hero shot is pitched down ~13.7°, so every stud of back also lifts the eye 0.24 studs. The
-- rise was already there, and the extra rotation aimed the shot over the arc and cropped the
-- landing. `tilt` here only aims the look axis at the arc's vertical MIDPOINT, not at the rest pose.
--
-- Kept beside the hops so the two move together — the framing is a function of `apex` and `lateral`.
local PREVIEW_FRAME: { [string]: { up: number, back: number, tilt: number } } = {
	Default = { up = 4, back = 27, tilt = 4 },
	Jump_Chopper = { up = 3, back = 27, tilt = 6 }, -- wide: ±14 lateral costs more than its height does
}

-- Preview clip choreography. Hoisted to module scope so PreviewInfo can DERIVE the clip length from
-- the same numbers the hops actually run on: these used to be mirrored by hand into AbilityPreviews'
-- HOLD_FACING and CAMERA tables, twelve entries that silently went stale whenever a hop was retuned.
local CROUCH, LAND, GAP = 0.22, 0.14, 0.14
local TAIL = 0.17 -- beat of held frame after the last landing, before the HUD slides back

local function previewHops(skinId: string?): { Hop }
	return (skinId and PREVIEW_HOPS[skinId]) or PREVIEW_HOPS.Default
end

local function hopLength(h: Hop): number
	return (if h.crouch > 0 then CROUCH else 0) + h.flight + LAND
end

-- How long this style's clip actually runs. A crouchless hop is a Pogo re-bounce — the ground throws
-- it straight back up, so only a hop that squats first gets the beat between.
local function previewLength(skinId: string?): number
	local hops = previewHops(skinId)
	local total = TAIL
	for i, h in hops do
		total += hopLength(h)
		local nxt = hops[i + 1]
		if nxt and nxt.crouch > 0 then
			total += GAP
		end
	end
	return total
end

-- The driver step runs on the local player only, so the caster's kart IS the local one. Resolved per
-- jump rather than cached: an equip swaps the attribute without a respawn.
local function localVariant(): { [string]: any }
	local lp = Players.LocalPlayer
	if not lp then
		return CONFIG
	end
	local kart = Karts.findByOwner(lp.UserId)
	return playVariant(Karts.getSkin(kart, "Jump"), kart and kart.Name)
end

local AIR_SAFETY_CAP = CONFIG.AirSafetyCap
local LATERAL_BIAS = CONFIG.LateralBias
-- Heaviest gravity still readable as somebody ELSE's float (BalloonBoost runs 0.13). The old test was
-- "lighter than my own HangGravityScale", which the jump's own sideways arc (0.85) satisfied — so a
-- second jump treated the first one as a balloon, kept its weak gravity and skipped its own.
-- The leap's own arc (0.60 straight, 0.65 sideways) clears this by 0.1. Take HangGravityScale below
-- 0.5 and the bug above returns verbatim: a second jump reads the first one's window as a balloon,
-- keeps its gravity and never fires its own.
local FLOAT_GRAVITY_MAX = 0.5
-- Coyote window: a jump fires off the GROUND, but a curb or crest can drop onGround for a tick or
-- two, and the cast is already spent by the time Apply runs.
local GROUND_GRACE = 0.15
local JUMP_BOOST_REF_MAG = CONFIG.JumpBoostRefMag
local JUMP_BOOST_HOLD = CONFIG.JumpBoostHold

return Runtime.compile({
	Id = "Jump",
	Name = "Jump",
	Icon = "⤴️",
	Image = "rbxassetid://130879402622384",
	Description = "Launches your kart into the air, letting you jump over bumps, obstacles, and short walls.",
	Cooldown = CONFIG.Cooldown,
	Shape = "self",

	-- What the garage needs to know about this ability's preview, DERIVED rather than mirrored: the
	-- clip length comes from the hops that will actually play, and the framing from the table beside
	-- them. AbilityPreviews asks for this instead of holding its own copy, so retuning a hop can no
	-- longer leave the HUD sliding back mid-flight or the camera snapping to hero framing.
	-- Pure and side-effect free — it is called before any preview starts, and repeatedly.
	PreviewInfo = function(skinId: string?)
		return {
			dur = previewLength(skinId),
			hold = true, -- freeze the turntable: a hop that yaws away mid-air reads as nothing
			frame = (skinId and PREVIEW_FRAME[skinId]) or PREVIEW_FRAME.Default,
		}
	end,

	-- Resting piece: the launch draft idling under the kart. Jump ships no prop model — the thing it
	-- gives you is lift, so the piece is the air itself, held small so it reads as coiled rather than
	-- mid-jump. Resolved through the skin chain, so Jump_Chopper picks up rotor downwash the moment
	-- its own VFX/Wind Effects lands (see its Needs in AbilitySkinConfig); until then it shares this.
	ShowPiece = {
		build = function(_kart: Model, kit: any): Instance?
			local piece = kit.anchorPiece("Air Up Effect", "ground", 0.5)
			if not piece then
				return nil
			end
			-- The kart breathing against the draft — a float, not a hop. Slow and small on purpose: a
			-- resting piece plays under whatever else the player is reading, so it has to stay quiet.
			-- The Chopper skin will want this faster and shakier once its rotor art exists.
			kit.idle(piece, function(t: number): CFrame
				return CFrame.new(0, math.sin(t * 1.8) * 0.30, 0)
					* CFrame.Angles(math.sin(t * 1.3) * math.rad(0.9), 0, math.sin(t * 1.6) * math.rad(0.7))
			end)
			return piece
		end,
	},

	Preview = function(kart, kit, _ctx)
		-- One static pop shows nothing, so every style plays a sequence: the stock pair is the
		-- ability's own two styles (forward flip / steering barrel-roll), a skin plays ITS arc — see
		-- PREVIEW_HOPS. Authored LaunchPuff + Boing only, no code-generated VFX.
		--
		-- Weight comes from three things a plain symmetric sine has none of: an anticipation squat that
		-- compresses INTO the launch, an asymmetric arc (decelerate into the apex, accelerate out of it),
		-- and a compression dip on touchdown.
		--
		-- THE WHOLE CLIP IS ONE kit.anim, and nothing here uses task.delay. That is load-bearing, not
		-- style: PreviewKit cancels an anim by bumping a shared token, so a delayed hop scheduled by a
		-- superseded preview would still fire, start its own anim, and fight the new one for the same
		-- offset. Clicking along the skin rail queues a preview per click, so the chains interleaved and
		-- no amount of retuning the choreography could show through it. One anim = the token owns it.
		local skinId = Karts.getSkin(kart, "Jump")
		local hops = previewHops(skinId)

		-- Trick read from the SAME variant the real jump stages, on the SAME clock (TrickTime,
		-- smoothstepped) that ChassisTilt uses — so the garage shows the flip you actually get, and
		-- retuning TrickTurns/TrickTime moves both at once.
		-- Kart threaded in too, so a Tank on the podium previews the roll it will actually do rather
		-- than the stock somersault. The HOPS stay per-skin (PREVIEW_HOPS): only the trick differs.
		local cfg = playVariant(skinId, kart and kart.Name)
		local defaultAxis = if cfg.TrickKind == "spin" then "yaw" else (cfg.TrickAxis or "pitch")
		-- "none" means the step stages NO trick, so the preview must not spin either. It doesn't zero
		-- TrickTurns (KartAnim clamps a 0 to 1, so the count is meaningless without the kind), which
		-- left Pogo and Anvil inheriting CONFIG's single pitch flip — the garage showing a somersault
		-- for the two skins whose whole read is that they stay upright.
		local turns = if cfg.TrickKind == "none" then 0 else cfg.TrickTurns

		local function spinAt(axis: string, p: number): CFrame
			local turn = (p * p * (3 - 2 * p)) * math.pi * 2 * turns
			-- Axis mapping is ChassisTilt's, not the intuitive one: it poses the real trick as
			-- CFrame.Angles(roll, 0, flip), so a barrel roll is the X component and a somersault is Z.
			-- This module is the kart's own frame, where forward is -X — rotating about X rolls it.
			-- Having these the wrong way round previewed Cannonball's barrel roll as a vertical
			-- somersault and the stock jump's somersault as a roll.
			return if axis == "roll"
				then CFrame.Angles(turn, 0, 0)
				elseif axis == "yaw" then CFrame.Angles(0, turn, 0)
				else CFrame.Angles(0, 0, turn)
		end

		-- Flattened schedule, so each frame just finds the hop it is inside.
		local beats = {}
		local at = 0
		for i, h in hops do
			table.insert(beats, {
				h = h,
				startT = at,
				crouchT = if h.crouch > 0 then CROUCH else 0,
				-- Landing weight scales with how hard it comes DOWN (apex over fall time), not with how
				-- deep it squatted first: Anvil pops gently and slams, and a Pogo re-bounce never squats
				-- yet still has to thump.
				dip = h.dip or math.clamp(h.apex * 0.055 / (1 - h.rise), 0.35, 4.0),
				axis = h.axis or defaultAxis,
				firedLaunch = false,
				firedLand = false,
			})
			at += hopLength(h)
			-- A crouchless hop is a Pogo re-bounce: the ground throws it straight back up with no pause,
			-- so only a hop that squats first gets the beat between.
			local nxt = hops[i + 1]
			if nxt and nxt.crouch > 0 then
				at += GAP
			end
		end

		kit.anim(previewLength(skinId), function(_, el)
			local pose = CFrame.identity
			for _, b in beats do
				local lt = el - b.startT
				if lt < 0 then
					break -- schedule is ordered; nothing later has started
				end
				local h = b.h
				local flightEnd = b.crouchT + h.flight
				if lt > flightEnd + LAND then
					continue -- already landed and recovered; keep looking for a later hop
				end

				if lt >= b.crouchT and not b.firedLaunch then
					b.firedLaunch = true
					kit.sound("Boing", 0.8)
					-- Quick airboost as it launches (the balloon's effect, one fast burst).
					kit.vfx("Air Up Effect", "center")
					kit.vfx("Wind Effects", "center")
				end
				if lt >= flightEnd and not b.firedLand then
					b.firedLand = true
					kit.vfx("Wind Effects", "ground") -- touchdown puff
				end

				if lt < b.crouchT then
					-- Compresses INTO the launch and stays there: a sine returned to neutral by the time
					-- flight began, so the squat read as a bob and the kart sprang from nothing.
					pose = CFrame.new(0, -(1 - math.cos((lt / b.crouchT) * math.pi * 0.5)) * h.crouch, 0)
				elseif lt >= flightEnd then
					local u = (lt - flightEnd) / LAND
					-- Trick held at its end pose through the squash, or a rotation still finishing at
					-- touchdown is discarded in a single frame.
					pose = CFrame.new(0, -math.sin(u * math.pi) * b.dip, 0) * spinAt(b.axis, 1)
				else
					local a = (lt - b.crouchT) / h.flight
					local height
					if a < h.rise then
						local u = a / h.rise
						height = 1 - (1 - u) * (1 - u) -- ease out: slows into the apex
					else
						local u = (a - h.rise) / (1 - h.rise)
						height = 1 - u * u -- ease in: accelerates into the ground
					end
					-- Lateral swings out and back — the podium kart must end where it started or the next
					-- hop snaps — and peaks WITH the apex rather than at the halfway mark, which on an
					-- asymmetric arc (Anvil rises for 0.69 of its flight) drifted in while still climbing.
					local lateralPhase = if a < h.rise
						then 0.5 * a / h.rise
						else 0.5 + 0.5 * (a - h.rise) / (1 - h.rise)
					local p = math.clamp((lt - b.crouchT) / cfg.TrickTime, 0, 1)
					pose = CFrame.new(math.sin(lateralPhase * math.pi) * h.lateral, height * h.apex, 0)
						* spinAt(b.axis, p)
				end
			end
			return pose
		end)
	end,

	Steps = {
		-- One driver step — the only legal way to mutate the caster's predicted KartState.
		{
			prim = "apply",
			on = "driver",
			fn = function(state: Types.KartState)
				local cfg = localVariant()
				local now = os.clock()

				-- A genuine low-gravity float (BalloonBoost) is the ONE airborne cast this ability
				-- takes — it has its own gentle re-hop below.
				local floatLive = state.gravityScaleUntil ~= nil
					and now < state.gravityScaleUntil
					and (state.gravityScale or 1) <= FLOAT_GRAVITY_MAX

				-- Anything else airborne is a re-cast mid-hop, and it does NOT stack. Each cast re-arms
				-- verticalVel at whatever altitude the kart has already reached and re-opens the 8s
				-- gravity/air-control windows, so the landing edge that clears them never runs: the hop
				-- climbs a ladder and the arc it lands on belongs to no jump in particular.
				if not state.onGround and not floatLive then
					if now - (state.lastGroundedAt or 0) > GROUND_GRACE then
						return
					end
				end

				-- Lift to register airborne, but clamp so the roof can't teleport through a low
				-- ceiling/overhang (the +Y bypasses the collision sweep).
				state.position = state.position + Vector3.new(0, Karts.ceilingClampedLift(state.position, 4), 0)
				state.onGround = false
				state.justLeftGround = true
				-- This ability owns its whole arc, so no ramp-launch float may be left multiplying it:
				-- the Integrator skips the takeoff block that would re-decide jumpArc (we set onGround
				-- ourselves), which means a stale true would silently halve gravity for the hop.
				state.jumpArc = false

				local inp = state.input
				local steer = if inp then inp.steer else 0
				local forwardSign = if inp ~= nil and inp.brake and not inp.throttle then -1 else 1
				local drifting = state.drift and state.driftDir ~= 0
				local sideways = not drifting and math.abs(steer) > 0.1
				local boostFrac = math.clamp((state.boostMagnitude or 0) / JUMP_BOOST_REF_MAG, 0, 1)
				local boosted = boostFrac > 0
				local boostMul = 1 + boostFrac * (cfg.JumpBoostMult - 1)

				if floatLive then
					-- Under the float's weak gravity, a gentle re-hop already carries far — never
					-- rocket. max() so it still adds lift if the float is already rising.
					state.verticalVel = math.max(state.verticalVel or 0, cfg.FloatJumpImpulse)
				else
					state.verticalVel = math.min(
						(cfg.JumpImpulse + (if sideways then cfg.SidewaysImpulseBonus else 0)) * boostMul,
						cfg.MaxJumpImpulse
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
					(math.max(state.velocity, 0) * cfg.ForwardKick + cfg.JumpLaunch)
						* (if sideways then cfg.SidewaysSpeedMult else 1)
						* boostMul,
					cfg.MaxLaunchSpeed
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
				local jumpGravity = if sideways then cfg.SidewaysGravity else cfg.HangGravityScale
				if floatLive then
					-- Leave the balloon's own window untouched so low gravity ends when the balloons pop, not later.
				else
					state.gravityScale = jumpGravity
					state.gravityScaleUntil = os.clock() + AIR_SAFETY_CAP
				end
				-- Same guard for air control: keep the balloon's fuller steer if it's the freer one.
				local jumpAirControl = if sideways then cfg.AirControlSideways else cfg.AirControl
				local airLive = state.airControlUntil ~= nil and os.clock() < state.airControlUntil
				if airLive and (state.airControl or 0) > jumpAirControl then
					-- Leave the balloon's own air-control window untouched (ends with the float).
				else
					state.airControl = jumpAirControl
					state.airControlUntil = os.clock() + AIR_SAFETY_CAP
				end
				state.cameraFollowAirUntil = os.clock() + AIR_SAFETY_CAP

				-- Always written, never left to a previous skin: a stale bounce count would make an
				-- unrelated later landing pogo, and a stale fall weight would sink a normal hop.
				state.fallGravityScale = if cfg.FallGravityScale > 1 then cfg.FallGravityScale else nil
				state.jumpBouncesLeft = cfg.Bounces
				state.jumpBounceImpulse = if cfg.Bounces > 0
					then (state.verticalVel or 0) * cfg.BounceDecay
					else nil
				state.jumpBounceDecay = cfg.BounceDecay

				-- A forced TrickAxis can name the axis whose dir the block above zeroed (roll is 0 unless
				-- drifting, pitch is 0 while drifting), and a 0 dir spins nothing — so fall back to +1.
				local flipAxis = cfg.TrickAxis
					or (if (state.jumpFlipRollDir or 0) ~= 0 then "roll" else "pitch")
				local axisDir = if flipAxis == "roll" then state.jumpFlipRollDir else state.jumpFlipPitchDir
				local flipDir = if (axisDir or 0) ~= 0 then axisDir else 1
				if cfg.TrickKind == "none" then
					-- Upright the whole way. Cleared explicitly, not merely left unstaged: an earlier
					-- jump's window could still be open if this one starts before touchdown.
					state.jumpTrickUntil = nil
					state.jumpFlipPitchDir = 0
					state.jumpFlipRollDir = 0
				elseif cfg.TrickKind == "spin" then
					-- Yaw pirouette (DriftSpin's renderer): its rotation fills its whole window, and it
					-- keeps spinning grounded — Integrator only clears the flip window on touchdown — so
					-- TrickTime doubles as "don't outlast the hop".
					KartAnim.stage(state, {
						name = "DriftSpin",
						duration = cfg.TrickTime,
						turns = cfg.TrickTurns,
						dir = flipDir,
					})
				else
					KartAnim.stage(state, {
						name = "JumpFlip",
						duration = math.max(1.0, cfg.TrickTime + 0.15), -- window must outlast the spin
						axis = flipAxis,
						dir = flipDir,
						turns = cfg.TrickTurns,
						time = cfg.TrickTime,
					})
				end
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
		Assets.playSound("Jump", "Boing", body, 0.4, skinId)
	end,
})
