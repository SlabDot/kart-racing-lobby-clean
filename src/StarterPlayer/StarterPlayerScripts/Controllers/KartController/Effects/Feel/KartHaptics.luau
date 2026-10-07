--!strict
--@title: KartHaptics
--[[@description:
	Driving rumble for the LOCAL kart, read straight off the sim state. Collisions are not here --
	they already ride CameraShake.impulse, which every impact feeder calls.

	The governing idea is that rumble is a CHANNEL, not decoration: a hand goes numb to anything
	constant, so what is held is kept faint and what is informative is punched. Drift is the clearest
	case — a continuous drift buzz would cover every corner of every lap and tell you nothing, while a
	tick each time the charge crosses a tier tells you the one thing you cannot see while looking at
	the road: that the next boost just got bigger.
]]

local RunService = game:GetService("RunService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Haptics = Import("Haptics")
local Types = Import("Scripts/Kart/Types")

local KartHaptics = {}

-- LANDING -- the same thresholds TankSlam uses, because they are already tuned to the difference
-- between a kerb hop and a real fall. Not gated to heavy karts though: every kart lands.
local MIN_FALL = 7
local FULL_FALL = 34
local LAND_MIN = 0.22
local LAND_MAX = 0.85
local LAND_GAP = 0.25 -- a kart skipping down a bumpy descent clears MIN_FALL repeatedly

-- DRIFT -- one tick per tier gained, getting sharper as the reward grows. Tier 3 is the one worth
-- feeling, so the gap between steps is deliberately uneven.
local TIER_TICK = { 0.22, 0.38, 0.62 }

-- BOOST -- the payoff. Read off boostTimer's rising edge, so a mini-turbo release and a pickup boost
-- both land the same way.
local BOOST_MIN = 0.28
local BOOST_MAX = 0.6

-- WALL -- the grind you often cannot see, because the camera is pointed down the track and the wall
-- is beside you. Held while contact keeps re-firing, faint enough to live under an impact.
local WALL_LEVEL = 0.20
local WALL_HOLD = 0.12
-- Rubbing another kart is softer than grinding a wall: it is a body you can push back on.
local RUB_LEVEL = 0.16

-- OFF-ROAD -- surfaceSpeedMult below 1 IS "you are off the racing line". The faintest thing here on
-- purpose: it should register as texture under the wheels, not as an alarm.
local OFFROAD_AT = 0.95
local OFFROAD_LEVEL = 0.11

-- REV -- the start-line burnout, which has no other physical tell. Rises with the charge so the pad
-- fills up under your thumb as the countdown runs out.
local REV_MAX = 0.32

export type Handle = { detach: () -> () }

function KartHaptics.attach(kartModel: Model, state: Types.KartState): Handle
	local wasGrounded = state.onGround ~= false
	local peakY = state.position.Y
	local lastLandAt = 0
	local lastTier = 0
	local wasBoosting = false
	local lastWallAt = 0

	local conn = RunService.Heartbeat:Connect(function()
		if not kartModel.Parent then
			return
		end
		local now = os.clock()

		-- LANDING. Peak, not takeoff height: a kart launched UP off a ramp falls from the apex, and
		-- measuring from the lip under-reads every jump.
		local grounded = state.onGround ~= false
		local y = state.position.Y
		if not grounded then
			if y > peakY then
				peakY = y
			end
			wasGrounded = false
		else
			if not wasGrounded then
				wasGrounded = true
				local fall = peakY - y
				if fall >= MIN_FALL and now - lastLandAt >= LAND_GAP then
					lastLandAt = now
					local power = math.clamp((fall - MIN_FALL) / (FULL_FALL - MIN_FALL), 0, 1)
					Haptics.impulse(LAND_MIN + (LAND_MAX - LAND_MIN) * power)
				end
			end
			peakY = y
		end

		-- DRIFT TIERS. Only on the way UP: releasing a drift drops the tier to 0, and a tick there
		-- would collide with the boost pulse that release just fired.
		local tier = state.driftTier or 0
		if tier > lastTier then
			Haptics.tick(TIER_TICK[math.min(tier, #TIER_TICK)] or TIER_TICK[#TIER_TICK])
		end
		lastTier = tier

		-- BOOST, on the rising edge of the timer.
		local boosting = (state.boostTimer or 0) > 0
		if boosting and not wasBoosting then
			local mag = math.clamp((state.boostMagnitude or 0) / 2, 0, 1)
			Haptics.impulse(BOOST_MIN + (BOOST_MAX - BOOST_MIN) * mag)
		end
		wasBoosting = boosting

		-- WALL GRIND. wallHitFlag is a per-tick contact, so it strobes along a wall; hold it briefly
		-- past the last touch to turn that into one continuous scrape.
		if state.wallHitFlag then
			lastWallAt = now
		end
		if now - lastWallAt <= WALL_HOLD then
			Haptics.sustain("kartWall", WALL_LEVEL)
		else
			Haptics.clearSustain("kartWall")
		end

		-- KART RUB. Already a smooth 0..1 from the sim, so it needs no hold of its own.
		local rub = state.rubIntensity or 0
		if rub > 0.02 then
			Haptics.sustain("kartRub", RUB_LEVEL * rub)
		else
			Haptics.clearSustain("kartRub")
		end

		-- OFF-ROAD.
		local mult = state.surfaceSpeedMult or 1
		if grounded and mult < OFFROAD_AT then
			local depth = math.clamp((OFFROAD_AT - mult) / OFFROAD_AT, 0, 1)
			Haptics.sustain("kartOffroad", OFFROAD_LEVEL * (0.5 + 0.5 * depth))
		else
			Haptics.clearSustain("kartOffroad")
		end

		-- START-LINE REV. Small motor only: it is a building whine, not a weight.
		local rev = state.revCharge or 0
		if rev > 0.02 then
			Haptics.sustain("kartRev", 0, math.clamp(rev, 0, 1) * REV_MAX)
		else
			Haptics.clearSustain("kartRev")
		end
	end)

	return {
		detach = function()
			conn:Disconnect()
			-- Every sustain this module can raise. A held level does not decay, so a kart that
			-- despawns mid-grind would leave the pad buzzing with nothing on screen to explain it.
			Haptics.clearSustain("kartWall")
			Haptics.clearSustain("kartRub")
			Haptics.clearSustain("kartOffroad")
			Haptics.clearSustain("kartRev")
		end,
	}
end

return KartHaptics
