--!strict
--@title: Catchup
--[[@description:
	One-way rubber-band: anyone behind the leader gets a top-speed + acceleration bonus that grows
	with the gap. The leader is never dragged -- earning a lead should never make your kart feel
	worse. Written to the kart as CatchupBonus / CatchupAccel for the own-kart sim to
	mirror. Shared by LapTracker (per-match) and LapService (match place).
]]

local Log = require(game:GetService("ReplicatedStorage").Scripts.Log)

local Catchup = {}

-- Reference kart is BaseTopSpeed 138 / BaseAccel 23.
local MAX_TOP_SPEED_BONUS = 45 -- studs/s added at full strength behind the pack
local MAX_ACCEL_BONUS = 0.9 -- fraction added to acceleration at full strength (recover fast after a hit)
-- Distance behind the leader, in laps: nothing inside the deadzone, full strength at FULL_GAP.
-- Laps are 3.3k-6.6k studs, so the deadzone is ~2 kart lengths and the full gap is most of a
-- straight. Wide on purpose: a band that reached full strength a second off the leader's bumper
-- would slingshot you past, cut out, drop you back, and re-engage -- surging, not racing. Nose to
-- tail sits in the flat bottom of this curve, where the assist is near zero and skill decides.
local DEADZONE_LAPS = 0.01
local FULL_GAP_LAPS = 0.20
-- Ceiling on how fast the published bonus may move (per second), so it is never felt arriving or
-- leaving -- only the top speed it settles at. Without this the value steps at the poll rate and
-- reads as the engine surging.
local BONUS_SLEW_PER_SEC = 9
local ACCEL_SLEW_PER_SEC = 0.18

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
			s.bonus = approach(s.bonus, MAX_TOP_SPEED_BONUS * strength, BONUS_SLEW_PER_SEC * dt)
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
