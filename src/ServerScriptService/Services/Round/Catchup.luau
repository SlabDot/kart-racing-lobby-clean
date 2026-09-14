--!strict
--@title: Catchup
--[[@description:
	One-way rubber-band: anyone behind the lead ENEMY (teammates never count) gets a top-speed + acceleration
	bonus that grows with the gap and with how many enemies are ahead. The leader is never dragged -- earning a
	lead should never make your kart feel worse. Written to the kart as CatchupBonus / CatchupAccel
	for the own-kart sim to mirror. Shared by LapTracker (per-match) and LapService (match place).

	A leader penalty was tried and removed: slowing the driver in front is the one lever here that
	players can feel being used ON them, and it reads as the game taking a win away rather than as a
	close race. Everything this module does is on the chasers' side on purpose -- if a leader is
	uncatchable, raise the band or fix what is making them that fast, do not sour their kart.
	The one exception is pack racing (KartHealthConfig.Pack*), on karts that carry KartHealthOn.
]]

local Log = require(game:GetService("ReplicatedStorage").Scripts.Log)
local KartHealthConfig = require(game:GetService("ReplicatedStorage").Config.KartHealthConfig)
local BotConfig = require(game:GetService("ReplicatedStorage").Config.BotConfig)

local Catchup = {}

-- Reference kart is BaseTopSpeed 138 / BaseAccel 23.
--
-- SIZE THIS AGAINST WHAT A LEADER ACTUALLY REACHES, NOT AGAINST BaseTopSpeed. Top speed is
-- (base + drift boost + sustain + catchup) * coinFactor, and those stack: a driver chaining drift
-- releases holds ~+40 of boost AND farms the +28 sustain bonus at the same time (sustain only asks
-- for "not drifting, at 99% of the UNBOOSTED cap", which is always true on a boost exit), then the
-- coin multiplier scales the whole pile. That is 237 studs/s off a 138 base. A 45 band could not
-- close a gap like that even at full strength -- it was sized for a 138 leader who no longer exists.
local MAX_TOP_SPEED_BONUS = 35 -- studs/s added at full strength behind the pack
local MAX_ACCEL_BONUS = 0.8 -- fraction added to acceleration at full strength (recover fast after a hit)
-- Extra ceiling for the BACK of the field specifically, scaled by position in the order (0 for
-- second place, all of it for last). The gap term alone treats "0.15 laps back in 2nd of 8" and
-- "0.15 laps back in 8th of 8" identically, but they are not the same race: the tail is usually
-- there after a wreck, with the whole field to pass rather than one kart, and it needs the deeper
-- well to make that a comeback instead of a parade lap. Multiplied by the gap strength, never added
-- flat, so a bunched last place two kart lengths off the leader is still given nothing.
local TAIL_RANK_BONUS = 10
-- Distance behind the leader, in laps: nothing inside the deadzone, full strength at FULL_GAP.
-- ~50 studs of nothing, full only ~270 studs back: a kart a little behind catches up on its own driving.
local DEADZONE_LAPS = 0.008
local FULL_GAP_LAPS = 0.07
-- Past the full gap the lead enemy is out of sight; this stacks on top of either band, full at ~780 studs back.
local FAR_GAP_LAPS = 0.2
local FAR_BONUS = 25
local FAR_ACCEL_BONUS = 0.4
-- Ceiling on how fast the published bonus may move (per second), so it is never felt arriving or
-- leaving -- only the top speed it settles at. Without this the value steps at the poll rate and
-- reads as the engine surging.
local BONUS_SLEW_PER_SEC = 16
local ACCEL_SLEW_PER_SEC = 0.30
-- Arrival rate: the pull-in is felt building over several seconds, never as a surge.
local BONUS_RISE_PER_SEC = 7
local ACCEL_RISE_PER_SEC = 0.2

-- KartRegistry's honest speed ceiling reads this, so a bigger band can never flag a legal racer.
Catchup.MAX_BONUS = math.max(
	MAX_TOP_SPEED_BONUS + TAIL_RANK_BONUS,
	KartHealthConfig.PackMaxBonus + KartHealthConfig.PackTailBonus
) + FAR_BONUS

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

-- Eases in from the deadzone, so a band's first studs of help are barely there.
local function smoothstep(t: number): number
	t = math.clamp(t, 0, 1)
	return t * t * (3 - 2 * t)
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
-- `lateFade` false keeps the band at full strength to the flag (the tutorial scripts its own finish).
function Catchup.new(lateFade: boolean?): Band
	-- Unquantized slew state. The published attribute can't stand in for it: reading back a value
	-- rounded to its quantum would swallow every slew step smaller than half that quantum and the
	-- bonus would never move at all.
	local smoothed: { [Model]: { bonus: number, accel: number } } = {}
	local teams: { string | false } = {}
	local lastApplyAt: number? = nil

	-- `sorted` is the live standings, leader first.
	local function apply(sorted: { Entry }, kartOf: (number) -> Model?)
		local total = #sorted
		local clock = os.clock()
		-- Clamped so the first call of a race, or a hitched server, can't jump the whole band in one step.
		local dt = math.clamp(clock - (lastApplyAt or clock), 0, 0.5)
		lastApplyAt = clock
		local seen: { [Model]: true } = {}
		-- The same late-race fade the bot governor applies, off the leader's progress, so the finish is earned.
		local fade = 1
		local leadLaps = sorted[1] and sorted[1].lapsDone
		local leadKart = if lateFade ~= false and leadLaps and sorted[1] then kartOf(sorted[1].userId) else nil
		local goal = leadKart and leadKart:GetAttribute("LapGoal")
		if leadLaps and typeof(goal) == "number" and goal > 0 then
			fade = math.clamp((goal - leadLaps) / (goal * BotConfig.LateRaceFadeShare), 0, 1)
		end

		for i, e in sorted do
			local kart = kartOf(e.userId)
			local team = kart and kart:GetAttribute("TeamId")
			teams[i] = if typeof(team) == "string" and team ~= "FFA" then team else false
		end
		for i = total + 1, #teams do
			teams[i] = nil
		end

		for rank, e in sorted do
			local kart = kartOf(e.userId)
			if not kart then
				continue
			end
			-- Measured against ENEMIES only: a teammate out front must not pull you past the rivals you are racing.
			local myTeam = teams[rank]
			local enemies, enemiesAhead = 0, 0
			local enemyLeadLaps: number? = nil
			for i, other in sorted do
				if i ~= rank and (myTeam == false or teams[i] ~= myTeam) then
					enemies += 1
					if i < rank then
						enemiesAhead += 1
					end
					if enemies == 1 then
						enemyLeadLaps = other.lapsDone
					end
				end
			end
			local middleIndex = math.ceil(enemies / 2)
			local enemyMiddleLaps: number? = nil
			local counted = 0
			for i, other in sorted do
				if i ~= rank and (myTeam == false or teams[i] ~= myTeam) then
					counted += 1
					if counted == middleIndex then
						enemyMiddleLaps = other.lapsDone
						break
					end
				end
			end
			-- 0 = level with the lead enemy (never a penalty), 1 = a full gap behind.
			local strength: number
			local far = 0
			if enemyLeadLaps and e.lapsDone then
				strength = smoothstep((enemyLeadLaps - e.lapsDone - DEADZONE_LAPS) / (FULL_GAP_LAPS - DEADZONE_LAPS))
				far = smoothstep((enemyLeadLaps - e.lapsDone - FULL_GAP_LAPS) / (FAR_GAP_LAPS - FULL_GAP_LAPS))
			else
				strength = if enemies > 0 then enemiesAhead / enemies else 0
			end
			seen[kart] = true
			local s = smoothed[kart]
			if not s then
				s = { bonus = 0, accel = 0 }
				smoothed[kart] = s
			end
			-- 0 behind one enemy, 1 behind all of them.
			local tailFrac = if enemies > 1 then math.clamp((enemiesAhead - 1) / (enemies - 1), 0, 1) else 0
			if enemyMiddleLaps and e.lapsDone and kart:GetAttribute(KartHealthConfig.ActiveAttr) == true then
				local gap = enemyMiddleLaps - e.lapsDone
				local span = KartHealthConfig.PackFullGapLaps - KartHealthConfig.PackDeadzoneLaps
				local behind = smoothstep((gap - KartHealthConfig.PackDeadzoneLaps) / span)
				-- Only a kart leading every enemy is eased back: a governed bot never takes this cut, so a player
				-- chasing one would be slowed for the crime of being ahead of the pack's middle.
				local ahead = if enemiesAhead == 0 then math.clamp((-gap - KartHealthConfig.PackDeadzoneLaps) / span, 0, 1) else 0
				local target = ((KartHealthConfig.PackMaxBonus + KartHealthConfig.PackTailBonus * tailFrac) * behind
					+ FAR_BONUS * far - KartHealthConfig.PackMaxPenalty * ahead) * fade
				-- A cut that arrives at the normal rate is felt as the engine dying.
				local slew = if target >= s.bonus then BONUS_RISE_PER_SEC
					elseif s.bonus <= 0 then KartHealthConfig.PackPenaltySlew
					else BONUS_SLEW_PER_SEC
				s.bonus = approach(s.bonus, target, slew * dt)
				local accelTarget = (MAX_ACCEL_BONUS * behind + FAR_ACCEL_BONUS * far) * fade
				s.accel = approach(s.accel, accelTarget,
					(if accelTarget > s.accel then ACCEL_RISE_PER_SEC else ACCEL_SLEW_PER_SEC) * dt)
			else
				local ceiling = MAX_TOP_SPEED_BONUS + TAIL_RANK_BONUS * tailFrac
				local bonusTarget = (ceiling * strength + FAR_BONUS * far) * fade
				local accelTarget = (MAX_ACCEL_BONUS * strength + FAR_ACCEL_BONUS * far) * fade
				s.bonus = approach(s.bonus, bonusTarget,
					(if bonusTarget > s.bonus then BONUS_RISE_PER_SEC else BONUS_SLEW_PER_SEC) * dt)
				s.accel = approach(s.accel, accelTarget,
					(if accelTarget > s.accel then ACCEL_RISE_PER_SEC else ACCEL_SLEW_PER_SEC) * dt)
			end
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
