--!strict
--@title: Catchup
--[[@description:
	Rubber-band assist for trailing racers: a top-speed bonus + an acceleration multiplier scaled by
	how far behind the leader a racer actually is (a gap in laps, not just their rank), written to the
	kart as CatchupBonus / CatchupAccel for the own-kart sim to mirror. Shared by LapTracker
	(per-match) and LapService (match place).
]]

local Catchup = {}

local MAX_TOP_SPEED_BONUS = 30 -- studs/s added to BaseTopSpeed at full strength
local MAX_ACCEL_BONUS = 0.35 -- fraction added to acceleration at full strength
-- Sitting on the leader's bumper earns nothing; the assist ramps in over the gap between these.
local DEADZONE_LAPS = 0.04
local FULL_GAP_LAPS = 0.3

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
			print(string.format("[Catchup] %s %s = %.2f", kart.Name, name, rounded))
		end
	end
end

-- `sorted` is the live standings, leader first.
function Catchup.apply(sorted: { Entry }, kartOf: (number) -> Model?)
	local total = #sorted
	local leaderLaps = if total > 0 then sorted[1].lapsDone else nil
	for rank, e in sorted do
		local kart = kartOf(e.userId)
		if not kart then
			continue
		end
		local strength: number
		if leaderLaps and e.lapsDone then
			local gap = leaderLaps - e.lapsDone
			strength = math.clamp((gap - DEADZONE_LAPS) / (FULL_GAP_LAPS - DEADZONE_LAPS), 0, 1)
		else
			strength = if total > 1 then (rank - 1) / (total - 1) else 0
		end
		setQuantized(kart, "CatchupBonus", MAX_TOP_SPEED_BONUS * strength, 1)
		setQuantized(kart, "CatchupAccel", MAX_ACCEL_BONUS * strength, 0.05)
	end
end

return Catchup
