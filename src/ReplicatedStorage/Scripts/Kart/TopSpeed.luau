--!strict
--@title: Kart.TopSpeed
--[[@description:
	How fast this kart can go RIGHT NOW — base, plus everything currently adding to it, times
	everything currently scaling it.

	    TopSpeed.live(state, stats)

	MIRRORS THE SIM. GroundedStep computes exactly this inline every grounded tick, and that copy is
	the authority: it is on the hot path and stays inline deliberately. This exists so the readouts
	built on top of it (the speedometer bar) do not each grow their own copy of the formula and drift
	from what the kart actually does. BotPilot has a third copy for the same reason it has its own
	corner solve — if you change any of them, change all three.

	Every term is read defensively: a caller may hold a REMOTE kart's state (a spectator's view), which
	carries the pose but not the sim bookkeeping, and a nil there should read as "no bonus" rather than
	throw. See docs/kart-*.md for what each bonus is.

	Pure helper: no state, no lifecycle.
]]

local TopSpeed = {}

function TopSpeed.live(state: any, stats: any): number
	local base = (type(stats) == "table" and tonumber(stats.BaseTopSpeed)) or 0
	if base <= 0 then
		return 0
	end
	local boost = if (state and (state.boostTimer or 0) > 0)
		then math.max(
			(state.boostMagnitude or 0) * (tonumber(state.boostRamp) or 1),
			tonumber(state.boostFloor) or 0
		)
		else 0
	local drift = 0
	if state and state.drift then
		local flat = (type(stats) == "table" and tonumber(stats.DriftTopSpeedBonus)) or 0
		local perTier = (type(stats) == "table" and tonumber(stats.DriftTopSpeedBonusPerTier)) or 0
		drift = flat + perTier * (tonumber(state.driftTier) or 0)
	end
	local sustain = (state and state.sustainBonus) or 0
	local catchup = (state and state.catchupBonus) or 0
	local draft = (state and state.draftBonus) or 0
	local coinBonus = (type(stats) == "table" and tonumber(stats.CoinTopSpeedBonusPerCoin)) or 0
	local coinFactor = 1 + ((state and state.coins) or 0) * coinBonus
	local surface = (state and state.surfaceSpeedMult) or 1
	return (base + boost + drift + sustain + catchup + draft) * coinFactor * surface
end

return TopSpeed
