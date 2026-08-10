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
function BotGovernor.targetGap(profile: BotConfig.Profile, isAlly: boolean, jitter: number): number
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

-- One step toward `target`, capped by the profile's slew. The cap is the point: the result of the
-- band should be visible, the band itself never.
function BotGovernor.approach(current: number, target: number, profile: BotConfig.Profile, dt: number): number
	local maxStep = profile.slew * math.clamp(dt, 0, 1)
	local delta = target - current
	if math.abs(delta) <= maxStep then
		return target
	end
	return current + (if delta > 0 then maxStep else -maxStep)
end

BotGovernor.NO_REFERENCE = NO_REFERENCE

return BotGovernor
