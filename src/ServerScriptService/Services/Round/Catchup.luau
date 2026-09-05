--!strict
--@title: Catchup
--[[@description:
	Two-sided rubber-band. Anyone behind the leader gets a top-speed + acceleration bonus that grows
	with the gap and with how far down the order they are; a leader who is RUNAWAY far ahead of second
	takes a top-speed penalty. Written to the kart as CatchupBonus / CatchupAccel (the bonus may be
	negative) for the own-kart sim to mirror. Shared by LapTracker (per-match) and LapService.

	THE LEADER PENALTY IS A DELIBERATE REVERSAL of this module's original one-way rule ("earning a
	lead should never make your kart feel worse"). That rule is the safer design and the reason the
	penalty is walled off behind a wide deadzone: it is off for any lead that is still a race, and
	only engages once the leader is most of a straight clear of second, where the alternative is a
	field with nothing left to chase. It never touches acceleration, so a penalised leader who gets
	hit still recovers exactly as fast -- the cost is only ceiling, only while genuinely running away.
]]

local Log = require(game:GetService("ReplicatedStorage").Scripts.Log)

local Catchup = {}

-- Reference kart is BaseTopSpeed 138 / BaseAccel 23.
--
-- SIZE THIS AGAINST WHAT A LEADER ACTUALLY REACHES, NOT AGAINST BaseTopSpeed. Top speed is
-- (base + drift boost + sustain + catchup) * coinFactor, and those stack: a driver chaining drift
-- releases holds ~+40 of boost AND farms the +28 sustain bonus at the same time (sustain only asks
-- for "not drifting, at 99% of the UNBOOSTED cap", which is always true on a boost exit), then the
-- coin multiplier scales the whole pile. That is 237 studs/s off a 138 base. A 45 band could not
-- close a gap like that even at full strength -- it was sized for a 138 leader who no longer exists.
local MAX_TOP_SPEED_BONUS = 70 -- studs/s added at full strength behind the pack
local MAX_ACCEL_BONUS = 1.2 -- fraction added to acceleration at full strength (recover fast after a hit)
-- Extra ceiling for the BACK of the field specifically, scaled by position in the order (0 for
-- second place, all of it for last). The gap term alone treats "0.15 laps back in 2nd of 8" and
-- "0.15 laps back in 8th of 8" identically, but they are not the same race: the tail is usually
-- there after a wreck, with the whole field to pass rather than one kart, and it needs the deeper
-- well to make that a comeback instead of a parade lap. Multiplied by the gap strength, never added
-- flat, so a bunched last place two kart lengths off the leader is still given nothing.
local TAIL_RANK_BONUS = 25
-- LEADER PENALTY, in studs/s off the top speed of first place only. Scaled by the lead over SECOND
-- (the only gap that describes whether this is still a race), and never applied to acceleration.
local MAX_LEAD_PENALTY = 22
-- The lead over second at which the penalty starts and where it maxes out. The deadzone is WIDE on
-- purpose -- far wider than the chasers' 0.01 -- because a close lead is the thing the game is for,
-- and a leader who feels their kart sour while someone is still in their mirrors would rightly read
-- it as the game taking the win off them. Half a straight clear is where "racing" has become "gone".
local LEAD_DEADZONE_LAPS = 0.06
local LEAD_FULL_LAPS = 0.22
-- Distance behind the leader, in laps: nothing inside the deadzone, full strength at FULL_GAP.
-- Laps are 3.3k-6.6k studs, so the deadzone is ~2 kart lengths and the full gap is most of a
-- straight. Wide on purpose: a band that reached full strength a second off the leader's bumper
-- would slingshot you past, cut out, drop you back, and re-engage -- surging, not racing. Nose to
-- tail sits in the flat bottom of this curve, where the assist is near zero and skill decides.
local DEADZONE_LAPS = 0.01
local FULL_GAP_LAPS = 0.12
-- Ceiling on how fast the published bonus may move (per second), so it is never felt arriving or
-- leaving -- only the top speed it settles at. Without this the value steps at the poll rate and
-- reads as the engine surging.
local BONUS_SLEW_PER_SEC = 16
local ACCEL_SLEW_PER_SEC = 0.30

export type Entry = {
	userId: number,
	-- Laps completed as a float (lap count + fraction of the current lap). nil on maps with no
	-- progress source, which falls the whole field back to rank-scaled strength.
	lapsDone: number?,
}

-- Attributes replicate on change and this runs a few times a second per racer, so quantize: a
-- 1 studs/s or 0.05x step is imperceptible and keeps most polls from writing anything at all.
local function setQuantized(kart: Model, name: string, value: number, step: number)
	local rounded = math.round(value / step) * step
	if kart:GetAttribute(name) ~= rounded then
		kart:SetAttribute(name, rounded)
		if workspace:GetAttribute("CatchupLog") == true then
			Log.printf("[Catchup] %s %s = %.2f", kart.Name, name, rounded)
		end
	end
end

local function approach(current: number, target: number, maxDelta: number): number
	local delta = target - current
	if math.abs(delta) <= maxDelta then
		return target
	end
	return current + (if delta > 0 then maxDelta else -maxDelta)
end

export type Band = { apply: ({ Entry }, (number) -> Model?) -> () }

-- One band per lap tracker. The slew state below MUST NOT be module-scope: apply() sweeps every kart
-- outside the CALLER's standings, so while this was shared each of the concurrent matches deleted the
-- others' state every tick, every kart restarted from bonus 0, and one slew step per call quantized
-- away to nothing -- the assist was silently dead on any server running more than one match.
function Catchup.new(): Band
	-- Unquantized slew state. The published attribute can't stand in for it: reading back a value
	-- rounded to its quantum would swallow every slew step smaller than half that quantum and the
	-- bonus would never move at all.
	local smoothed: { [Model]: { bonus: number, accel: number } } = {}
	local lastApplyAt: number? = nil

	-- `sorted` is the live standings, leader first.
	local function apply(sorted: { Entry }, kartOf: (number) -> Model?)
		local total = #sorted
		local clock = os.clock()
		-- Clamped so the first call of a race, or a hitched server, can't jump the whole band in one step.
		local dt = math.clamp(clock - (lastApplyAt or clock), 0, 0.5)
		lastApplyAt = clock
		local seen: { [Model]: true } = {}
		-- Measured against the LEADER, not the field average. An average includes the leader and
		-- everyone bunched behind them, so a whole pack chasing one runaway saw a gap of
		-- (leaderLaps - myLaps) / #racers -- the band weakened as the field grew and did nothing at
		-- 4v4/FFA, which is exactly where a leader in clean air is hardest to reach.
		local leadLaps = sorted[1] and sorted[1].lapsDone
		-- Measured against SECOND, not against the field: a leader 0.3 laps up on one chaser who is
		-- themselves 0.3 up on the rest is not running away from a race, they are winning one. Needs a
		-- progress source on both -- on a map without one there is no lead to measure and no penalty.
		local secondLaps = sorted[2] and sorted[2].lapsDone
		local leadPenalty = 0
		if leadLaps and secondLaps then
			local lead = leadLaps - secondLaps
			local s = math.clamp((lead - LEAD_DEADZONE_LAPS) / (LEAD_FULL_LAPS - LEAD_DEADZONE_LAPS), 0, 1)
			leadPenalty = MAX_LEAD_PENALTY * s
		end

		for rank, e in sorted do
			local kart = kartOf(e.userId)
			if not kart then
				continue
			end
			-- 0 = at the leader (never a penalty), 1 = a full gap behind.
			local strength: number
			if leadLaps and e.lapsDone then
				local gap = leadLaps - e.lapsDone
				strength = math.clamp((gap - DEADZONE_LAPS) / (FULL_GAP_LAPS - DEADZONE_LAPS), 0, 1)
			else
				-- No progress source: rank stands in, spread leader-to-last so it agrees with the
				-- gap branch above (leader 0, last 1).
				strength = if total > 1 then (rank - 1) / (total - 1) else 0
			end
			seen[kart] = true
			local s = smoothed[kart]
			if not s then
				s = { bonus = 0, accel = 0 }
				smoothed[kart] = s
			end
			-- 0 for second place, 1 for last. Single-kart standings have no tail to speak of.
			local tailFrac = if total > 2 then math.clamp((rank - 2) / (total - 2), 0, 1) else 0
			local ceiling = MAX_TOP_SPEED_BONUS + TAIL_RANK_BONUS * tailFrac
			-- The leader is the one racer whose target can be negative. Everyone else is scaled off
			-- their own gap, so a mid-pack kart is never penalised for the leader's lead.
			local targetBonus = if rank == 1 then -leadPenalty else ceiling * strength
			s.bonus = approach(s.bonus, targetBonus, BONUS_SLEW_PER_SEC * dt)
			-- ACCELERATION IS NEVER PENALISED. The band's accel half is what gets a wrecked kart back
			-- up to speed, and a leader who has just been hit is not running away from anyone -- taking
			-- their recovery away would punish the crash rather than the lead.
			s.accel = approach(s.accel, MAX_ACCEL_BONUS * strength, ACCEL_SLEW_PER_SEC * dt)
			setQuantized(kart, "CatchupBonus", s.bonus, 1)
			setQuantized(kart, "CatchupAccel", s.accel, 0.05)
		end

		for kart in smoothed do
			if not seen[kart] then
				smoothed[kart] = nil
			end
		end
	end

	return { apply = apply }
end

return Catchup
