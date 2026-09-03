--!strict
--@title: AdminProgressCommands
--[[@description:
	The progress + ranked-testing commands: /level, /xp, /unlockranked, /matchcount. Handlers, not a
	service — AdminCommands binds them into its own table.

	They live out here because AdminCommands' main chunk is at Luau's 200-local ceiling and every
	`local function` there costs one of them (see docs, and the "Out of local registers" failure that
	takes the whole server boot with it). Output goes through AdminReply, the same plumbing the shadowed
	`print`/`warn` in AdminCommands use, so a reply still reaches the admin who typed rather than the
	console.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Reply = require(script.Parent.AdminReply)
local Import = require(script:FindFirstAncestor("Services").Import)
local print, warn = Reply.print, Reply.warn
local tag, resolveTarget = Reply.tag, Reply.resolveTarget

local AdminProgressCommands = {}

-- Only the half of AdminCommands' Deps these four touch.
type Deps = {
	DataService: {
		Get: (self: any, player: Player, path: any) -> any,
		Set: (self: any, player: Player, path: any, value: any) -> (),
		GetProfile: (self: any, player: Player) -> any,
	},
}

-- The named player (or the caller), once their profile is loaded. nil once it has said why not, so a
-- handler can simply return.
local function targetOf(deps: Deps, player: Player, cmd: string, who: string?): Player?
	local target = resolveTarget(player, who)
	if not target then
		warn(string.format("%s /%s no player matching %q", tag(player), cmd, tostring(who)))
		return nil
	end
	if not deps.DataService:GetProfile(target) then
		warn(string.format("%s /%s %s's profile isn't loaded yet", tag(player), cmd, target.Name))
		return nil
	end
	return target
end

-- /level <n|+n|-n> [player] — the ACCOUNT level (Config/Progression), which is what the ranked gate,
-- the overhead plate and the season board all read. A set lands the player at the START of that level:
-- XP into it is cleared, so the next race's bar begins where a real climb would.
--
-- A signed argument adds instead of assigns, which is the form worth having — walking the ranked
-- unlock is `/level +1` four times, not arithmetic in your head.
function AdminProgressCommands.level(deps: Deps, player: Player, args: { string })
	local raw = args[1]
	if not raw then
		warn(string.format("%s /level <n|+n|-n> [player]", tag(player)))
		return
	end
	local amount = tonumber(raw)
	if not amount then
		warn(string.format("%s /level %q is not a number", tag(player), raw))
		return
	end
	local target = targetOf(deps, player, "level", args[2])
	if not target then
		return
	end
	local RankConfig = require(ReplicatedStorage.Config.RankConfig)
	local was = tonumber(deps.DataService:Get(target, "Level")) or 1
	local signed = string.match(raw, "^[+-]") ~= nil
	local now = math.max(1, math.floor(if signed then was + amount else amount))
	deps.DataService:Set(target, "Level", now)
	deps.DataService:Set(target, "XP", 0)
	-- The ladder follows the level, here as well as after a race: a level set by hand that paid nothing
	-- would leave every reward under it unclaimed and hand them over at the next real level-up instead.
	local paid = Import("LevelRewardService").pay(target, now)
	if #paid > 0 then
		print(string.format("%s /level %s paid the ladder at %s", tag(player), target.Name,
			table.concat(paid, ", ")))
	end
	print(string.format("%s /level %s: %d -> %d (XP cleared)%s", tag(player), target.Name, was, now,
		if now >= RankConfig.Unlock.MinLevel
			then " · ranked level met"
			else string.format(" · ranked wants %d", RankConfig.Unlock.MinLevel)))
end

-- /xp <n> [player] — grant account XP the way a finished race does, level-ups and all. The honest half
-- of /level: this is what proves the curve (Progression.xpToNext) still works.
function AdminProgressCommands.xp(deps: Deps, player: Player, args: { string })
	local amount = math.floor(tonumber(args[1]) or 0)
	if amount == 0 then
		warn(string.format("%s /xp <n> [player]", tag(player)))
		return
	end
	local target = targetOf(deps, player, "xp", args[2])
	if not target then
		return
	end
	local Progression = require(ReplicatedStorage.Config.Progression)
	local level = tonumber(deps.DataService:Get(target, "Level")) or 1
	local xp = tonumber(deps.DataService:Get(target, "XP")) or 0
	local newLevel, newXp, gained = Progression.grant(level, xp, amount)
	deps.DataService:Set(target, "Level", newLevel)
	deps.DataService:Set(target, "XP", newXp)
	if gained > 0 then
		Import("LevelRewardService").pay(target, newLevel)
	end
	print(string.format("%s /xp %s +%d: level %d (%d/%d)%s", tag(player), target.Name, amount, newLevel,
		newXp, Progression.xpToNext(newLevel),
		if gained > 0 then string.format(" · %d level(s) up", gained) else ""))
end

-- /unlockranked [player] — put the profile straight on the ranked level floor, for testing the queue
-- without racing up to it. It does NOT touch trophies or placements; the ladder itself is /rank's.
function AdminProgressCommands.unlockranked(deps: Deps, player: Player, args: { string })
	local target = targetOf(deps, player, "unlockranked", args[1])
	if not target then
		return
	end
	local RankConfig = require(ReplicatedStorage.Config.RankConfig)
	local level = tonumber(deps.DataService:Get(target, "Level")) or 1
	if level < RankConfig.Unlock.MinLevel then
		deps.DataService:Set(target, "Level", RankConfig.Unlock.MinLevel)
		deps.DataService:Set(target, "XP", 0)
	end
	print(string.format("%s /unlockranked %s — level %d, ranked is open", tag(player), target.Name,
		math.max(level, RankConfig.Unlock.MinLevel)))
end

-- /matchcount [player] — how much ranked is actually being played. Two numbers answering different
-- questions: this SERVER since boot (is the ranked queue forming at all right now) and the profile's
-- lifetime split (is this player a ranked player). Both are counted at payout, so a match somebody
-- left before the buzzer counts for neither. (`/matches` is taken: it is /matchstatus.)
function AdminProgressCommands.matchcount(deps: Deps, player: Player, args: { string })
	local live = Import("Match").Played
	local total = live.ranked + live.normal
	print(string.format("%s /matchcount — this server: %d ranked, %d normal (%d total, %s ranked)",
		tag(player), live.ranked, live.normal, total,
		if total > 0 then string.format("%d%%", math.floor(live.ranked / total * 100 + 0.5)) else "no"))

	local target = resolveTarget(player, args[1])
	if not target or not deps.DataService:GetProfile(target) then
		return
	end
	print(string.format("  %s: %d ranked, %d normal · %d matchmade, %d races all told", target.Name,
		tonumber(deps.DataService:Get(target, "RankedMatches")) or 0,
		tonumber(deps.DataService:Get(target, "NormalMatches")) or 0,
		tonumber(deps.DataService:Get(target, "MatchmadeRaces")) or 0,
		tonumber(deps.DataService:Get(target, "Races")) or 0))
end

return AdminProgressCommands
