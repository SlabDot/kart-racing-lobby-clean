--@title: BotGovernor
--[[@description:
	Keeps the AI field level with the player. Standings in, one `form` scalar per bot out; BotPilot
	turns that into how the bot drives.

	WHY THIS EXISTS RATHER THAN Round/Catchup. Catchup is deliberately ONE-WAY — it helps whoever is
	behind and never drags a leader, because earning a lead should never make your kart feel worse.
	That is right for humans and useless here: the thing a losing player needs is for the car ahead to
	be reachable, and no amount of assist to THEM achieves that once the gap is a straight. A bot has
	no feelings to protect, so it can be governed from both sides. Bots therefore ignore Catchup
	entirely while governed (BotDriver skips the mirror) — two bands pulling opposite ways would
	surge, which is the exact failure Catchup's own header warns about.

	WHAT FORM MEANS. 1.0 = drive your rolled tier honestly. Below 1 the bot is not just slower, it is
	WORSE: it lifts earlier, stops bothering to drift, reacts later and makes more mistakes (see
	BotPilot.applyForm). That distinction is the whole design. A bot that only had its top speed
	capped still corners perfectly and still pulls away through the twisty part, and a player watching
	a car brake on the straight and then drive a flawless apex knows exactly what is happening.

	WHERE EACH BOT WANTS TO BE. Not "next to the player" — a profile gives allies a small POSITIVE
	target gap and opponents a small negative one, so a teammate runs just ahead as a line to follow
	and an opponent sits just behind as pressure that can still be answered. Per-bot jitter on top, or
	the field eases off in one visible block.

	Pure helper: no Init/Start, no state of its own (BotDriver owns each bot's form).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local BotConfig = require(ReplicatedStorage.Config.BotConfig)

local BotGovernor = {}

export type Standing = { userId: number, lapsDone: number? }

-- A bot with no reference to pace against (a bot-only sim, or a race before anyone has moved) drives
-- its own tier. Governing against nothing would be governing against noise.
local NO_REFERENCE = 1.0

-- The best HUMAN progress in the field. Bots pace against the player who is doing best, not the
-- overall leader: pacing against the leader when that leader IS a bot is a feedback loop with the
-- player left out of it entirely.
function BotGovernor.reference(standings: { Standing }): number?
	local best: number? = nil
	for _, s in standings do
		if s.userId > 0 and s.lapsDone then
			if not best or s.lapsDone > best then
				best = s.lapsDone
			end
		end
	end
	return best
end

-- Where this bot is trying to sit, in laps relative to the reference human. `jitter` is the bot's own
-- fixed scatter (rolled once at spawn), not a per-poll wobble — a target that moved every poll would
-- have the bot hunting rather than holding station.
-- PER-BOT STATION OVERRIDES, in the same unit as the profile's own gaps (laps ahead of the reference
-- human). The tutorial uses them to park two opponents in FRONT for the bomb lesson: the pacing system
-- always wins a fight over where a bot sits (four rounds of tuning went into finding that out -- see
-- docs/tutorial.md), so the beat asks the governor for a different station instead of shoving the bot
-- and being pulled back.
--
-- Jitter is deliberately still added on top: two bots given the same station and no scatter drive as
-- one object, and the point of this beat is two separate cars close enough to share a blast.
local gapOverride: { [number]: number } = {}

function BotGovernor.setGapOverride(ownerId: number, gap: number?)
	gapOverride[ownerId] = gap
end

function BotGovernor.clearGapOverrides()
	table.clear(gapOverride)
end

function BotGovernor.targetGap(profile: BotConfig.Profile, isAlly: boolean, jitter: number, ownerId: number?): number
	local override = if ownerId then gapOverride[ownerId] else nil
	if override then
		return override + jitter
	end
	return (if isAlly then profile.allyGap else profile.enemyGap) + jitter
end

-- The form this bot SHOULD be at, before slew. `gap` is its own progress minus the reference human's,
-- in laps; positive means the bot is ahead.
function BotGovernor.targetForm(profile: BotConfig.Profile, gap: number, target: number): number
	local err = gap - target
	if err > 0 then
		-- Ahead of where it should be: ease off, and get worse doing it. Gradually — a bot that sheds
		-- pace the instant it noses ahead reads as braking for you.
		local span = math.max(profile.full - profile.deadzone, 1e-3)
		local t = math.clamp((err - profile.deadzone) / span, 0, 1)
		return 1 + (profile.minForm - 1) * t
	end
	-- Behind: press, and press SOONER than it eases. The two directions get their own span because
	-- they are different promises — see Profile.fullBehind.
	local span = math.max((profile.fullBehind or profile.full) - profile.deadzone, 1e-3)
	local t = math.clamp((-err - profile.deadzone) / span, 0, 1)
	return 1 + (profile.maxForm - 1) * t
end

-- The best BOT progress in the field, for the pressure read below. nil until one is on the board.
function BotGovernor.bestBot(standings: { Standing }): number?
	local best: number? = nil
	for _, s in standings do
		if s.userId < 0 and s.lapsDone then
			if not best or s.lapsDone > best then
				best = s.lapsDone
			end
		end
	end
	return best
end

export type Pressure = { value: number, smooth: number? }

function BotGovernor.newPressure(): Pressure
	return { value = 0, smooth = nil }
end

-- Seconds of smoothing on the gap before its rate is read. Lap progress arrives quantised to the
-- road's node spacing at 12Hz, so a raw poll-to-poll difference is a square wave between zero and
-- three nodes -- it is either far over the threshold or far under it, and never the truth.
local GAP_SMOOTH_SECONDS = 1.5

-- HOW GOOD THIS PLAYER IS TURNING OUT TO BE, 0..1, read from one thing only: how fast the best human
-- is pulling away from the best bot. Gaining daylight for `RiseSeconds` is what "good" means here --
-- a lead alone is not, because a lead the field is already closing needs no help from us.
-- Falls whenever the gap is not growing, so the read follows the race rather than latching on it.
function BotGovernor.readPressure(state: Pressure, gap: number, dt: number): number
	local cfg = BotConfig.Pressure
	if not cfg.Enabled or dt <= 0 then
		return state.value
	end
	local last = state.smooth
	if not last then
		state.smooth = gap
		return state.value
	end
	local smooth = last + (gap - last) * math.min(dt / GAP_SMOOTH_SECONDS, 1)
	state.smooth = smooth
	local rate = (smooth - last) / dt
	if rate >= cfg.GainPerSec then
		state.value = math.min(1, state.value + dt / cfg.RiseSeconds)
	else
		state.value = math.max(0, state.value - dt / cfg.FallSeconds)
	end
	return state.value
end

-- The profile this layer is actually governed by at `pressure`. Only the chase side moves: minForm,
-- `full` and the gaps are the profile's own whatever the player is doing, because a field that gets
-- harder when you are already behind is the one thing this system must never be.
function BotGovernor.pressed(profile: BotConfig.Profile, pressure: number): BotConfig.Profile
	local cfg = BotConfig.Pressure
	local t = math.clamp(pressure, 0, 1)
	-- Only ever a lift: a mode already tuned harder than these numbers (the tutorial's band) keeps its
	-- own, so pressure can add a chase but never soften one.
	local out = table.clone(profile)
	out.maxForm = math.max(profile.maxForm, profile.maxForm + (cfg.MaxForm - profile.maxForm) * t)
	out.fullBehind = math.min(profile.fullBehind, profile.fullBehind + (cfg.FullBehind - profile.fullBehind) * t)
	out.chaseBonus = math.max(profile.chaseBonus, profile.chaseBonus + (cfg.ChaseBonus - profile.chaseBonus) * t)
	out.chaseAccel = math.max(profile.chaseAccel, profile.chaseAccel + (cfg.ChaseAccel - profile.chaseAccel) * t)
	return out
end

-- One step toward `target`, capped by the profile's slew. The cap is the point: the result of the
-- band should be visible, the band itself never.
function BotGovernor.approach(current: number, target: number, profile: BotConfig.Profile, dt: number): number
	-- Letting go of a chase is quick (BotConfig.ChaseReleaseSlew) down to 1; easing below 1 stays at the slew.
	if current > 1 and target < current then
		local release = math.max(profile.slew, BotConfig.ChaseReleaseSlew) * math.clamp(dt, 0, 1)
		return math.max(math.max(target, 1), current - release)
	end
	local maxStep = profile.slew * math.clamp(dt, 0, 1)
	local delta = target - current
	if math.abs(delta) <= maxStep then
		return target
	end
	return current + (if delta > 0 then maxStep else -maxStep)
end

BotGovernor.NO_REFERENCE = NO_REFERENCE

return BotGovernor
