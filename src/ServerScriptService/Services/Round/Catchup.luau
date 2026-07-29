--!strict
--@title: Catchup
--[[@description:
	Elastic rubber-band: the field is pulled toward its own average progress. Anyone behind the pack
	gets a top-speed + acceleration bonus that grows with the gap; anyone ahead of it gets a top-speed
	drag, so a lead closes from both ends and karts keep re-crossing instead of stringing out. Written
	to the kart as CatchupBonus / CatchupAccel for the own-kart sim to mirror. Shared by LapTracker
	(per-match) and LapService (match place).
]]

local Catchup = {}

-- Reference kart is BaseTopSpeed 138 / BaseAccel 26.
local MAX_TOP_SPEED_BONUS = 45 -- studs/s added at full strength behind the pack
local MAX_ACCEL_BONUS = 0.9 -- fraction added to acceleration at full strength (recover fast after a hit)
local MAX_LEAD_DRAG = 22 -- studs/s taken off whoever is ahead of the pack
-- Distance from the pack average, in laps: nothing inside the deadzone, full strength at FULL_GAP.
-- Deliberately tight -- a few hundred studs of lead should already be closing, not a third of a lap.
local DEADZONE_LAPS = 0.005
local FULL_GAP_LAPS = 0.04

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
	local sum, counted = 0, 0
	for _, e in sorted do
		if e.lapsDone then
			sum += e.lapsDone
			counted += 1
		end
	end
	local packLaps = if counted > 0 then sum / counted else nil

	for rank, e in sorted do
		local kart = kartOf(e.userId)
		if not kart then
			continue
		end
		-- +1 = furthest behind the pack, -1 = furthest ahead of it.
		local signed: number
		if packLaps and e.lapsDone then
			local gap = packLaps - e.lapsDone
			local mag = math.clamp((math.abs(gap) - DEADZONE_LAPS) / (FULL_GAP_LAPS - DEADZONE_LAPS), 0, 1)
			signed = if gap < 0 then -mag else mag
		else
			signed = if total > 1 then ((rank - 1) / (total - 1)) * 2 - 1 else 0
		end
		local topSpeed = if signed >= 0 then MAX_TOP_SPEED_BONUS * signed else MAX_LEAD_DRAG * signed
		setQuantized(kart, "CatchupBonus", topSpeed, 1)
		setQuantized(kart, "CatchupAccel", MAX_ACCEL_BONUS * math.max(signed, 0), 0.05)
	end
end

return Catchup
