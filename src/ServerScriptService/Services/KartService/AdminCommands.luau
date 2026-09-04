--!strict
--@title: AdminCommands
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Server-side chat-command interface for kart system testing. Dispatches slash commands from
	Chatted when the caller passes the AdminAuth gate.

	The command list lives in ONE place — the HELP table next to `handlers`, which /help prints and
	audits (any handler missing a line there is reported). Don't restate it here; it only rots.

	Output goes to the server console AND to the caller's screen: print/warn are shadowed near the
	top of the file so every line a handler emits is mirrored over the AdminNotice remote
	(AnnounceBanner → Notice.flash). Nobody can read a console from inside a live server.

	Most commands take a trailing [player] (case-insensitive Name or DisplayName prefix, "me" for
	yourself); omitted means you.

	/football is the exception to the admin gate: any player may run it, and it answers on their
	screen (see PUBLIC_COMMANDS). Its join/leave verbs are public; the match-running section
	(start/gather/team/shuffle/reset/stop/status) is gated on isAdmin inside the handler.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local HttpService = game:GetService("HttpService")

local Network = require(ReplicatedStorage.Scripts.Network)
local Enums = require(ReplicatedStorage.Scripts.Enums)
local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local ItemConfig = require(ReplicatedStorage.Config.ItemConfig)
local TokenConfig = require(ReplicatedStorage.Config.TokenConfig)
local CatalogKinds = require(ReplicatedStorage.Config.CatalogKinds)
local MatchModes = require(ReplicatedStorage.Config.MatchModes)
local CrateConfig = require(ReplicatedStorage.Config.CrateConfig)
local RarityConfig = require(ReplicatedStorage.Config.RarityConfig)
local AbilitySkinConfig = require(ReplicatedStorage.Config.AbilitySkinConfig)
local AbilityShopConfig = require(ReplicatedStorage.Config.AbilityShopConfig)
local KartShopConfig = require(ReplicatedStorage.Config.KartShopConfig)
local KartSkinConfig = require(ReplicatedStorage.Config.KartSkinConfig)
local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)
local PriceConfig = require(ReplicatedStorage.Config.PriceConfig)
local RoundConfig = require(ReplicatedStorage.Config.RoundConfig)
local LeaderboardConfig = require(ReplicatedStorage.Config.LeaderboardConfig)
local SlotConfig = require(ReplicatedStorage.Scripts.Abilities.Util.AbilitySlotConfig)
-- Shared admin gate (same allowlist the abuse panel uses).
local Import = require(script:FindFirstAncestor("Services").Import)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)

local AdminAuth = Import("AdminAuth")

local AdminCommands = {}

export type Deps = {
	KartService: {
		SetEquippedKart: (player: Player, kartId: string) -> (boolean, string?),
		RespawnKart: (player: Player) -> boolean,
	},
	DataService: {
		Get: (self: any, player: Player, path: any) -> any,
		Set: (self: any, player: Player, path: any, value: any) -> (),
		GetProfile: (self: any, player: Player) -> any,
		PeekAsync: (self: any, userId: number) -> any?,
		Wipe: (self: any, player: Player, keep: { [string]: true }?) -> boolean,
		SendMessage: (self: any, userId: number, message: any) -> boolean,
		RollbackAsync: (self: any, userId: number, accept: (data: any) -> boolean) -> boolean,
	},
}

-- The console plumbing every command answers through, shared with the other command modules.
-- print/warn are the mirrored pair, NOT the globals: each line reaches the caller's screen as well
-- as the log. Bound as locals so the call sites read the way they always have.
local Reply = require(script.Parent.AdminReply)
local AdminTestWin = require(script.Parent.AdminTestWin)
local print, warn = Reply.print, Reply.warn
local tag, isAdmin, senderName = Reply.tag, Reply.isAdmin, Reply.senderName
local tokenize, resolveTarget = Reply.tokenize, Reply.resolveTarget

-- Same reason as Match's RaceOvertime: the client connects to this at boot, long before any
-- /banner is typed, and a remote that doesn't exist yet parks the listener on a WaitForChild.
Network.getRemoteEvent("ShowBanner")
Network.getRemoteEvent("NavArrowPreview")
Network.getRemoteEvent("RequestPromptPreview")
Network.getRemoteEvent("VoltHudPreview")
Network.getRemoteEvent("PreloadAudit")
Network.getRemoteEvent("AdminNotice")
Network.getRemoteEvent("WheelReveal")
Network.getRemoteEvent("ZoneCover")

-- Set while one command is being replayed for every player in the server (see EVERYONE_TOKENS).
-- The dispatcher has already made the caller type it twice, so a handler with its own arm-then-run
-- confirmation must not ask a third time — once per player, it would never fire.
local broadcasting = false

local function cmdEquipKart(deps: Deps, player: Player, args: { string })
	local kartId = args[1]
	if not kartId then
		warn(string.format("%s /equipkart <kartId> [player]", tag(player)))
		return
	end
	local target = resolveTarget(player, args[2])
	if not target then
		warn(string.format("%s /equipkart no player matching %q", tag(player), tostring(args[2])))
		return
	end
	local ok, reason = deps.KartService.SetEquippedKart(target, kartId)
	if ok then
		print(string.format("%s equipped kart %q on %s", tag(player), kartId, target.Name))
	else
		warn(string.format("%s failed to equip kart %q: %s", tag(player), kartId, tostring(reason)))
	end
end

local function cmdRespawnKart(deps: Deps, player: Player, args: { string })
	local target = resolveTarget(player, args[1])
	if not target then
		warn(string.format("%s /respawnkart no player matching %q", tag(player), tostring(args[1])))
		return
	end
	if deps.KartService.RespawnKart(target) then
		print(string.format("%s respawned %s's kart", tag(player), target.Name))
	else
		warn(string.format("%s failed to respawn kart (no character or no profile?)", tag(player)))
	end
end

-- Thin alias for `/give kart <id> [player]`: one grant path (Catalog.grant via AdminGifts) means
-- ownership, analytics and replication behave identically however it was typed.
local function cmdGrantKart(_deps: Deps, player: Player, args: { string })
	local kartId = args[1]
	if not kartId then
		warn(string.format("%s /grantkart <kartId> [player]", tag(player)))
		return
	end
	if not KartConfigs.exists(kartId) then
		warn(string.format("%s /grantkart unknown kartId %q", tag(player), kartId))
		return
	end
	local target = resolveTarget(player, args[2])
	if not target then
		warn(string.format("%s /grantkart no player matching %q", tag(player), tostring(args[2])))
		return
	end
	local ok, why = Import("AdminGifts").give(target, "Karts", kartId)
	print(string.format("%s /grantkart %s → %s: %s%s", tag(player), kartId, target.Name, why,
		if ok then "" else " FAILED"))
end

local function cmdListKarts(deps: Deps, player: Player, _args: { string })
	local all = KartConfigs.allKartIds()
	local owned = deps.DataService:Get(player, "OwnedKarts")
	local ownedSet: { [string]: true } = {}
	if type(owned) == "table" then
		for _, id in owned do ownedSet[id] = true end
	end
	local equipped = deps.DataService:Get(player, "EquippedKart")
	print(string.format("%s catalog karts:", tag(player)))
	for _, id in all do
		local mark = if ownedSet[id] then "[owned]" else "[locked]"
		local eq = if id == equipped then " (equipped)" else ""
		print(string.format("  %s %s%s", mark, id, eq))
	end
end

-- /equipability <abilityId> [slot] [player]. Writes the loadout RACK, not just the legacy
-- EquippedAbility mirror: the rack is what tryActivate reads and what the HUD renders, so setting
-- the mirror alone (what this did) left the ability equipped on paper and uncastable in the race.
local function cmdEquipAbility(deps: Deps, player: Player, args: { string })
	local abilityId = args[1]
	if not abilityId then
		warn(string.format("%s /equipability <abilityId> [slot] [player]", tag(player)))
		return
	end
	if not AbilityConfigs.exists(abilityId) then
		warn(string.format("%s /equipability unknown abilityId %q", tag(player), abilityId))
		return
	end
	if AbilityConfigs.isDisabled(abilityId) then
		warn(string.format("%s /equipability %q is disabled", tag(player), abilityId))
		return
	end
	local slot = tonumber(args[2])
	local target = resolveTarget(player, if slot then args[3] else args[2])
	if not target then
		warn(string.format("%s /equipability no player matching %q", tag(player), tostring(args[2])))
		return
	end
	if not deps.DataService:GetProfile(target) then
		warn(string.format("%s /equipability %s's data isn't loaded yet", tag(player), target.Name))
		return
	end
	local owned = deps.DataService:Get(target, "OwnedAbilities")
	if type(owned) ~= "table" or not table.find(owned, abilityId) then
		warn(string.format("%s /equipability %s does not own %q — /grantability it first",
			tag(player), target.Name, abilityId))
		return
	end
	local rack = deps.DataService:Get(target, "EquippedAbilities")
	rack = if type(rack) == "table" then table.clone(rack) else {}
	local width = math.max(#rack, SlotConfig.DEFAULT_SLOTS)
	local idx = math.clamp(math.floor(slot or 1), 1, width)
	rack[idx] = abilityId
	deps.DataService:Set(target, "EquippedAbilities", rack)
	deps.DataService:Set(target, "EquippedAbility", rack[1])
	-- Repairs whatever the write left behind (a hole in an unfilled slot, a duplicate of an id
	-- already racked elsewhere) so the loadout invariant holds however this was typed.
	local final = Import("AbilityService").normalizeLoadout(target)
	print(string.format("%s %s slot %d = %q — loadout: %s",
		tag(player), target.Name, idx, abilityId, table.concat(final, ", ")))
end

local function cmdGrantAbility(_deps: Deps, player: Player, args: { string })
	local abilityId = args[1]
	if not abilityId then
		warn(string.format("%s /grantability <abilityId> [player]", tag(player)))
		return
	end
	if not AbilityConfigs.exists(abilityId) then
		warn(string.format("%s /grantability unknown abilityId %q", tag(player), abilityId))
		return
	end
	local target = resolveTarget(player, args[2])
	if not target then
		warn(string.format("%s /grantability no player matching %q", tag(player), tostring(args[2])))
		return
	end
	-- Parked (Disabled) ids still grant: the panel can force-cast them, so owning one is legal --
	-- it just will not show up in a player's roster.
	local ok, why = Import("AdminGifts").give(target, "Abilities", abilityId)
	print(string.format("%s /grantability %s → %s: %s%s%s", tag(player), abilityId, target.Name, why,
		if AbilityConfigs.isDisabled(abilityId) then " (parked)" else "",
		if ok then "" else " FAILED"))
end

local function cmdListAbilities(deps: Deps, player: Player, _args: { string })
	local all = AbilityConfigs.allIds()
	local owned = deps.DataService:Get(player, "OwnedAbilities")
	local ownedSet: { [string]: true } = {}
	if type(owned) == "table" then
		for _, id in owned do ownedSet[id] = true end
	end
	local equipped = deps.DataService:Get(player, "EquippedAbility")
	print(string.format("%s catalog abilities:", tag(player)))
	for _, id in all do
		local mark = if ownedSet[id] then "[owned]" else "[locked]"
		local off = if AbilityConfigs.isDisabled(id) then " [DISABLED]" else ""
		local eq = if id == equipped then " (equipped)" else ""
		print(string.format("  %s %s%s%s", mark, id, off, eq))
	end
end

-- What the AI actually costs this server, per frame. The answer to "are the bots why it lags" —
-- everything else about them is a guess until this is read. `/botperf reset` restarts the window.
local function cmdBotPerf(_deps: Deps, player: Player, args: { string })
	local BotDriver = Import("BotDriver")
	if args[1] == "reset" then
		BotDriver.resetPerf()
		print(string.format("%s /botperf reset", tag(player)))
		return
	end
	local p = BotDriver.perf()
	print(string.format(
		"%s /botperf — %d bot(s) = %d racing + %d parked dummies | %.3f ms/frame mean over %d frames",
		tag(player), p.bots, p.racers, p.dummies, p.mean, p.frames))
	print(string.format(
		"   peak %.1f ms with %d bots, %s  (a 60Hz frame is 16.67 ms)",
		p.peak, p.peakBots,
		if p.peakAgo < 0 then "never" else string.format("%.0fs ago", p.peakAgo)))
	if p.peakAgo > 20 then
		print("   ^ that peak is OLD — almost certainly the grid spawning. /botperf reset once racing"
			.. " has settled, then read it again for the steady state.")
	end
end

-- Read the anti-cheat flags. `Honeypot.sessionFlags` / `historyAsync` existed with no caller at all, so
-- the flags were write-only: the one question you actually ask ("is this real, or are we flagging honest
-- players?") could only be answered by scrolling the output log. `/flags` lists this server's, and
-- `/flags <name|userId>` reads a player's durable record out of the ExploitFlags store.
--
-- Worth remembering while reading these: a flag is LOG ONLY unless workspace HoneypotAction is "kick".
local function cmdFlags(_deps: Deps, player: Player, args: { string })
	local Honeypot = Import("Honeypot")
	local who = args[1]

	-- `/flags totals` — the number that says whether WE are the problem. Read it as a rate, not a
	-- count: a big total on a big game is fine, a big total split across a handful of tags is a
	-- threshold that is too tight. The per-tag split is the actionable part.
	if who and string.lower(who) == "totals" then
		local t = Honeypot.totalsAsync()
		if not t then
			warn(string.format("%s /flags totals — the ExploitFlags store is unreachable (Studio, or API access off)", tag(player)))
			return
		end
		local span = if t.firstAt and t.lastAt then math.max(1, t.lastAt - t.firstAt) else nil
		print(string.format("%s /flags totals — %d flag(s) all-time%s", tag(player), t.total,
			if span then string.format(" over %.1f day(s) = %.1f/day", span / 86400, t.total / (span / 86400)) else ""))
		local rows: { { tag: string, n: number } } = {}
		for k, v in t.byTag do
			table.insert(rows, { tag = k, n = tonumber(v) or 0 })
		end
		table.sort(rows, function(a, b)
			return a.n > b.n
		end)
		for _, r in rows do
			print(string.format("   %-24s %d  (%.0f%%)", r.tag, r.n,
				if t.total > 0 then (r.n / t.total) * 100 else 0))
		end
		print("   a decoy-remote tag is a real exploiter; a GUARD tag (kart-pose-speed, onfoot-flight,")
		print("   kart-seat-escape) running away means the guard is too tight, not that players changed.")
		return
	end

	if who then
		local userId = tonumber(who)
		if not userId then
			local target = resolveTarget(player, who)
			userId = target and target.UserId
		end
		if not userId then
			local ok, found = pcall(function()
				return Players:GetUserIdFromNameAsync(who)
			end)
			userId = if ok then found else nil
		end
		if not userId then
			print(string.format("%s /flags — no player matching %q, and it is not a userId", tag(player), who))
			return
		end
		local ok, history = pcall(function()
			return Honeypot.historyAsync(userId)
		end)
		if not ok then
			warn(string.format("%s /flags — could not read the store: %s", tag(player), tostring(history)))
			return
		end
		if type(history) ~= "table" or #history == 0 then
			print(string.format("%s /flags %d — clean, no records", tag(player), userId))
			return
		end
		print(string.format("%s /flags %d — %d record(s):", tag(player), userId, #history))
		for _, rec in history do
			print(string.format("   %s", tostring(if type(rec) == "table" then (rec.tag or rec.trap or rec.note) else rec)))
		end
		return
	end

	local live = Honeypot.sessionFlags()
	if #live == 0 then
		print(string.format("%s /flags — nobody flagged on this server", tag(player)))
		return
	end
	print(string.format("%s /flags — %d player(s) flagged this session:", tag(player), #live))
	for _, row in live do
		local parts: { string } = {}
		for trap, n in row.traps do
			table.insert(parts, string.format("%s x%d", trap, n))
		end
		print(string.format("   %s (%d): %s", row.name, row.userId, table.concat(parts, ", ")))
	end
	print(string.format("   action on flag: %s",
		if workspace:GetAttribute("HoneypotAction") == "kick" then "KICK" else "log only (nobody is punished)"))
end

-- Run the first-race tutorial on demand: the flow a brand-new player gets, without needing a brand-new
-- account. `/tutorial reset` clears the whole of onboarding instead — the race AND the lobby beats —
-- so the next join offers it naturally.
-- A reserved tutorial hub can't exist in Studio, so here it runs as an in-lobby match — the same
-- match, on the same layer, with the same coaching.
local function cmdTutorial(_deps: Deps, player: Player, args: { string })
	local TutorialService = Import("TutorialService")
	if args[1] == "reset" then
		local DataService = Import("DataService")
		DataService:Set(player, { "Tutorial", "Done" }, false)
		DataService:Set(player, { "Tutorial", "Completed" }, false)
		-- The arrows too, or a reset account races again and then lands in an ordinary lobby: the beats
		-- gate on their OWN flag, which nothing here was clearing. `/lobbyguide reset` is still the narrow
		-- one, for replaying the beats without sitting through the race.
		Import("LobbyGuideService").reset(player)
		print(string.format("%s /tutorial reset — the next join will offer the race and the beats", tag(player)))
		return
	end
	if args[1] == "done" then
		-- Marks it WITHOUT racing it: the ranked gate and the lobby beats both read these two flags, and
		-- sitting through the first race to test something behind them is the wrong tax.
		local DataService = Import("DataService")
		DataService:Set(player, { "Tutorial", "Done" }, true)
		DataService:Set(player, { "Tutorial", "Completed" }, true)
		print(string.format("%s /tutorial done — marked complete without racing it", tag(player)))
		return
	end
	if TutorialService.launch(player) then
		print(string.format("%s /tutorial — first race launching", tag(player)))
	else
		print(string.format("%s /tutorial — launch refused (see the warning above)", tag(player)))
	end
end

-- The lobby walkthrough that follows the first race (Services/Round/Tutorial/LobbyGuideService).
-- `/lobbyguide` replays it from the top WITHOUT needing the tutorial finished, which is the only way
-- to see it on a profile that has already been through onboarding; `reset` clears the flag so it
-- comes back on its own; `off` just takes the current arrow down.
local function cmdLobbyGuide(_deps: Deps, player: Player, args: { string })
	local LobbyGuide = Import("LobbyGuideService")
	local arg = string.lower(args[1] or "")
	if arg == "status" then
		local step, done = LobbyGuide.stateOf(player)
		print(string.format("%s /lobbyguide — step=%s done=%s attr=%s", tag(player), tostring(step),
			tostring(done), tostring(player:GetAttribute("LobbyGuide"))))
		return
	end
	if arg == "off" then
		LobbyGuide.reset(player)
		print(string.format("%s /lobbyguide off — arrows down, flag cleared", tag(player)))
		return
	end
	LobbyGuide.reset(player)
	if arg == "reset" then
		print(string.format("%s /lobbyguide reset — it will offer itself again once the tutorial is done",
			tag(player)))
		return
	end
	LobbyGuide.start(player, true)
	print(string.format("%s /lobbyguide — replaying the beats from the top", tag(player)))
end

-- Onboarding roster: where every player in this server sits on the walkthrough (before the first
-- race / mid-race / which beat / done), plus the two things the beats are about — Mini Mode ownership
-- and Volts. The funnel says how many were lost; this says who is being lost right now.
local function cmdOnboarding(_deps: Deps, player: Player, _args: { string })
	print(string.format("%s /onboarding — %d players", tag(player), #Players:GetPlayers()))
	for _, row in Import("LobbyGuideService").roster() do
		print("  " .. row)
	end
end

-- /profile [player|userId] [key|json] — read a profile back OFF a live server: the summary lands on
-- the caller's screen, everything lands in the console (F9 -> Server, where the text can be selected
-- and copied out). Reading someone who is NOT here is the point of it — the accounts that stall on an
-- onboarding beat are rarely the ones standing next to you — so an unknown name or a bare userId is
-- fetched read-only through PeekAsync rather than refused.
local JSON_CHUNK = 900
local DUMP_WORDS: { [string]: true } = { json = true, full = true, raw = true, dump = true }

local function countAny(value: any): number
	if type(value) ~= "table" then return 0 end
	local n = 0
	for _ in value do n += 1 end
	return n
end

local function onlineByUserId(userId: number): Player?
	for _, p in Players:GetPlayers() do
		if p.UserId == userId then return p end
	end
	return nil
end

local function profileSnapshot(deps: Deps, caller: Player, who: string?): (any?, string)
	local userId = tonumber(who)
	local online = if userId then onlineByUserId(userId) else resolveTarget(caller, who)
	if online then
		local profile = deps.DataService:GetProfile(online)
		if not profile then
			return nil, string.format("%s is in this server but their profile has not loaded", online.Name)
		end
		return profile.Data, string.format("%s (%d) — live", online.Name, online.UserId)
	end
	if not who or who == "" then
		return nil, "no target"
	end
	if not userId then
		local ok, found = pcall(function()
			return Players:GetUserIdFromNameAsync(who)
		end)
		userId = if ok then found else nil
	end
	if not userId then
		return nil, string.format("nobody here matches %q, and Roblox has no account by that name", who)
	end
	local data = deps.DataService:PeekAsync(userId)
	if not data then
		return nil, string.format("userId %d has never saved a profile (or the read failed)", userId)
	end
	return data, string.format("userId %d — OFFLINE snapshot, stale the moment they play again", userId)
end

-- Chunked because a whole profile is several KB on one line and the console truncates a long one.
local function dumpJson(label: string, value: any)
	local ok, encoded = pcall(function()
		return HttpService:JSONEncode(value)
	end)
	if not ok then
		warn(string.format("  %s could not be encoded: %s", label, tostring(encoded)))
		return
	end
	local parts = math.max(1, math.ceil(#encoded / JSON_CHUNK))
	print(string.format("  %s — %d chars in %d part(s):", label, #encoded, parts))
	for i = 1, parts do
		print(string.format("  [%d/%d] %s", i, parts, string.sub(encoded, (i - 1) * JSON_CHUNK + 1, i * JSON_CHUNK)))
	end
end

local function atPath(data: any, path: string): (any, boolean)
	local value: any = data
	for key in string.gmatch(path, "[^%.]+") do
		if type(value) ~= "table" then return nil, false end
		local child = value[key]
		if child == nil then
			local index = tonumber(key)
			child = if index then value[index] else nil
		end
		if child == nil then return nil, false end
		value = child
	end
	return value, true
end

local function cmdProfile(deps: Deps, player: Player, args: { string })
	local data, label = profileSnapshot(deps, player, args[1])
	if not data then
		warn(string.format("%s /profile — %s", tag(player), label))
		return
	end
	print(string.format("%s /profile %s", tag(player), label))

	local section = args[2]
	if section and not DUMP_WORDS[string.lower(section)] then
		local value, found = atPath(data, section)
		if not found then
			warn(string.format("  no field %q on this profile", section))
			return
		end
		dumpJson(section, value)
		return
	end
	if section then
		dumpJson("profile", data)
		return
	end

	local LobbyGuideConfig = require(ReplicatedStorage.Config.LobbyGuideConfig)
	local tutorial = data.Tutorial or {}
	local steps = AnalyticsConfig.Funnels.Onboarding.steps
	local step = tonumber(data.Onboarding and data.Onboarding.Step) or 0
	local owns = table.find(data.OwnedAbilities or {}, LobbyGuideConfig.ShopItem) ~= nil

	print(string.format("  tutorial: launched=%s completed=%s attempts=%s · lobby beats=%q",
		tostring(tutorial.Done), tostring(tutorial.Completed), tostring(tutorial.Attempts),
		tostring(tutorial.Guide)))
	print(string.format("  onboarding funnel: step %d/%d (%s) · %s %s",
		step, #steps, steps[step] or "none",
		if owns then "OWNS" else "never bought", LobbyGuideConfig.ShopItem))
	print(string.format("  races=%s matchmade=%s wins=%s laps=%s streak=%s · volts=%s level=%s xp=%s",
		tostring(data.Races), tostring(data.MatchmadeRaces), tostring(data.Wins), tostring(data.Laps),
		tostring(data.WinStreak), tostring(data.Coins), tostring(data.Level), tostring(data.XP)))
	print(string.format("  owns %d karts, %d abilities, %d paints, %d model skins, %d ability skins, %d item stacks",
		countAny(data.OwnedKarts), countAny(data.OwnedAbilities), countAny(data.OwnedKartSkins),
		countAny(data.OwnedKartModelSkins), countAny(data.OwnedAbilitySkins), countAny(data.Inventory)))
	print(string.format("  playtime=%dm robux=%s botSkill=%.2f · equipped %s + [%s]",
		math.floor((tonumber(data.Playtime) or 0) / 60), tostring(data.RobuxSpent),
		tonumber(data.BotSkill) or 0, tostring(data.EquippedKart),
		if type(data.EquippedAbilities) == "table" then table.concat(data.EquippedAbilities, ", ") else "none"))

	-- Anything an admin lent them and has not taken back. Read straight off the profile so it prints
	-- for an OFFLINE player too — a loan that outlived its server is exactly the case worth seeing.
	for field, shelf in (if type(data.AdminLoans) == "table" then data.AdminLoans else {}) do
		for id, loan in (if type(shelf) == "table" then shelf else {}) do
			print(string.format("  ON LOAN: %s %s — from admin %s", tostring(field), tostring(id),
				(if type(loan) == "table" then tostring(loan.by) else nil) or "?"))
		end
	end

	local who = args[1] or "me"
	print(string.format("  /profile %s json — the whole thing, in the console · /profile %s Quests — one field",
		who, who))
end

-- Drop yourself under the world and watch LobbySpawnService put you back. This is the on-FOOT rescue
-- (a kart in a match or in training has its own fall watchdog, on its own map-relative plane), and it
-- is what stands between a landing that missed the floor and a character destroyed out of the world --
-- which reloads the character, which re-copies every ScreenGui out from under its controllers.
--
-- The drop lands under the RESCUE plane and well above the engine's destroy height: a character past
-- that is deleted before anything can catch it, which tests nothing. `status` just prints the planes.
local function cmdVoid(_deps: Deps, player: Player, args: { string })
	local Lobby = Import("LobbySpawnService")
	local character = player.Character
	local rootInst = character and character:FindFirstChild("HumanoidRootPart")
	local root = if rootInst and rootInst:IsA("BasePart") then rootInst :: BasePart else nil
	if not (character and root) then
		warn(string.format("%s /void — no character to drop", tag(player)))
		return
	end
	local rescueY = Lobby.voidRescueY()
	local landing = Lobby.lobbyLanding()
	local owned = Lobby.ownsPlacement(player)
	if string.lower(args[1] or "") == "status" then
		print(string.format("%s /void status — you Y=%.0f · rescue plane Y=%.0f · destroy height Y=%.0f · spawn %s · on-foot rescue owns you: %s",
			tag(player), root.Position.Y, rescueY, workspace.FallenPartsDestroyHeight,
			if landing then string.format("Y=%.0f", landing.Position.Y) else "MISSING",
			tostring(owned)))
		return
	end
	if not landing then
		warn(string.format("%s /void — no lobby spawn in Workspace, so there is nothing to be put back on", tag(player)))
		return
	end
	if not owned then
		warn(string.format("%s /void — you are on a kart layer (match/training), whose own fall watchdog owns this; leave it first", tag(player)))
		return
	end
	character:PivotTo(CFrame.new(root.Position.X, rescueY - 25, root.Position.Z))
	print(string.format("%s /void — dropped to Y=%.0f (plane Y=%.0f); waiting for the rescue",
		tag(player), rescueY - 25, rescueY))
	task.spawn(function()
		local started = os.clock()
		while os.clock() - started < 8 do
			task.wait(0.25)
			if player.Character ~= character or not character.Parent then
				warn(string.format("%s /void — the character was reloaded after %.1fs: NOT rescued",
					tag(player), os.clock() - started))
				return
			end
			if character:GetPivot().Position.Y > rescueY then
				print(string.format("%s /void — rescued after %.1fs, back at Y=%.0f",
					tag(player), os.clock() - started, character:GetPivot().Position.Y))
				return
			end
		end
		warn(string.format("%s /void — still under the world after 8s: the rescue did NOT fire", tag(player)))
	end)
end

-- Reload your own character, which is the one thing normal play cannot do (the Esc-menu reset is
-- disabled and the lobby avatar is unkillable) and the one thing that used to cost a session: a reload
-- re-copies every ScreenGui authored ResetOnSpawn = true, and the controllers holding the old ones
-- spend the rest of the session writing to instances nobody can see.
--
-- So this REPORTS rather than just reloads. PlayerGui is replicated, so the identity of each screen
-- before and after is readable from here: a name whose instance changed is a screen that came back as a
-- copy, and it is named. Anything it names is a screen still authored ResetOnSpawn = true that UI's pin
-- did not reach -- which is the bug, not the reload.
local function cmdReset(_deps: Deps, player: Player, args: { string })
	local pg = player:FindFirstChildOfClass("PlayerGui")
	if not pg then
		warn(string.format("%s /reset — no PlayerGui yet", tag(player)))
		return
	end
	local before: { [string]: Instance } = {}
	local count = 0
	for _, node in pg:GetDescendants() do
		if node:IsA("ScreenGui") then
			before[node:GetFullName()] = node
			count += 1
		end
	end
	local Lobby = Import("LobbySpawnService")
	local landing = Lobby.lobbyLanding()
	if not Lobby.ownsPlacement(player) then
		print(string.format("%s /reset — note: you are on a kart layer, so the match/training owns where you land",
			tag(player)))
	end
	print(string.format("%s /reset — reloading your character; %d screens on watch", tag(player), count))
	player:LoadCharacter()
	task.spawn(function()
		-- Long enough for the landing AND its settle watchdog to have had their say.
		task.wait(tonumber(args[1]) or 8)
		if player.Parent ~= Players then
			return
		end
		local recopied = {}
		for path, node in before do
			if not node.Parent then
				table.insert(recopied, path)
			end
		end
		if #recopied > 0 then
			warn(string.format("%s /reset — %d screen(s) were RE-COPIED (their controllers now hold orphans): %s",
				tag(player), #recopied, table.concat(recopied, ", ")))
		else
			print(string.format("%s /reset — all %d screens survived the reload", tag(player), count))
		end
		local character = player.Character
		local at = if character then character:GetPivot().Position else nil
		if not at then
			warn(string.format("%s /reset — no character came back", tag(player)))
		elseif landing then
			print(string.format("%s /reset — landed at Y=%.0f, %.0f studs from the lobby spawn",
				tag(player), at.Y, (at - landing.Position).Magnitude))
		else
			print(string.format("%s /reset — landed at Y=%.0f (no lobby spawn to measure against)", tag(player), at.Y))
		end
	end)
end

-- Pretend this session is the TUTORIAL PLACE, for walking through what a first-timer arrives into.
-- The real one can't be joined from here: Studio can never be reserved, and `PrivateServerId` reads
-- empty on every client besides — so ServerInit publishes the answer as Workspace.RaceServer and this
-- flips the flag behind it.
--
-- With it on, a join is the arrival: the boot screen holds instead of lifting, streams and preloads
-- the track around the grid, and the first race starts immediately — no profile check,
-- and the profile is left untouched so the next join does it again.
--
-- ONE THING IT CANNOT FAKE: the MatchOnly services were gated at boot, so the race runs as an in-lobby
-- match rather than a hosted one. Everything a player sees — the held screen, the warm, the pinned
-- Desert, the coach, the lessons — is the same code on either side.
local FORCE_ATTR = "Kart_ForceTutorialPlace"

local function cmdTutorialPlace(_deps: Deps, player: Player, args: { string })
	local arg = string.lower(args[1] or "")
	if arg == "status" then
		print(string.format("%s /tutorialplace — forced=%s RaceServer=%s (really reserved=%s)",
			tag(player), tostring(workspace:GetAttribute(FORCE_ATTR)),
			tostring(workspace:GetAttribute("RaceServer")), tostring(game.PrivateServerId ~= "")))
		return
	end
	local on = if arg == "" then workspace:GetAttribute(FORCE_ATTR) ~= true
		else (arg == "on" or arg == "true" or arg == "1" or arg == "yes")
	workspace:SetAttribute(FORCE_ATTR, if on then true else nil)
	workspace:SetAttribute("RaceServer", if on then true else nil)
	print(string.format("%s /tutorialplace %s — %s", tag(player), if on then "on" else "off",
		if on then "rejoin (or re-Play) and the join IS the tutorial arrival"
		else "back to an ordinary lobby join"))
end

-- Pretend this Studio session is a RESERVED MATCH SERVER, for checking what a party arrives into on
-- the far side of a teleport: the MatchOnly services load, Workspace.RaceServer is set so the client
-- switches to its match-server branch, MatchHost hosts the race, and the idle window and the trip home
-- run exactly as they do live.
--
-- TWO THINGS IT CANNOT FAKE. Studio cannot teleport, so the trip in and the trip home are logged
-- rather than taken (the lobby-side loading screen has no way to appear here at all); and the flag is
-- read at SERVER BOOT by the MatchOnly gate, so setting it mid-session does nothing until you Stop and
-- Play again. Because Play-mode changes are discarded on Stop, the way to actually arm it is to set the
-- attribute on Workspace in EDIT mode — this command says so rather than pretending otherwise.
local FORCE_MATCH_ATTR = "Kart_ForceMatchServer"

local function cmdMatchServer(_deps: Deps, player: Player, args: { string })
	local arg = string.lower(args[1] or "")
	if arg == "status" then
		print(string.format("%s /matchserver — forced=%s mode=%s RaceServer=%s (really reserved=%s)",
			tag(player), tostring(workspace:GetAttribute(FORCE_MATCH_ATTR)),
			tostring(workspace:GetAttribute("Kart_ForceMatchMode") or "2v2"),
			tostring(workspace:GetAttribute("RaceServer")), tostring(game.PrivateServerId ~= "")))
		return
	end
	-- A mode argument is the grid it hosts: /matchserver on 3v3.
	local wanted = args[2] or (if arg ~= "on" and arg ~= "off" and arg ~= "" then args[1] else nil)
	if wanted and MatchModes.byId(wanted) then
		workspace:SetAttribute("Kart_ForceMatchMode", wanted)
	elseif wanted then
		print(string.format("%s /matchserver — %q is not a mode; keeping %s", tag(player), wanted,
			tostring(workspace:GetAttribute("Kart_ForceMatchMode") or "2v2")))
	end
	local on = if arg == "" then workspace:GetAttribute(FORCE_MATCH_ATTR) ~= true
		else (arg == "on" or arg == "true" or arg == "1" or arg == "yes" or MatchModes.byId(arg) ~= nil)
	workspace:SetAttribute(FORCE_MATCH_ATTR, if on then true else nil)
	workspace:SetAttribute("RaceServer", if on then true else nil)
	print(string.format("%s /matchserver %s — %s", tag(player), if on then "on" else "off",
		if on then "Stop and Play again to boot as a match server. In Studio the attribute is discarded"
			.. " on Stop, so set Kart_ForceMatchServer on Workspace in EDIT mode to make it stick"
		else "back to an ordinary lobby boot"))
end

-- Match isolation sim (see Services/Round/MatchDebug). Two forms:
--   /matchmaking <format>            — start ONE real match of that format, bots filling the teams:
--                                      1v1 / 2v2 / 3v3 / 5v5 / 1v1v1 / ffa / ffa8 …
--   /matchmaking <matches> <bots> [exclude]  — N concurrent bot matches for isolation testing;
--                                      add "exclude" (or nojoin / watch / -x) to stay OUT and spectate.
local function cmdMatchmaking(_deps: Deps, player: Player, args: { string })
	local MatchDebug = Import("MatchDebug")

	-- Format form: /matchmaking 2v2 / ffa / 1v1v1 …
	local sizes = args[1] and MatchDebug.parseFormat(args[1])
	if sizes then
		MatchDebug.matchmakeFormat(player, sizes)
		print(string.format("%s /matchmaking %s", tag(player), MatchDebug.formatName(sizes)))
		return
	end

	local matches = tonumber(args[1]) or 2
	local bots = tonumber(args[2]) or 3
	local exclude = false
	for _, a in args do
		local l = string.lower(a)
		if l == "exclude" or l == "nojoin" or l == "watch" or l == "-x" then
			exclude = true
		end
	end
	MatchDebug.simulate(matches, bots, 1, player, exclude)
	if exclude then
		print(string.format("%s /matchmaking: %d bot-only matches × %d bots — you stayed OUT (spectate with V)", tag(player), matches, bots))
	else
		print(string.format("%s /matchmaking: %d matches × %d bots — you joined the real match", tag(player), matches, bots))
	end
end

-- Words that mean "everyone" or "every server" to the dispatcher below. /ffa is the one command that
-- takes neither, so it reads them only to skip them instead of hunting for a map by that name.
local TARGET_WORDS: { [string]: true } = {
	all = true, everyone = true, everybody = true, server = true, ["*"] = true, ["@a"] = true,
	global = true, allservers = true, everyserver = true, crossserver = true,
}

-- /ffa [map] [count] [global] — sweep everyone STANDING IN THE LOBBY into ONE free-for-all with you.
--
--   /ffa                  everyone free here, map put to the usual vote
--   /ffa desert           …straight onto Desert (a named map skips the Voting phase)
--   /ffa desert 12        …and bots fill the grid up to 12
--   /ffa 12               fill to 12, still vote for the map
--   /ffa global           every live server runs its own gather (see the relay at the bottom)
--
-- Every side is one player, which is what MatchManager already does with an empty `teams` — so this
-- is a gather, not a new match type. Players already racing or spectating are left alone.
local function cmdFFA(_deps: Deps, player: Player, args: { string })
	local MapConfig = require(ReplicatedStorage.Config.MapConfig)

	-- Read by SHAPE, not position: a number is the grid size, a word is the map. "/ffa desert 12" and
	-- "/ffa 12 desert" are the same thing, because remembering an argument order under pressure is not
	-- the job.
	local mapName: string?, fill: number? = nil, nil
	for _, word in args do
		local asCount = tonumber(word)
		if asCount then
			fill = asCount
		elseif TARGET_WORDS[string.lower(word)] then
			-- An FFA has no target — it already means everyone free. The word is tolerated rather
			-- than refused so a typed `/ffa all` still starts the race it obviously meant.
		else
			local needle = string.lower(word)
			for _, name in MapConfig.GetAll() do
				if string.lower(name) == needle then
					mapName = name
					break
				end
			end
			if not mapName then
				warn(string.format("%s /ffa: no map called %q — try %s", tag(player), word,
					table.concat(MapConfig.GetAll(), " / ")))
				return
			end
		end
	end

	local summary, ok = Import("AdminActions").ffaOp(mapName, fill)
	if ok then
		print(string.format("%s /ffa — %s", tag(player), summary))
	else
		warn(string.format("%s /ffa: %s", tag(player), summary))
	end
end

local function cmdMatchClear(_deps: Deps, player: Player, _args: { string })
	Import("MatchDebug").clearSim()
	print(string.format("%s /matchclear", tag(player)))
end

local function cmdMatchCheck(_deps: Deps, _player: Player, _args: { string })
	Import("MatchDebug").checkIsolation()
end

local function cmdMatchSplit(_deps: Deps, _player: Player, _args: { string })
	Import("MatchDebug").startSplit()
end

-- /matchstatus — print every live match's phase / map / players / bots.
local function cmdMatchStatus(_deps: Deps, _player: Player, _args: { string })
	Import("MatchDebug").status()
end

-- /visible [fix] — WHY IS SOMEBODY INVISIBLE. Every hide in the game is one of the states below, and
-- none of them announces itself: a body whose MatchId names a dead match is hidden from every other
-- client for the rest of the session, and the player it happens to sees nothing wrong. `fix` clears the
-- stale ones and reloads a missing body (the same repairs LobbySpawnService's sweep makes on its own).
local function cmdVisible(_deps: Deps, player: Player, args: { string })
	local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
	local MatchManager = Import("MatchManager")
	-- MatchLaunch's travel flag, by name: this is a report, not a code path that should pull it in.
	local TELEPORT_PENDING_ATTR = "TeleportPending"
	local fix = (args[1] or ""):lower() == "fix"
	print(string.format("%s /visible%s", tag(player), if fix then " fix" else ""))
	for _, p in Players:GetPlayers() do
		local matchId = p:GetAttribute(MatchLayer.KART_ATTR)
		local viewId = p:GetAttribute(MatchLayer.VIEW_ATTR)
		local pending = p:GetAttribute(TELEPORT_PENDING_ATTR) == true
		local reasons: { string } = {}
		if not p.Character then
			table.insert(reasons, "NO CHARACTER — invisible to everyone, themselves included")
		end
		if pending then
			table.insert(reasons, "TeleportPending is set — every other client hides them")
		end
		for _, entry in { { MatchLayer.KART_ATTR, matchId }, { MatchLayer.VIEW_ATTR, viewId } } do
			local attr, id = entry[1] :: string, entry[2]
			if typeof(id) == "string" and MatchLayer.isMatch(id) and not MatchManager:IsLive(id) then
				table.insert(reasons, string.format("%s %q names a match that ended", attr, id))
			end
		end
		print(string.format("  %s  MatchId=%q ViewMatchId=%q pending=%s zone=%s body=%s -> %s",
			p.Name, tostring(matchId), tostring(viewId), tostring(pending),
			tostring(p:GetAttribute("Zone")), if p.Character then "yes" else "NONE",
			if #reasons > 0 then table.concat(reasons, " | ") else "visible"))
		if fix and #reasons > 0 then
			if typeof(matchId) == "string" and MatchLayer.isMatch(matchId) and not MatchManager:IsLive(matchId) then
				p:SetAttribute(MatchLayer.KART_ATTR, "")
			end
			if typeof(viewId) == "string" and MatchLayer.isMatch(viewId) and not MatchManager:IsLive(viewId) then
				p:SetAttribute(MatchLayer.VIEW_ATTR, "")
			end
			p:SetAttribute(TELEPORT_PENDING_ATTR, nil)
			if not p.Character then
				p:LoadCharacter()
			end
			print(string.format("  ^ repaired %s", p.Name))
		end
	end
end

-- /matchverbose [on|off] — toggle the gated MatchLog.trace stream (arena slots, vote detail, …).
local function cmdMatchVerbose(_deps: Deps, player: Player, args: { string })
	local MatchLog = Import("MatchLog")
	local arg = (args[1] or ""):lower()
	local on = arg ~= "off" and arg ~= "0" and arg ~= "false"
	MatchLog.setVerbose(on)
	print(string.format("%s /matchverbose: %s", tag(player), if on then "ON" else "off"))
end

-- /leak [mark] — what has grown on this server since the baseline (memory tags, containers, classes).
local function cmdLeak(_deps: Deps, player: Player, args: { string })
	local LeakProbe = Import("LeakProbe")
	print(string.format("%s /leak", tag(player)))
	local op = (args[1] or ""):lower()
	if op == "mark" then
		LeakProbe.mark()
	elseif op == "now" or op == "census" or op == "count" then
		LeakProbe.census()
	elseif #op > 0 and op ~= "report" then
		-- Anything else is a PATH: /leak Workspace/Arenas walks that branch child by child.
		LeakProbe.drill(table.concat(args, " "))
	else
		LeakProbe.report()
	end
end

-- Round-flow dev commands, cutting a LIVE race short. All four relay to AdminActions.roundOp — the
-- same door the panel's ROUND section uses — which picks the round system the caller's race is on.
--   /skip                     cut the current phase (vote / selection / loading / countdown / race /
--                             the post-race hold) short. One phase per call.
--   /endrace [player]         stop racing now and run the real result path (payout, VICTORY / DEFEAT
--                             banner, podium, scoreboard) off the laps actually driven. A named
--                             player is handed 1st.
--   /fastwin [player|none]    fast-forward EVERY phase to the win screen with you (or the named
--                             player) on top. Post-race itself plays at full length -- it's the part
--                             you came to look at.
--   /endmatch                 bin the match outright: teardown, karts gone, everyone home. No payout
--                             and no win screen (that's /endrace). In-lobby matches only.
local function roundCmd(op: string, winnerDefault: boolean)
	return function(_deps: Deps, player: Player, args: { string })
		local winner: Player? = if winnerDefault then player else nil
		local wanted = string.lower(args[1] or "")
		if wanted == "none" or wanted == "any" then
			winner = nil
		elseif args[1] then
			winner = resolveTarget(player, args[1])
			if not winner then
				warn(string.format("%s /%s: no player matching %q", tag(player), op, args[1]))
				return
			end
		end
		local summary, ok = Import("AdminActions").roundOp(player, op, winner and winner.UserId or nil)
		if ok == false then
			warn(string.format("%s /%s: %s", tag(player), op, summary))
		else
			print(string.format("%s /%s: %s", tag(player), op, summary))
		end
	end
end

-- /additem <itemId> [qty] [player] — grant inventory items (goes through the same AddItem the
-- crate/shop paths use, so maxStack + replication behave identically).
local function cmdAddItem(_deps: Deps, player: Player, args: { string })
	local itemId = args[1]
	if not itemId then
		warn(string.format("%s /additem requires <itemId> (see /listitems)", tag(player)))
		return
	end
	if not ItemConfig.get(itemId) then
		warn(string.format("%s /additem unknown itemId %q (see /listitems)", tag(player), itemId))
		return
	end
	local qty = math.max(1, math.floor(tonumber(args[2]) or 1))
	local target = resolveTarget(player, args[3])
	if not target then
		warn(string.format("%s /additem no player matching %q", tag(player), tostring(args[3])))
		return
	end
	local Inventory = Import("InventoryService")
	Inventory:AddItem(target, itemId, qty, AnalyticsConfig.RewardSource.Admin)
	print(string.format("%s granted %d× %q to %s (now ×%d)",
		tag(player), qty, itemId, target.Name, Inventory:GetCount(target, itemId)))
end

local function cmdRemoveItem(_deps: Deps, player: Player, args: { string })
	local itemId = args[1]
	if not itemId then
		warn(string.format("%s /removeitem requires <itemId>", tag(player)))
		return
	end
	local qty = math.max(1, math.floor(tonumber(args[2]) or 1))
	local target = resolveTarget(player, args[3])
	if not target then
		warn(string.format("%s /removeitem no player matching %q", tag(player), tostring(args[3])))
		return
	end
	local Inventory = Import("InventoryService")
	local ok = Inventory:RemoveItem(target, itemId, qty)
	print(string.format("%s /removeitem %q ×%d from %s: %s",
		tag(player), itemId, qty, target.Name, if ok then "ok" else "not enough owned"))
end

local function cmdListItems(_deps: Deps, player: Player, _args: { string })
	print(string.format("%s catalog items:", tag(player)))
	for id, item in ItemConfig.Items do
		print(string.format("  %-16s %s  %s [%s]", id, item.icon, item.name, item.kind))
	end
	-- TOKENS have no rows: their id IS the thing they hand over, so /additem takes one straight
	-- (Config/TokenConfig). Printed here because there is nowhere else to find the spelling.
	print("  token:<Kind>:<id>          a spare to gift or redeem, e.g. token:Abilities:UFO")
	print(`  tempab:<{table.concat(TokenConfig.Durations, "|")}>:<abilityId>   a rental, e.g. tempab:1800:UFO`)
end

-- /grantabilityskin <skinId> [player] — the only acquisition path for ability skins today; the garage
-- skins tab equips owned skins but deliberately refuses to sell locked ones (crate/premium ship later).
local function cmdGrantAbilitySkin(_deps: Deps, player: Player, args: { string })
	local skinId = args[1]
	if not skinId then
		warn(string.format("%s /grantabilityskin requires <skinId> (e.g. UFO_Mothership)", tag(player)))
		return
	end
	local skin, abilityId = AbilitySkinConfig.findSkin(skinId)
	if not (skin and abilityId) then
		warn(string.format("%s /grantabilityskin unknown skinId %q", tag(player), skinId))
		return
	end
	local target = resolveTarget(player, args[2])
	if not target then
		warn(string.format("%s /grantabilityskin no player matching %q", tag(player), tostring(args[2])))
		return
	end
	local granted = Import("AbilitySkinService").GrantAbilitySkin(target, skinId, AnalyticsConfig.RewardSource.Admin)
	print(string.format("%s %s %q (%s skin for %s) to %s",
		tag(player),
		if granted then "granted" else "already owned",
		skinId, skin.Rarity, abilityId, target.Name))
end

-- /resetdots [player] — forget every "seen" mark, so each owned cosmetic goes back to being NEW and
-- the garage lights its whole trail again. Repairs a profile whose seen list outlived its wardrobe.
local function cmdResetDots(_deps: Deps, player: Player, args: { string })
	local target = resolveTarget(player, args[1])
	if not target then
		warn(string.format("%s /resetdots no player matching %q", tag(player), tostring(args[1])))
		return
	end
	local n = Import("CosmeticSeenService").ResetSeen(target)
	print(string.format("%s /resetdots %s — %d owned cosmetic(s) are NEW again", tag(player), target.Name, n))
end

-- /wipe [full] [player] — reset a profile to DataTemplate: every kart, skin, volt, level, quest and
-- setting back to a first-join account, live, no rejoin needed.
--
-- Robux-bought things survive unless `full` is typed: a wipe can't refund a gamepass, and clearing
-- PurchaseIdCache lets an unconsumed receipt grant a second time. Role survives for the same kind of
-- reason — it was granted by staff, not earned in game.
local WIPE_KEEP: { [string]: true } = {
	OwnedGamepasses = true,
	PurchaseIdCache = true,
	GiftHistory = true,
	RobuxSpent = true,
	Role = true,
	RoleHidden = true,
}
local WIPE_ARM_WINDOW = 20
local wipeArmed: { [number]: { key: string, at: number } } = {}

local function cmdWipe(deps: Deps, player: Player, args: { string })
	local full = string.lower(args[1] or "") == "full"
	local target = resolveTarget(player, if full then args[2] else args[1])
	if not target then
		warn(string.format("%s /wipe no player matching %q", tag(player), tostring(if full then args[2] else args[1])))
		return
	end
	if not deps.DataService:GetProfile(target) then
		warn(string.format("%s /wipe %s has no loaded profile", tag(player), target.Name))
		return
	end

	local key = string.format("%d:%s", target.UserId, tostring(full))
	local armed = wipeArmed[player.UserId]
	if not broadcasting and not (armed and armed.key == key and os.clock() - armed.at < WIPE_ARM_WINDOW) then
		wipeArmed[player.UserId] = { key = key, at = os.clock() }
		warn(string.format("%s /wipe would ERASE %s's whole profile%s. Run the same command again within %ds to do it.",
			tag(player), target.Name,
			if full then " INCLUDING gamepasses, Robux receipts and role" else " (Robux purchases + role kept)",
			WIPE_ARM_WINDOW))
		return
	end
	wipeArmed[player.UserId] = nil

	if not deps.DataService:Wipe(target, if full then nil else WIPE_KEEP) then
		warn(string.format("%s /wipe %s failed — profile went away mid-command", tag(player), target.Name))
		return
	end
	print(string.format("%s /wipe %s — profile reset to defaults%s. Rejoin to re-run the first-join flows.",
		tag(player), target.Name, if full then " (FULL: purchases and role gone too)" else ""))
end

-- /banner <kind> [off] — slam a race banner (overtime / victory / defeat / lap1) onto YOUR screen.
-- Case-insensitive; matched against Config.BannerConfig so a new banner needs no command change.
local function cmdBanner(_deps: Deps, player: Player, args: { string })
	local BannerConfig = require(ReplicatedStorage.Config.BannerConfig)
	local wanted = string.lower(args[1] or "")
	if wanted == "off" then
		Network:FireClient("ShowBanner", player, { kind = "off" })
		print(string.format("%s /banner off", tag(player)))
		return
	end
	local names = {}
	for name in BannerConfig do
		table.insert(names, name)
	end
	table.sort(names)
	local match: string? = nil
	for _, name in names do
		if string.lower(name) == wanted then
			match = name
			break
		end
	end
	if not match then
		warn(string.format("%s /banner <%s> [off]", tag(player), table.concat(names, "|")))
		return
	end
	Network:FireClient("ShowBanner", player, { kind = match })
	print(string.format("%s /banner %s", tag(player), match))
end

-- /preloadaudit — YOUR client prints AssetPreload.audit() into your own F9 console: failed fetches
-- (with TimedOut vs Failure per id), boot state, and the hidden/unfetched split for the screen. The
-- audit is client state, so the server can only ask; a live client has no other way to run it.
local function cmdPreloadAudit(_deps: Deps, player: Player, _args: { string })
	Network:FireClient("PreloadAudit", player, {})
	print(string.format("%s /preloadaudit: printed to your F9 console (Log tab)", tag(player)))
end

-- /navarrow <wrongway|offroad|stopped|stalled|off> — hold one lost-driver state down on YOUR screen.
-- Each reason drives a different set of surfaces, which is the whole point of being able to pick one:
-- wrongway is the flashing banner + red wash + arrows, offroad is the OFF THE ROAD panel + arrows,
-- and stopped/stalled are the wordless ones (arrows only). Earning any of them for real means driving
-- backwards for a couple of seconds or parking 100 studs off the line, which is not a thing you can do
-- while looking at the art. The client runs its REAL tick under this, so what shows up is the feature.
--
-- The road arrows still need a map, so in the lobby you get the panels and nothing on the ground.
local NAV_REASONS = {
	wrongway = "wrongWay", wrong = "wrongWay", ww = "wrongWay",
	offroad = "offLine", offline = "offLine", road = "offLine", line = "offLine",
	stopped = "stopped", afk = "stopped",
	stalled = "stalled", stuck = "stalled",
}

local function cmdNavArrow(_deps: Deps, player: Player, args: { string })
	local raw = string.lower(args[1] or "")
	if raw == "" or raw == "off" or raw == "clear" or raw == "none" then
		Network:FireClient("NavArrowPreview", player, { reason = "" })
		print(string.format("%s /navarrow off: real detector back", tag(player)))
		return
	end
	local wanted = NAV_REASONS[raw]
	if not wanted then
		-- Every line here is mirrored onto the caller's screen, which fits 42 characters on one line,
		-- so the usage names the SHORT aliases rather than the canonical spellings.
		warn(string.format("%s /navarrow wrong|road|stopped|stalled|off", tag(player)))
		return
	end
	Network:FireClient("NavArrowPreview", player, { reason = wanted })
	print(string.format("%s /navarrow %s held; off to clear", tag(player), wanted))
end

-- /volthud [amount|off] — hold the Volts wallet's payout window open on YOUR screen, wherever you are
-- standing: the lobby wallet, the garage's own pill, or the transient one a race raises for a couple of
-- seconds. That window is the whole problem with looking at this — it is 2.6s long and only opens when
-- Volts actually land. An amount also throws that many bolts at it. Nothing is paid.
local function cmdVoltHud(_deps: Deps, player: Player, args: { string })
	local raw = string.lower(args[1] or "")
	if raw == "off" or raw == "clear" or raw == "none" then
		Network:FireClient("VoltHudPreview", player, { on = false })
		print(string.format("%s /volthud off", tag(player)))
		return
	end
	local amount = math.clamp(math.floor(tonumber(raw) or 40), 0, 9999)
	Network:FireClient("VoltHudPreview", player, { on = true, amount = amount })
	print(string.format("%s /volthud held (+%d bolts); off to release", tag(player), amount))
end

-- /testinvite [party|1v1] — put the shared Accept/Decline popup on YOUR screen, with your own name on
-- it. Both real ones need a second player to send one, which is not something you can arrange while
-- looking at the animation. Answering it prints and nothing else: no party, no duel, no server state.
local function cmdTestInvite(_deps: Deps, player: Player, args: { string })
	local raw = string.lower(args[1] or "")
	local kind = if raw == "party" or raw == "invite" then "party" else "duel"
	Network:FireClient("RequestPromptPreview", player, { kind = kind, from = senderName(player) })
	print(string.format("%s /testinvite %s — answering it does nothing", tag(player), kind))
end

-- /overtime [off] — put YOUR OWN client in sudden death without racing one: the OVERTIME banner
-- slams and the music drops into the final-stretch set (the same one the last 30 seconds of a race
-- use — louder, and looping). `off` hands you back to the lobby music. Client-side only: a live
-- match, if there is one, keeps running exactly as it was.
local function cmdOvertime(_deps: Deps, player: Player, args: { string })
	if string.lower(args[1] or "") == "off" then
		Network:FireClient("RoundPhase", player, { phase = Enums.Phase.Intermission, duration = 0 })
		print(string.format("%s /overtime off — music + banner cleared", tag(player)))
		return
	end
	Network:FireClient("RaceOvertime", player, { duration = RoundConfig.OvertimeDuration })
	print(string.format("%s /overtime — %ds sudden death simulated (banner + finale music). "
		.. "The HUD clock only re-bases if you are actually racing. /overtime off to clear",
		tag(player), RoundConfig.OvertimeDuration))
end

-- Centred on the caller's kart when the map has nothing better, same as the panel's card --
-- otherwise a lobby summon can arrive somewhere nobody is looking.
-- /size <scale|big|small|reset> [player] — the chat door onto AdminActions.sizeOp, so it moves the
-- model, the hitbox, the contact mass and the camera together exactly like the panel's Size cards.
-- big/small step off the CURRENT size, so you can dial one in by eye without picking a number.
local SIZE_STEP = 1.4

-- /speed [amount|off] [player] — a HELD top-speed bonus, not a boost pad: it is re-stamped until
-- /speed off or a /reset, so the whole server can be left fast for as long as the bit is funny.
--
-- Server-wide is the point of it, and it needs no special case to get there: `/speed 250 all` is
-- everyone here, `/speed 250 all global` is everyone everywhere, through the same two words every
-- other command uses.
local SPEED_DEFAULT = 200

local function cmdSpeed(_deps: Deps, player: Player, args: { string })
	local raw = string.lower(args[1] or "")
	local off = raw == "off" or raw == "stop" or raw == "normal" or raw == "reset"
	local mag = if off then 0 else (tonumber(raw) or SPEED_DEFAULT)
	if not off and raw ~= "" and not tonumber(raw) then
		-- The first word was meant as the target ("/speed bob"), not the amount.
		mag = SPEED_DEFAULT
	end

	local who = if off or tonumber(raw) or raw == "" then args[2] else args[1]
	local target = resolveTarget(player, who)
	if not target then
		warn(string.format("%s /speed [amount|off] [player] — no player matching %q", tag(player), tostring(who)))
		return
	end

	local summary, ok = Import("AdminActions").speedOp({ target.UserId }, mag)
	if ok then
		print(string.format("%s %s → %s", tag(player), summary, target.DisplayName))
	else
		warn(string.format("%s %s", tag(player), summary))
	end
end

local function cmdSize(_deps: Deps, player: Player, args: { string })
	local raw = string.lower(args[1] or "")
	local scale: number?, step: number? = nil, nil
	if raw == "" then
		warn(string.format("%s /size <0.15-6 | big | small | reset> [player]", tag(player)))
		return
	elseif raw == "reset" or raw == "off" or raw == "normal" then
		scale = 1
	elseif raw == "big" or raw == "bigger" or raw == "+" then
		step = SIZE_STEP
	elseif raw == "small" or raw == "smaller" or raw == "-" then
		step = 1 / SIZE_STEP
	else
		scale = tonumber(raw)
		if not scale then
			warn(string.format("%s /size: %q isn't a number — try /size 3, /size big, /size reset", tag(player), raw))
			return
		end
	end

	local target = resolveTarget(player, args[2])
	if not target then
		warn(string.format("%s /size no player matching %q", tag(player), tostring(args[2])))
		return
	end
	local summary, ok = Import("AdminActions").sizeOp({ target.UserId }, scale, step)
	if ok then
		print(string.format("%s %s → %s", tag(player), summary, target.DisplayName))
	else
		warn(string.format("%s %s", tag(player), summary))
	end
end

local function cmdMothership(_deps: Deps, player: Player, _args: { string })
	local Karts = require(ReplicatedStorage.Scripts.Abilities.Util.Karts)
	if Import("AdminMothership").summon(Karts.getPos(Karts.findByOwner(player.UserId))) then
		print(string.format("%s /mothership summoned", tag(player)))
	else
		warn(string.format("%s /mothership: one's already up there", tag(player)))
	end
end

local GOLD = { Rank = RarityConfig.rank("Legendary"), Tries = 40 }

-- One drop from a crate's own table, as the { kind, id, qty } triple the reveal draws.
local function wheelRoll(crateId: string)
	local drops = CrateConfig.dropsFor(crateId)
	local drop = drops and CrateConfig.roll(drops)
	local rewards = if drop then CatalogKinds.rewardsOf(drop) else nil
	return rewards and rewards[1]
end

-- What a bare /wheel rolls. Deliberately the FREE wheel: rolling across every crate meant half of a
-- `/wheel x10` came out of the paid one, which is 100% ability skins, and a test of "what does a wheel
-- drop" answered with the wrong table's odds.
local DEFAULT_CRATE = "crate_basic"

local function anyCrate(): string
	local ids = {}
	for id in CrateConfig.Crates do
		table.insert(ids, id)
	end
	table.sort(ids)
	return ids[math.random(#ids)]
end

local WHEEL_MAX = 10 -- more than the client lays out cleanly, and past a point it is just noise

-- Pulls a count out of the args and hands back the rest. Written `x5` or plainly `5`; a bare 1 is what
-- every /wheel already does, so only 2+ counts, which also keeps a player literally named "5" reachable.
local function wheelCount(args: { string }): (number, { string })
	local rest = {}
	local count = 1
	-- Tracked as "have we taken one yet", NOT as `count == 1`: those read the same until somebody types
	-- the count they meant. `x1` left the token in `rest`, where the next reader took it for the
	-- player's name and the command answered "no player matching \"x1\"" instead of handing over a wheel.
	local took = false
	for _, word in args do
		local n = tonumber(string.match(word, "^x(%d+)$") or (string.match(word, "^%d+$") and word))
		if n and n >= 1 and not took then
			count = math.clamp(n, 1, WHEEL_MAX)
			took = true
		else
			table.insert(rest, word)
		end
	end
	return count, rest
end

-- /testchat [player] — one of every economy chat line, on ONE screen. Real composer, real colours,
-- real [Server] / [Global] tag; only the delivery is redirected, so checking the wording can't put a
-- fake Mythic pull in front of every live server. The rolls are drawn from the crates' own tables,
-- and the Mothership line is forced because it is the one the global tier exists for.
local function cmdTestChat(_deps: Deps, player: Player, args: { string })
	local target = resolveTarget(player, args[1]) or player
	local ChatAnnounce = Import("ChatAnnounce")
	ChatAnnounce.withPreview(target, function()
		for _, crateId in { "crate_basic", "crate_gold" } do
			local rolled = wheelRoll(crateId)
			if rolled then
				ChatAnnounce.unboxed(target, { rolled }, crateId)
			end
		end
		ChatAnnounce.unboxed(target, { { kind = "AbilitySkins", id = "UFO_Mothership" } }, "crate_gold")
		ChatAnnounce.gifted(target, player, "Paints", "Rainbow")
		ChatAnnounce.giftedNamed(target.DisplayName, player, "One Exclusive Wheel")
		ChatAnnounce.kartWon(target, player, "HoverKart", "Mythic")
	end)
	print(string.format("%s /testchat → %s", tag(player), target.DisplayName))
end

-- /cover [seconds] [player] — play the zone-transition cover without going anywhere. The animation is
-- normally only reachable by actually travelling between the lobby, training and an arena, which is a
-- slow way to look at a 0.6s wipe. Default hold is long enough to watch the loading loop run.
local COVER = { Default = 3, Max = 30 }
local function cmdCover(_deps: Deps, player: Player, args: { string })
	local seconds = tonumber(args[1])
	-- The count is optional, so a first word that isn't a number is the target ("/cover bob").
	local who = if seconds then args[2] else args[1]
	seconds = math.clamp(seconds or COVER.Default, 0.1, COVER.Max)

	local target = resolveTarget(player, who)
	if not target then
		warn(string.format("%s /cover: no player matching %q", tag(player), tostring(who)))
		return
	end
	Network:FireClient("ZoneCover", target, seconds)
	print(string.format("%s /cover %.1fs → %s", tag(player), seconds, target.DisplayName))
end

-- /wheel [crateId | Kind:id | gold] [xN] [player] — play the prize-wheel reveal on someone, off
-- DEFAULT_CRATE's table unless a crate is named. It lands in
-- the world at THEIR feet and everyone nearby watches it happen, so this is broadcast rather than sent
-- to the one screen (the client anchors it on the player it is given).
-- Nothing is granted: this is the ANIMATION, and /give is how anything actually changes hands.
local function cmdWheel(_deps: Deps, player: Player, args: { string })
	local count: number
	count, args = wheelCount(args)
	local spec = args[1]
	local reward, consumed = nil, false
	-- How to roll ANOTHER one, for a repeat count. Left nil where the spec named an exact reward: that
	-- one repeats verbatim, because asking for five of a thing and getting five different things is not
	-- what was asked. A crate (or no spec at all) re-rolls, so `xN` fans out across its table.
	local reroll: (() -> any)? = nil

	if spec and string.find(spec, ":", 1, true) then
		consumed = true
		local kind, id = string.match(spec, "^([^:]+):(.+)$")
		local lower = string.lower(kind or "")
		for name in CatalogKinds.Kinds do
			if string.lower(name) == lower then
				kind = name
			end
		end
		if lower == "volts" then
			reward = { kind = "Volts", id = "Volts", qty = tonumber(id) or 500 }
		elseif lower == "items" then
			reward = { kind = "Items", id = id, qty = 1 }
		elseif CatalogKinds.Kinds[kind] then
			reward = { kind = kind, id = id }
		else
			warn(string.format("%s /wheel: no kind %q — try Karts/Abilities/Paints/ModelSkins/AbilitySkins/Items/Volts",
				tag(player), tostring(kind)))
			return
		end
	elseif spec and CrateConfig.isCrate(spec) then
		consumed = true
		reroll = function()
			return wheelRoll(spec)
		end
		reward = reroll()
	elseif spec and string.lower(spec) == "gold" then
		consumed = true
		-- Rerolled rather than given a second reveal path: the shell is picked from the TIER, so
		-- "make it gold" really means "roll me a good one".
		reroll = function()
			for _ = 1, GOLD.Tries do
				local rolled = wheelRoll(anyCrate())
				if rolled and RarityConfig.rank(CatalogKinds.look(rolled).rarity) >= GOLD.Rank then
					return rolled
				end
			end
			return nil
		end
		reward = reroll()
	end

	-- The spec is optional, so a first word nothing above claimed is the target ("/wheel bob").
	local who = if consumed then args[2] else args[1]
	local target = resolveTarget(player, who)
	if not target then
		warn(string.format("%s /wheel: no player matching %q", tag(player), tostring(who)))
		return
	end
	if not reward then
		reroll = reroll or function()
			return wheelRoll(DEFAULT_CRATE)
		end
		reward = reroll()
	end
	if not reward then
		warn(string.format("%s /wheel: nothing to roll — every crate table is empty", tag(player)))
		return
	end

	Network:FireAllClients("WheelReveal", reward, target)
	local look = CatalogKinds.look(reward)
	print(string.format("%s /wheel %s (%s) → %s%s", tag(player), look.name, look.rarity, target.DisplayName,
		if count > 1 then string.format(" (x%d)", count) else ""))
	if count <= 1 then
		return
	end
	-- The rest are staggered so they are THROWN one after another rather than all on one frame, and
	-- each is rolled fresh where the spec was a crate — five identical prizes is a worse test than five
	-- different ones, and an explicit Kind:id still repeats exactly as asked.
	for i = 2, count do
		task.delay((i - 1) * 0.45, function()
			if not target.Parent then
				return
			end
			Network:FireAllClients("WheelReveal", (reroll and reroll()) or reward, target)
		end)
	end
end

-- /rollsim [crateId] [n] — roll a crate's real table n times and print what came out. Grants nothing
-- and shows nobody a wheel; the same CrateConfig.roll the payout uses, so the tally IS the odds.
-- Ten opens cannot measure a 0.04% row, and this is what to reach for instead of guessing from them.
local SIM = { Default = 10000, Max = 200000 }
local function cmdRollSim(_deps: Deps, player: Player, args: { string })
	local crateId, n = DEFAULT_CRATE, SIM.Default
	for _, word in args do
		local asked = tonumber(string.match(word, "^x?(%d+)$"))
		if asked then
			n = math.clamp(asked, 1, SIM.Max)
		elseif CrateConfig.isCrate(word) then
			crateId = word
		end
	end

	local drops = CrateConfig.dropsFor(crateId)
	if not drops or #drops == 0 then
		warn(string.format("%s /rollsim: %q is not a crate", tag(player), crateId))
		return
	end

	local indexOf = {}
	for i, drop in drops do
		indexOf[drop] = i
	end
	local hits = table.create(#drops, 0)
	local byKind: { [string]: number } = {}
	for _ = 1, n do
		local drop = CrateConfig.roll(drops)
		local i = drop and indexOf[drop]
		if i then
			hits[i] += 1
			local first = CatalogKinds.rewardsOf(drop)[1]
			local kind = if first then first.kind else "?"
			byKind[kind] = (byKind[kind] or 0) + 1
		end
	end

	local odds = CrateConfig.oddsFor(crateId)
	print(string.format("%s /rollsim %s x%d", tag(player), crateId, n))
	for i, drop in drops do
		local first = CatalogKinds.rewardsOf(drop)[1]
		print(string.format("  %-26s %6d   rolled %7.4f%%   table %7.4f%%",
			if first then CatalogKinds.look(first).name else "?", hits[i], hits[i] / n * 100, odds[i] or 0))
	end
	for kind, count in byKind do
		print(string.format("  [%s] %d  (%.4f%%, 1 in %s)", kind, count, count / n * 100,
			if count > 0 then string.format("%.0f", n / count) else "never"))
	end
end

-- /gunner <player> — put anyone but yourself on the back of your kart with a rocket launcher and a
-- fire button. /gunner off drops them. Works in a match and in training; you both have to be in the
-- SAME one (GunnerService compares layers exactly, so nobody reaches across matches).
local function cmdGunner(_deps: Deps, player: Player, args: { string })
	local GunnerService = Import("GunnerService")
	local GunnerConfig = require(ReplicatedStorage.Config.GunnerConfig)
	-- Answers on the caller's SCREEN too: this one is meant to be run in a live game, where the
	-- server console isn't visible and a silent refusal reads as a broken command.
	local function say(text: string)
		Network:FireClient(GunnerConfig.StateRemote, player, { notice = text })
	end

	-- `/gunner ride <player>` is the command turned around: it puts YOU on THEIR back seat. Same
	-- mount, driver and rider swapped -- the only reason it needed a verb is that the bare form
	-- already means "give me a rider", and a content creator wants both directions.
	local first = string.lower(args[1] or "")
	if first == "ride" or first == "me" or first == "join" or first == "hop" then
		local host = resolveTarget(player, args[2])
		if not host or host == player then
			warn(string.format("%s /gunner ride <player> — whose back seat? (no player matching %q)",
				tag(player), tostring(args[2])))
			say("Usage: /gunner ride <player>   ·   climb onto THEIR kart")
			return
		end
		local ok, why = GunnerService.mount(host, player)
		if ok then
			print(string.format("%s /gunner ride: you are on %s's back seat — fire with the button (or F)",
				tag(player), host.Name))
			say(`You are riding {host.Name}'s kart`)
		else
			warn(string.format("%s /gunner ride failed: %s", tag(player), tostring(why)))
			say(`Can't: {tostring(why)}`)
		end
		return
	end

	local who = args[1]
	local off = who ~= nil and (string.lower(who) == "off" or string.lower(who) == "stop")
	-- A bare /gunner drops the rider only when there IS one; otherwise it's someone reaching for the
	-- command without knowing its shape, and a refusal would read as the command being broken.
	-- dropRidesFor, not dismount: since `/gunner ride` exists you can be at either end of a ride, and
	-- dismount only knows how to let go of the DRIVER's. This ends whichever one you are in.
	local riding = GunnerService.riderOf(player.UserId) ~= nil or GunnerService.driverOf(player.UserId) ~= nil
	if off or (who == nil and riding) then
		if riding then
			GunnerService.dropRidesFor(player.UserId)
			print(string.format("%s /gunner off — ride ended", tag(player)))
			say("Ride ended")
		else
			say("You are not in a ride")
		end
		return
	end
	if who == nil then
		print(string.format("%s /gunner <player> — put someone on your back seat; /gunner off drops them", tag(player)))
		say("Usage: /gunner <player>   ·   /gunner off to drop them")
		return
	end

	local target = resolveTarget(player, who)
	if not target then
		warn(string.format("%s /gunner <player> — no player matching %q", tag(player), tostring(who)))
		say(`No player matching "{who}"`)
		return
	end
	local ok, why = GunnerService.mount(player, target)
	if ok then
		print(string.format("%s /gunner: %s is riding your back seat — they fire with the button (or F)",
			tag(player), target.Name))
		say(`{target.Name} is on your back seat`)
	else
		warn(string.format("%s /gunner failed: %s", tag(player), tostring(why)))
		say(`Can't: {tostring(why)}`)
	end
end

-- /duo [2|3|4] — start a duo-gunner race with whoever is standing in the lobby. Teams are PAIRS, so
-- the number is how many of them: 2 = 2v2, 4 = 2v2v2v2. The party votes a map as usual, then each
-- pair picks who drives and who takes the back seat (DuoMode). /duo status lists who'd be pulled in.
local function cmdDuo(_deps: Deps, player: Player, args: { string })
	-- Blocked HERE as well as at the mount: a duo match that forms and then can't seat its gunners
	-- leaves every shooter kartless in a race they can't drive.
	if not require(ReplicatedStorage.Config.GunnerConfig).Enabled then
		warn(string.format("%s /duo — the gunner is disabled (GunnerConfig.Enabled)", tag(player)))
		return
	end
	local DuoService = Import("DuoService")
	local verb = if args[1] then string.lower(args[1]) else nil

	if verb == "status" then
		print(string.format("%s /duo status — %s", tag(player), DuoService.status(player)))
		return
	end

	local teams = tonumber(verb)
	if verb ~= nil and verb ~= "start" and teams == nil then
		warn(string.format("%s /duo [2|3|4]   ·   /duo status", tag(player)))
		return
	end

	local ok, msg = DuoService.start(player, teams)
	if ok then
		print(string.format("%s /duo: %s", tag(player), msg))
	else
		warn(string.format("%s /duo: %s", tag(player), msg))
	end
end

-- /testwin [n] [lose] [team] [cam] [karts [map]] [off] — put the authored win screen on YOUR screen
-- without racing. Fires the real ShowBanner + WinnerShowcase + Scoreboard remotes at the caller only,
-- so the VICTORY slam, the banner, the stat cards and the rematch bar each run their real reveal
-- against fake rows.
--   n      1-8 racers to fake (default 3); you finish 1st, the rest are other players then CPUs
--   lose   finish LAST instead — the defeat half of the screen (red wash, "YOU LOST", no fanfare)
--   team   split them into two teams — the team-match layout (Slot1 only, "{TEAM} TEAM WINS")
--   karts  stage the WORLD showcase too: load a map, pose placeholder karts on its podium Spots and
--          use the payload PodiumShowcase built from them, so the cards are checked against the real
--          framing. Add a map name (desert/forest/studs/underwater) to pick one; default Desert.
--   cam    take the camera + freeze kart views without staging a map (the bare cinematic path)
--   off    clear it: sweeps any staged map and sends an Intermission phase to the caller
-- The default is neither — UI only, no camera, no map, which is what makes it runnable in the lobby.
local TESTWIN = {
	Duration = 20, -- banner hold; longer than the real ShowcaseTime so it can be iterated on
	Lead = 0.35, -- banner before cards, mirroring Match's showcase -> Scoreboard gap
	BannerLead = 2.9, -- VICTORY slam before the showcase; Match's RESULT_BANNER_LEAD
	Linger = 3, -- extra seconds the staged map outlives the cinematic before it is swept
	Offset = Vector3.new(0, 2000, 0), -- staged well clear of any live arena
}

-- A staged world showcase from `/testwin karts`: a real map instance with placeholder karts posed on
-- its podium. Module-scoped so `/testwin off`, or the next /testwin, tears the previous one down --
-- an orphaned map instance is the one thing this command could leave behind.
local testWinStage: { destroy: () -> (), gen: number }? = nil
local testWinGen = 0

local function clearTestWinStage()
	local stage = testWinStage
	testWinStage = nil
	if stage then
		pcall(stage.destroy)
	end
end

-- A map name from the loose args, matched case-insensitively ("desert" -> Desert). Asks MapService
-- where the library lives rather than naming the path: it moved to ServerStorage, and one more copy
-- of the old path here is exactly how a move ends up half-done.
local function resolveMapName(tokens: { string }): string?
	local maps = Import("MapService").library()
	if not maps then
		return nil
	end
	for _, token in tokens do
		for _, m in maps:GetChildren() do
			if string.lower(m.Name) == string.lower(token) then
				return m.Name
			end
		end
	end
	return nil
end

-- Load `mapName`, drop a placeholder kart on each podium Spot, and hand back the REAL showcase payload
-- -- PodiumShowcase.build/present, the same two calls Match makes -- so what you are looking at is the
-- production framing, not a mock of it. nil if the map or its Showcase markers are missing.
local function stageTestWinPodium(mapName: string, results: { any }, player: Player): any?
	-- Lifted clear of its baked coords so this can't land on top of a match already running the same
	-- map. The whole clone translates together, so the Showcase markers stay consistent with it.
	local handle = Import("MapService"):LoadInstance(mapName, TESTWIN.Offset)
	if not handle then
		return nil
	end
	local base = ReplicatedStorage:FindFirstChild("KartTemplates")
	base = base and base:FindFirstChild("Base")
	local templates: { Model } = {}
	for _, m in (base and base:GetChildren() or {}) do
		if m:IsA("Model") then
			table.insert(templates, m)
		end
	end
	table.sort(templates, function(a, b)
		return a.Name < b.Name
	end)
	if #templates == 0 then
		handle.destroy()
		return nil
	end

	-- Under the map root, so destroying the handle takes the karts with it: one cleanup path.
	local folder = Instance.new("Folder")
	folder.Name = "TestWinKarts"
	folder.Parent = handle.root

	for i, row in results do
		local template = templates[((i - 1) % #templates) + 1]
		local kart = template:Clone()
		for _, d in kart:GetDescendants() do
			if d:IsA("BasePart") then
				d.Anchored = true -- nothing drives these; the podium poses them and they hold
				d.CanCollide = false
			end
		end
		kart:SetAttribute("OwnerUserId", row.userId) -- how PodiumShowcase matches a kart to a result row
		row.kartId = template.Name
		kart.Parent = folder
	end

	local showcase = Import("PodiumShowcase").build(results, folder, handle.gameLogic(), TESTWIN.Duration)
	if not showcase then
		handle.destroy()
		return nil
	end
	Import("PodiumShowcase").present(showcase)

	-- StreamingEnabled is on, and content streams around the CHARACTER. Leaving it in the lobby while
	-- the camera flies to a map 2000 studs up shows a void, so park the character just behind the
	-- showcase camera (out of shot, anchored so it can't fall) and ask the client to stream there.
	-- Undone by the teardown below, which is also what `/testwin off` runs.
	local restoreChar: (() -> ())? = nil
	local camCF = showcase.payload.cameraCFrame
	local char = player.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	if typeof(camCF) == "CFrame" and hrp and hrp:IsA("BasePart") then
		local home = char:GetPivot()
		local wasAnchored = hrp.Anchored
		local focus = showcase.payload.focusPosition or (camCF :: CFrame).Position
		local back = ((camCF :: CFrame).Position - focus).Unit * 8
		char:PivotTo(CFrame.new((camCF :: CFrame).Position + back + Vector3.new(0, 2, 0)))
		hrp.Anchored = true
		restoreChar = function()
			hrp.Anchored = wasAnchored
			if char.Parent then
				char:PivotTo(home)
			end
		end
		pcall(function()
			player:RequestStreamAroundAsync((camCF :: CFrame).Position, 5)
		end)
	end

	testWinGen += 1
	local myGen = testWinGen
	testWinStage = {
		gen = myGen,
		destroy = function()
			if restoreChar then
				pcall(restoreChar)
			end
			handle.destroy()
		end,
	}
	task.delay(TESTWIN.Duration + TESTWIN.Linger, function()
		if testWinStage and testWinStage.gen == myGen then
			clearTestWinStage()
		end
	end)
	return showcase.payload
end

local function cmdTestWin(_deps: Deps, player: Player, args: { string })
	local flags: { [string]: boolean } = {}
	local words: { string } = {}
	local count = 3
	for _, a in args do
		local n = tonumber(a)
		if n then
			count = math.clamp(math.floor(n), 1, 8)
		else
			flags[string.lower(a)] = true
			table.insert(words, a)
		end
	end

	if flags.off then
		clearTestWinStage()
		Network:FireClient("RoundPhase", player, { phase = Enums.Phase.Intermission, duration = 0 })
		print(string.format("%s /testwin off — cleared", tag(player)))
		return
	end

	-- Every run supersedes the last: sweep any staged map (and un-park the character) up front, or a
	-- second /testwin would orphan the first map — its own sweep is generation-guarded and would no
	-- longer recognise it — and would save the arena as the character's "home" to return to.
	clearTestWinStage()

	local isTeam = flags.team == true
	if isTeam then
		count = math.max(count, 4) -- FFA is decided by team SIZE: below 4 every team still has one member
	end
	if flags.lose then
		count = math.max(count, 2) -- somebody has to finish ahead of you
	end

	local pool: { Player } = { player }
	for _, p in Players:GetPlayers() do
		if p ~= player then
			table.insert(pool, p)
		end
	end

	local results: { any } = {}
	for i = 1, count do
		local p = pool[i]
		local uid = if p then p.UserId else -i
		table.insert(results, {
			userId = uid,
			name = if p then p.Name else `CPU {i}`,
			kartId = "Kart1",
			teamId = if isTeam then (if i <= math.ceil(count / 2) then 1 else 2) else uid,
			position = i,
			lap = 3,
			finished = true,
			won = i == 1,
			coins = math.max(25, 260 - (i - 1) * 55),
			raceTime = 74.5 + (i - 1) * 6.3,
		})
	end

	-- `lose` puts you in last place instead of first, by trading identities with the back row — the only
	-- way to see the defeat half of the end screen (red wash, "YOU LOST", no fanfare) without losing one.
	if flags.lose then
		local first, last = results[1], results[#results]
		first.userId, last.userId = last.userId, first.userId
		first.name, last.name = last.name, first.name
		if not isTeam then
			first.teamId, last.teamId = last.teamId, first.teamId -- in FFA a racer's team IS their id
		end
	end

	-- `karts` stages the real thing: a map instance, karts posed on its podium, and the payload
	-- PodiumShowcase itself produced (its Camera marker, its focus centroid). Falls back to the flat
	-- UI test if the map can't be staged, so the command always shows you something.
	local mapName = if flags.karts then (resolveMapName(words) or "Desert") else nil
	local payload = if mapName then stageTestWinPodium(mapName, results, player) else nil
	local staged = payload ~= nil
	if flags.karts and not staged then
		warn(string.format("%s /testwin karts — could not stage %q; falling back to the UI-only test",
			tag(player), tostring(mapName)))
	end

	if not payload then
		-- No world staged, so spell the banner ourselves: the winning team in a team match, the podium
		-- in FFA. Same shape PodiumShowcase.build hands the client (rows + rank).
		local winners: { any } = {}
		for _, e in results do
			if if isTeam then e.teamId == 1 else #winners < 3 then
				local row = table.clone(e)
				row.rank = #winners + 1
				table.insert(winners, row)
			end
		end
		local teams: { [string]: any } = {}
		for _, e in results do
			teams[tostring(e.userId)] = e.teamId
		end
		local root = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
		local anchor = if root and root:IsA("BasePart") then (root :: BasePart).CFrame else CFrame.new()
		payload = {
			anchorCFrame = anchor,
			focusPosition = anchor.Position,
			winners = winners,
			teamId = if isTeam then 1 else results[1].teamId,
			teams = teams,
			isTeam = isTeam,
			duration = TESTWIN.Duration,
			uiOnly = not flags.cam,
		}
	end

	-- The full-screen VICTORY / DEFEAT slam runs AHEAD of the showcase in a real match, so the test has
	-- to lead with it too — otherwise the one part of the end screen this command can't check is the
	-- first thing the player sees.
	Network:FireClient("ShowBanner", player, { kind = if results[1].userId == player.UserId then "Victory" else "Defeat" })
	task.delay(TESTWIN.BannerLead, function()
		Network:FireClient("WinnerShowcase", player, payload)
		task.delay(TESTWIN.Lead, function()
			Network:FireClient("Scoreboard", player, results)
		end)
	end)

	print(string.format("%s /testwin %d racers, %s%s — Leave dismisses it, /testwin off force-clears",
		tag(player), count, if isTeam then "team" else "ffa",
		if staged then (", podium staged on " .. tostring(mapName)) elseif flags.cam then ", camera + freeze" else ""))
end

-- /day, /night, /lighting <day|night|auto> — force the lobby's day/night half for the whole server.
-- `mode` is fixed for the aliases; /lighting reads it from the argument so "auto" is reachable.
local function lightingCmd(mode: string?)
	return function(_deps: Deps, player: Player, args: { string })
		local requested = mode or string.lower(args[1] or "")
		local ok, summary = Import("AdminActions").setLobbyLighting(requested)
		if ok then
			print(string.format("%s /lighting %s", tag(player), summary))
		else
			warn(string.format("%s /lighting: %s", tag(player), summary))
		end
	end
end

-- /task — dev manager for daily quests (see QuestService.Dev*). Subcommands:
--   /task [list] [player]                — print the target's rolled set + progress + streak
--   /task complete [what] [player]       — force-complete (pays + toasts). `what` is a slot (1..3), an
--                                          id, "all", or nothing at all = the next unfinished one.
--   /task progress [what] <amount> [player] — set a quest's raw progress (auto-claims at target)
--   /task celebrate [player]             — replay the all-done fly-out (rewinds, then finishes the set)
--   /task reset [player]                 — clear progress, keep the same set (retest)
--   /task roll [player]                  — swap in a fresh random set
--   /task addrace [laps] [win] [player]  — feed one fake race result through the REAL pipeline
--   /task streak <count> [player]        — force the streak count (multiplier)
local function cmdTask(_deps: Deps, player: Player, args: { string })
	local QuestService = Import("QuestService")
	local sub = string.lower(args[1] or "list")

	local function forTarget(who: string?, run: (Player) -> ())
		local target = resolveTarget(player, who)
		if not target then
			warn(string.format("%s /task: no player matching %q", tag(player), tostring(who)))
			return
		end
		run(target)
	end

	if sub == "list" or sub == "status" then
		forTarget(args[2], function(target)
			print(QuestService.Status(target))
		end)
	elseif sub == "complete" or sub == "done" then
		local what = args[2]
		forTarget(args[3], function(target)
			if what and string.lower(what) == "all" then
				local n = 0
				for _, id in QuestService.SetIds(target) do
					if QuestService.DevComplete(target, id) then
						n += 1
					end
				end
				print(string.format("%s completed %d task(s) for %s", tag(player), n, target.Name))
				print(QuestService.Status(target))
				return
			end
			local id = QuestService.ResolveId(target, what)
			if id and QuestService.DevComplete(target, id) then
				print(string.format("%s completed %q for %s", tag(player), id, target.Name))
				print(QuestService.Status(target))
			elseif id then
				warn(string.format("%s /task complete: %s is already done", tag(player), id))
			else
				warn(string.format("%s /task complete: nothing left to finish for %s (see /task)", tag(player), target.Name))
			end
		end)
	elseif sub == "progress" or sub == "set" then
		-- `what` is optional, and a bare slot number reads the same as a bare amount. Two numbers means
		-- slot-then-amount; one number is the amount, aimed at the next unfinished task.
		local what: string? = args[2]
		local amount = tonumber(args[3])
		local who: string? = args[4]
		if amount == nil then
			what, amount, who = nil, tonumber(args[2]), args[3]
		end
		if not amount then
			warn(string.format("%s /task progress [slot|id] <amount> [player]", tag(player)))
			return
		end
		forTarget(who, function(target)
			local id = QuestService.ResolveId(target, what)
			if id and QuestService.DevSetProgress(target, id, amount :: number) then
				print(QuestService.Status(target))
			else
				warn(string.format("%s /task progress: no task matching %q for %s (see /task)", tag(player), tostring(what), target.Name))
			end
		end)
	elseif sub == "celebrate" or sub == "finish" then
		-- Replays the all-done moment through the REAL flip: the strip only celebrates on the transition
		-- to finished, so the set has to be wound back and re-finished. The beat between is what lets the
		-- client observe the unfinished state — both writes in one frame replicate as one, and a
		-- finished -> finished repaint is exactly what the animation is built not to fire on.
		forTarget(args[2], function(target)
			QuestService.DevReset(target, false)
			task.wait(0.4)
			for _, id in QuestService.SetIds(target) do
				QuestService.DevComplete(target, id)
			end
			print(string.format("%s replayed the all-done celebration for %s", tag(player), target.Name))
			print(QuestService.Status(target))
		end)
	elseif sub == "reset" then
		forTarget(args[2], function(target)
			QuestService.DevReset(target, false)
			print(string.format("%s reset tasks for %s", tag(player), target.Name))
			print(QuestService.Status(target))
		end)
	elseif sub == "roll" or sub == "reroll" then
		forTarget(args[2], function(target)
			QuestService.DevReset(target, true)
			print(string.format("%s rolled a fresh set for %s", tag(player), target.Name))
			print(QuestService.Status(target))
		end)
	elseif sub == "addrace" then
		local laps = math.max(0, math.floor(tonumber(args[2]) or 3))
		local winArg = string.lower(args[3] or "")
		local won = winArg == "win" or winArg == "won" or winArg == "1" or winArg == "true"
		forTarget(args[4], function(target)
			QuestService.AddRaceResult(target, { lap = laps, won = won })
			print(string.format("%s fed a race to %s: +1 race, +%d laps%s", tag(player), target.Name, laps, if won then ", +1 win" else ""))
			print(QuestService.Status(target))
		end)
	elseif sub == "streak" then
		local n = tonumber(args[2])
		if not n then
			warn(string.format("%s /task streak <count> [player]", tag(player)))
			return
		end
		forTarget(args[3], function(target)
			QuestService.DevSetStreak(target, n)
			print(string.format("%s set %s's streak to %d", tag(player), target.Name, math.floor(n)))
		end)
	else
		warn(string.format("%s /task: unknown %q — list|complete|progress|celebrate|reset|roll|addrace|streak", tag(player), sub))
	end
end

-- /lock [half|all] — strip ownership back so the LOCKED states can actually be looked at. Starters
-- (free karts, 0-price abilities) are always kept: they are owned from the first join, so locking them
-- would show a state no real player is ever in. The dev top-ups are switched off at the same time or
-- this lasts exactly until the next rejoin, when they grant everything straight back.
-- The strip itself, shared by /lock (the caller), /purge (a live target) and the queued offline
-- purge (the StripCatalog profile message). Starters and innates survive; equips and the loadout are
-- pruned to what is left. Returns the karts kept so the caller can report.
local function stripCatalogue(deps: Deps, player: Player, all: boolean): { string }
	-- keep(id) marks the starters that survive regardless; everything else survives on parity alone,
	-- so "half" leaves an interleaved mix of owned and locked rather than one owned block.
	local function trim(key: string, keep: ((string) -> boolean)?): { string }
		local owned = deps.DataService:Get(player, key)
		local kept: { string } = {}
		local n = 0
		if type(owned) == "table" then
			for _, id in owned do
				if keep and keep(id) then
					table.insert(kept, id)
				else
					n += 1
					if not all and n % 2 == 0 then
						table.insert(kept, id)
					end
				end
			end
		end
		deps.DataService:Set(player, key, kept)
		return kept
	end

	local karts = trim("OwnedKarts", function(id)
		-- A special kart is not "free", so isFreeKart alone would have /lock STRIP an owner of their
		-- own Tank. Innate ownership survives a lock the same way a personal skin does.
		return KartShopConfig.isFreeKart(id) or KartShopConfig.isInnateKart(id, player.UserId)
	end)
	local abilities = trim("OwnedAbilities", function(id)
		return AbilityShopConfig.priceOf(id) == 0
	end)
	local kartSkins = trim("OwnedKartSkins")
	local modelSkins = trim("OwnedKartModelSkins")
	local abilitySkins = trim("OwnedAbilitySkins")

	local function setOf(list: { string }): { [string]: boolean }
		local set = {}
		for _, id in list do
			set[id] = true
		end
		return set
	end

	-- EQUIP ROWS OUTLIVE OWNERSHIP unless they are cleaned up here, and a row pointing at something the
	-- player no longer owns is a state nothing downstream can resolve: the garage reads it as "worn",
	-- shadows the kart over a skin that can't be seen, bought back or taken off, and the panel goes on
	-- describing the kart as if nothing were wrong. Anything unowned drops back to Default.
	local function pruneEquipMap(key: string, ownedSet: { [string]: boolean })
		local map = deps.DataService:Get(player, key)
		if type(map) ~= "table" then
			return
		end
		local kept: { [string]: string } = {}
		for owner, id in map do
			if type(id) == "string" and (id == "Default" or ownedSet[id]) then
				kept[owner] = id
			end
		end
		deps.DataService:Set(player, key, kept)
	end
	pruneEquipMap("EquippedKartSkins", setOf(kartSkins))
	pruneEquipMap("EquippedKartModelSkins", setOf(modelSkins))
	pruneEquipMap("EquippedAbilitySkins", setOf(abilitySkins))

	-- The loadout is the same problem one level up: a slot holding an ability you no longer own would
	-- be carried into a race.
	local abilitySet = setOf(abilities)
	local loadout = deps.DataService:Get(player, "EquippedAbilities")
	if type(loadout) == "table" then
		local kept: { string } = {}
		for _, id in loadout do
			if type(id) == "string" and abilitySet[id] then
				table.insert(kept, id)
			end
		end
		deps.DataService:Set(player, "EquippedAbilities", kept)
	end
	local single = deps.DataService:Get(player, "EquippedAbility")
	if type(single) == "string" and not abilitySet[single] then
		deps.DataService:Set(player, "EquippedAbility", abilities[1] or "")
	end
	-- Dropping the unowned ids leaves a SHORT rack, which reads as a HUD full of dead cards. Widen it
	-- back out of what the player still owns.
	Import("AbilityService").normalizeLoadout(player)

	-- A TOKEN is an unlock in a box (Config/TokenConfig) and a rental is live access to one, so a strip
	-- that only reads the Owned* lists leaves the player holding the means to grant it all back --
	-- press USE, and the thing that was just taken away is theirs again.
	--
	-- Only on a FULL strip: /lock half is a dev tool for looking at locked states, and half a backpack
	-- is not one of them.
	if all then
		local inv = deps.DataService:Get(player, "Inventory")
		if type(inv) == "table" then
			local kept: { [string]: number } = {}
			local dropped = 0
			for itemId, qty in inv do
				if type(itemId) == "string" and TokenConfig.isToken(itemId) then
					dropped += 1
				else
					kept[itemId] = qty
				end
			end
			if dropped > 0 then
				deps.DataService:Set(player, "Inventory", kept)
				print(string.format("%s dropped %d spare/rental token(s) from the backpack", tag(player), dropped))
			end
		end
		if next(deps.DataService:Get(player, "TempAbilities") or {}) ~= nil then
			deps.DataService:Set(player, "TempAbilities", {})
		end
	end

	-- An equipped kart that just became unowned would leave the player driving something they do not
	-- have, so the equip falls back to the first kart still on the list.
	local equipped = deps.DataService:Get(player, "EquippedKart")
	if type(equipped) == "string" and not table.find(karts, equipped) and karts[1] then
		deps.DataService:Set(player, "EquippedKart", karts[1])
		print(string.format("%s equipped kart was stripped; fell back to %q", tag(player), karts[1]))
	end
	return karts
end
-- Shared with LeakGuard's on-join repair, which has no chat command in front of it.
AdminCommands.stripCatalogue = stripCatalogue

local function cmdLock(deps: Deps, player: Player, args: { string })
	if not deps.DataService:GetProfile(player) then
		warn(string.format("%s /lock no profile loaded", tag(player)))
		return
	end
	local all = (args[1] or "half") == "all"
	workspace:SetAttribute("KartDevMode", false)
	workspace:SetAttribute("AbilityDevMode", false)
	local karts = stripCatalogue(deps, player, all)
	print(string.format("%s /lock %s — karts kept: %s (KartDevMode + AbilityDevMode now false)",
		tag(player), if all then "all" else "half", table.concat(karts, ", ")))
end

-- /purge <player|userId> — strip a player's catalogue back to starters wherever they are. Online in
-- this server it runs now; anyone else — another server, offline — gets a StripCatalog profile
-- message, applied the moment a session next holds their profile. This is the cleanup for /unlock
-- having run in a live server: the dev top-up wrote permanent grants into every joiner's profile.
-- NOTE: ownership carries no "how was this obtained" mark, so legitimate purchases are stripped with
-- the rest — refund known buyers with /volts.
local function cmdPurge(deps: Deps, player: Player, args: { string })
	local who = args[1]
	if not who or who == "" then
		warn(string.format("%s /purge <player|userId> — no default; this strips a whole catalogue", tag(player)))
		return
	end
	local target = resolveTarget(player, who)
	if target then
		if not deps.DataService:GetProfile(target) then
			warn(string.format("%s /purge %s: no profile loaded", tag(player), target.Name))
			return
		end
		local karts = stripCatalogue(deps, target, true)
		deps.DataService:Set(target, "LeakRepair", { at = os.time(), kind = "admin-strip" })
		print(string.format("%s /purge %s — catalogue stripped, karts kept: %s",
			tag(player), target.Name, table.concat(karts, ", ")))
		return
	end
	-- Not in this server: queue it on the profile. Both lookups YIELD, so off the chat thread.
	task.spawn(function()
		local userId = tonumber(who)
		if not userId then
			local ok, id = pcall(Players.GetUserIdFromNameAsync, Players, who)
			if not ok then
				warn(string.format("%s /purge: no such user %q", tag(player), who))
				return
			end
			userId = id
		end
		if deps.DataService:SendMessage(userId, { kind = "StripCatalog", by = player.UserId, at = os.time() }) then
			print(string.format("%s /purge queued for %d — applies when their profile next loads", tag(player), userId))
		else
			warn(string.format("%s /purge: queueing for %d failed — try again", tag(player), userId))
		end
	end)
end

-- /unlock — the inverse of /lock: grant the whole catalogue and turn the dev top-ups back on. Written
-- from the CONFIGS rather than by undoing whatever /lock trimmed, so it also picks up anything added
-- since, and it is idempotent — running it twice grants the same set.
local function cmdUnlock(deps: Deps, player: Player, _args: { string })
	if not deps.DataService:GetProfile(player) then
		warn(string.format("%s /unlock no profile loaded", tag(player)))
		return
	end
	workspace:SetAttribute("KartDevMode", true)
	workspace:SetAttribute("AbilityDevMode", true)

	local function grant(key: string, ids: { string }): number
		local have = deps.DataService:Get(player, key)
		local list: { string } = {}
		local seen: { [string]: boolean } = {}
		if type(have) == "table" then
			for _, id in have do
				if not seen[id] then
					seen[id] = true
					table.insert(list, id)
				end
			end
		end
		for _, id in ids do
			if not seen[id] then
				seen[id] = true
				table.insert(list, id)
			end
		end
		deps.DataService:Set(player, key, list)
		return #list
	end

	local kartIds: { string } = {}
	local modelSkins: { string } = {}
	for _, desc in KartConfigs.allDescriptors() do
		-- Special karts are excluded for the same reason AdminOnly ability skins are, just below:
		-- they are the thing ownership is supposed to gate by hand.
		if not (KartShopConfig.isSpecialKart(desc.Id) and not KartShopConfig.isInnateKart(desc.Id, player.UserId)) then
			table.insert(kartIds, desc.Id)
		end
		for _, skin in KartSkinConfig.skinsFor(desc.Id) do
			if KartSkinConfig.isInnate(skin, player.UserId) then
				table.insert(modelSkins, skin.Id)
			end
		end
	end
	local abilityIds = AbilityConfigs.playerIds()
	local abilitySkins: { string } = {}
	for _, id in abilityIds do
		for _, skin in AbilitySkinConfig.skinsFor(id) do
			-- AdminOnly skins stay out: they are the one thing ownership is supposed to gate by hand.
			if not skin.AdminOnly then
				table.insert(abilitySkins, skin.Id)
			end
		end
	end
	local paints: { string } = {}
	for _, skin in KartShopConfig.Skins do
		table.insert(paints, skin.Id)
	end

	print(string.format(
		"%s /unlock — karts %d, abilities %d, paints %d, model skins %d, ability skins %d (dev top-ups back ON)",
		tag(player),
		grant("OwnedKarts", kartIds),
		grant("OwnedAbilities", abilityIds),
		grant("OwnedKartSkins", paints),
		grant("OwnedKartModelSkins", modelSkins),
		grant("OwnedAbilitySkins", abilitySkins)
	))
end

-- /purgescan [status|stop] — sweep EVERY profile that ever played for the /unlock leak, and queue
-- the purge for each hit. Runs in the background on THIS server, checkpointing to a DataStore, so a
-- server death loses nothing: run it again anywhere and it resumes past the profiles already judged.
--
-- Enumeration comes off the Playtime leaderboard store, which is written for every present player
-- whatever their value — the one index that lists everyone who ever joined. The fingerprint is
-- owning EVERY player-facing ability: the dev top-up granted the whole roster at once, and no
-- legitimate profile buys 100% of it. Staff profiles are skipped (AdminAuth.isAdminUserId).
local SCAN = { Store = "PurgeScan_v1", Key = "state", running = false, stop = false }

-- What the whole paid catalogue costs, at minimum, in Volts — abilities + karts only, deliberately a
-- LOWER bound (paints and skins would only raise it, and a lower bound can only under-accuse).
local catalogueCost: number? = nil
local function minimumCatalogueVolts(): number
	if catalogueCost then
		return catalogueCost
	end
	local total = 0
	for _, id in AbilityConfigs.playerIds() do
		total += AbilityShopConfig.priceOf(id)
	end
	for _, desc in KartConfigs.allDescriptors() do
		if not KartShopConfig.isSpecialKart(desc.Id) then
			total += KartShopConfig.priceOf(desc.Id) or 0
		end
	end
	catalogueCost = total
	return total
end

local function ownsAllIds(owned: any, ids: { string }): boolean
	if type(owned) ~= "table" then
		return false
	end
	local set: { [string]: boolean } = {}
	for _, id in owned do
		set[id] = true
	end
	for _, id in ids do
		if not set[id] then
			return false
		end
	end
	return true
end

-- Deliberately generous per-race Volts, so the ceiling errs toward acquitting.
local GENEROUS_VOLTS_PER_RACE = 250

-- Was this profile's catalogue GIVEN rather than bought? Pure over a Data table so it judges offline
-- profiles too. Three answers:
--   "clean"   not holding the complete catalogue (the dev top-up's exact signature: every ability
--             AND every grantable kart AND every paint).
--   "leaked"  the complete catalogue, and a spending ceiling (races played + Robux spent, both read
--             off the profile and priced generously) that could not have paid for it.
--   "suspect" the complete catalogue, but enough plausible earnings that a grinder could in theory
--             have bought it — reported for a human decision, never auto-repaired.
function AdminCommands.leakVerdict(data: any, userId: number): string
	if type(data) ~= "table" then
		return "clean"
	end
	if not ownsAllIds(data.OwnedAbilities, AbilityConfigs.playerIds()) then
		return "clean"
	end
	local kartIds: { string } = {}
	for _, desc in KartConfigs.allDescriptors() do
		if not (KartShopConfig.isSpecialKart(desc.Id) and not KartShopConfig.isInnateKart(desc.Id, userId)) then
			table.insert(kartIds, desc.Id)
		end
	end
	if not ownsAllIds(data.OwnedKarts, kartIds) then
		return "clean"
	end
	local paints: { string } = {}
	for _, skin in KartShopConfig.Skins do
		table.insert(paints, skin.Id)
	end
	if not ownsAllIds(data.OwnedKartSkins, paints) then
		return "clean"
	end
	local ceiling = (tonumber(data.Races) or 0) * GENEROUS_VOLTS_PER_RACE
		+ (tonumber(data.RobuxSpent) or 0) * PriceConfig.Conversion.VoltsPerRobux
	return if ceiling < minimumCatalogueVolts() then "leaked" else "suspect"
end

-- A saved profile version from BEFORE the leak: one that does not own the complete ability roster.
local function preLeakData(data: any): boolean
	if type(data.OwnedAbilities) ~= "table" then
		return true
	end
	local had: { [string]: boolean } = {}
	for _, id in data.OwnedAbilities do
		had[id] = true
	end
	for _, id in AbilityConfigs.playerIds() do
		if not had[id] then
			return true
		end
	end
	return false
end

local function scanState(): any
	local ok, state = pcall(function()
		return game:GetService("DataStoreService"):GetDataStore(SCAN.Store):GetAsync(SCAN.Key)
	end)
	return if ok and type(state) == "table" then state else { done = {}, flagged = {}, count = 0 }
end

local function cmdPurgeScan(deps: Deps, player: Player, args: { string })
	local sub = string.lower(args[1] or "start")
	if sub == "status" then
		local state = scanState()
		print(string.format("%s /purgescan: %d judged, %d flagged%s", tag(player),
			tonumber(state.count) or 0, #state.flagged,
			if SCAN.running then " — RUNNING on this server" else " — idle on this server"))
		for _, row in state.flagged do
			print("  " .. row)
		end
		-- LeakGuard's on-join sightings, kept on the same store under their own key.
		local okS, suspects = pcall(function()
			return game:GetService("DataStoreService"):GetDataStore(SCAN.Store):GetAsync("suspects")
		end)
		if okS and type(suspects) == "table" and next(suspects) then
			print("  — join-time suspects (review with /rollback or /purge):")
			for _, row in suspects do
				print("  " .. row)
			end
		end
		return
	elseif sub == "stop" then
		SCAN.stop = true
		print(string.format("%s /purgescan stopping after the current profile (progress is saved)", tag(player)))
		return
	elseif sub ~= "start" then
		warn(string.format("%s /purgescan [start|status|stop]", tag(player)))
		return
	end
	if SCAN.running then
		print(string.format("%s /purgescan already running here — /purgescan status", tag(player)))
		return
	end
	SCAN.running = true
	SCAN.stop = false
	print(string.format("%s /purgescan started — /purgescan status for progress, stop to pause", tag(player)))

	task.spawn(function()
		local DSS = game:GetService("DataStoreService")
		local ods = DSS:GetOrderedDataStore("LB_Playtime_v1")
		local state = scanState()

		local ids: { string } = {}
		local okEnum, enumErr = pcall(function()
			local pages = ods:GetSortedAsync(false, 100)
			while true do
				for _, e in pages:GetCurrentPage() do
					if not state.done[e.key] then
						table.insert(ids, e.key)
					end
				end
				if pages.IsFinished then break end
				local advanced = false
				for attempt = 1, 8 do
					advanced = pcall(function() pages:AdvanceToNextPageAsync() end)
					if advanced then break end
					task.wait(attempt * 5)
				end
				if not advanced then error("board pagination kept throttling") end
			end
		end)
		if not okEnum then
			warn(`[purgescan] enumeration failed ({enumErr}) — run /purgescan again to retry`)
			SCAN.running = false
			return
		end
		print(`[purgescan] {#ids} profiles left to judge`)

		local store = DSS:GetDataStore(SCAN.Store)
		local function checkpoint()
			pcall(function()
				store:SetAsync(SCAN.Key, state)
			end)
		end

		local sinceSave = 0
		for _, uid in ids do
			if SCAN.stop then break end
			while DSS:GetRequestBudgetForRequestType(Enum.DataStoreRequestType.GetAsync) < 5 do
				task.wait(2)
			end
			local userId = tonumber(uid) :: number
			local data = deps.DataService:PeekAsync(userId)
			if data == nil then
				task.wait(5)
				data = deps.DataService:PeekAsync(userId)
			end
			-- Still nil = the read failed (or a board entry with no profile); left un-done so the next
			-- run retries it rather than acquitting on a missing answer.
			if data ~= nil then
				local verdict = if AdminAuth.isAdminUserId(userId)
					then "clean"
					else AdminCommands.leakVerdict(data, userId)
				if verdict == "leaked" then
					-- Best repair first: overwrite the profile with its newest PRE-LEAK version, which
					-- keeps whatever they legitimately owned before it. Falls back to the strip when no
					-- clean version exists in DataStore's 30-day window (their first join WAS the leak).
					local okRB, rolled = pcall(function()
						return deps.DataService:RollbackAsync(userId, preLeakData)
					end)
					local outcome
					if okRB and rolled then
						outcome = "rolled back"
						state.done[uid] = true
						state.count += 1
					else
						local queued = deps.DataService:SendMessage(userId, { kind = "StripCatalog", by = 0, at = os.time() })
						outcome = if queued
							then (if okRB then "no clean version; strip queued" else "rollback errored; strip queued")
							else "QUEUE-FAILED"
						-- A failed queue stays un-done so the next run flags and queues it again.
						if queued then
							state.done[uid] = true
							state.count += 1
						end
					end
					table.insert(state.flagged, string.format("%d volts=%s robux=%s races=%s wins=%s — %s",
						userId, tostring(data.Coins), tostring(data.RobuxSpent), tostring(data.Races),
						tostring(data.Wins), outcome))
					print(`[purgescan] flagged {userId} — {outcome}`)
				elseif verdict == "suspect" then
					-- Full catalogue, but plausibly earned. Never auto-repaired: a human reads the row
					-- and decides between /rollback, /purge and leaving them alone.
					table.insert(state.flagged, string.format("%d volts=%s robux=%s races=%s wins=%s — SUSPECT, review by hand",
						userId, tostring(data.Coins), tostring(data.RobuxSpent), tostring(data.Races),
						tostring(data.Wins)))
					print(`[purgescan] SUSPECT {userId} — owns everything but could have afforded it; review by hand`)
					state.done[uid] = true
					state.count += 1
				else
					state.done[uid] = true
					state.count += 1
				end
			end
			sinceSave += 1
			if sinceSave >= 50 then
				sinceSave = 0
				checkpoint()
			end
			if state.count % 1000 == 0 and sinceSave == 0 then
				print(`[purgescan] {state.count} judged, {#state.flagged} flagged`)
			end
		end
		checkpoint()
		print(string.format("[purgescan] %s — %d judged total, %d flagged (see /purgescan status)",
			if SCAN.stop then "paused" else "finished this pass", state.count, #state.flagged))
		SCAN.running = false
	end)
end

-- /rollback <player|userId> — overwrite one profile with its newest pre-leak version (DataStore
-- keeps 30 days). A live session anywhere is ended by the overwrite and the player rejoins onto the
-- restored data. The manual single-target twin of /purgescan's repair.
local function cmdRollback(deps: Deps, player: Player, args: { string })
	local who = args[1]
	if not who or who == "" then
		warn(string.format("%s /rollback <player|userId>", tag(player)))
		return
	end
	local target = resolveTarget(player, who)
	task.spawn(function()
		local userId = if target then target.UserId else tonumber(who)
		if not userId then
			local ok, id = pcall(Players.GetUserIdFromNameAsync, Players, who)
			if not ok then
				warn(string.format("%s /rollback: no such user %q", tag(player), who))
				return
			end
			userId = id
		end
		local okRB, rolled = pcall(function()
			return deps.DataService:RollbackAsync(userId :: number, preLeakData)
		end)
		if okRB and rolled then
			print(string.format("%s /rollback %d — restored their newest pre-leak version", tag(player), userId))
		elseif okRB then
			warn(string.format("%s /rollback %d: no pre-leak version in the 30-day window — use /purge instead", tag(player), userId))
		else
			warn(string.format("%s /rollback %d errored: %s", tag(player), userId, tostring(rolled)))
		end
	end)
end

-- /volts [amount] [player] — top up a wallet for testing a purchase. Negative spends, so /volts -500
-- is how you get back to "can't afford" without buying anything. Defaults to 10000 on yourself.
local function cmdVolts(deps: Deps, player: Player, args: { string })
	local amount = tonumber(args[1]) or 10000
	local target = resolveTarget(player, args[2])
	if not target then
		warn(string.format("%s /volts no player matching %q", tag(player), tostring(args[2])))
		return
	end
	local ok, why = Import("AdminGifts").give(target, "Volts", nil, amount)
	print(string.format("%s /volts %s → %s%s",
		tag(player), why, target.Name,
		if ok then string.format(" (balance now %s)", tostring(deps.DataService:Get(target, "Coins"))) else " FAILED"))
end

local function callerPosition(player: Player): Vector3?
	local Karts = require(ReplicatedStorage.Scripts.Abilities.Util.Karts)
	local here = Karts.getPos(Karts.findByOwner(player.UserId))
	if here then
		return here
	end
	local root = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
	return if root and root:IsA("BasePart") then (root :: BasePart).Position else nil
end

-- "10m" / "45s" / "2h" / bare minutes -> seconds. nil when the word isn't a duration at all.
local function parseDuration(word: string?): number?
	if not word then
		return nil
	end
	local n, unit = string.match(string.lower(word), "^(%d+%.?%d*)([smh]?)$")
	local value = tonumber(n)
	if not value then
		return nil
	end
	if unit == "s" then
		return value
	elseif unit == "h" then
		return value * 3600
	end
	return value * 60
end

local function eventLine(rec: any): string
	if not rec then
		return "no global drop running"
	end
	local left = math.max(0, rec.endsAt - os.time())
	local kind = if rec.rush then "global volt day" else "global drop"
	local where = if rec.place then rec.place else "no place (finale only)"
	return string.format("%s: %s, %d each, %d-%d Volts, %dm%02ds left%s",
		kind, where, rec.count, rec.min, rec.max, left // 60, left % 60,
		if rec.by then " (by " .. rec.by .. ")" else "")
end

-- /voltevent <place> [minutes] [count] [min] [max] — the GLOBAL drop: every live server scatters
-- that place and keeps it stocked until the clock runs out. Also reached as /voltdrop global ...
local function cmdVoltEvent(_deps: Deps, player: Player, args: { string })
	local VoltDrops = Import("VoltDropService")
	local VoltDropConfig = require(ReplicatedStorage.Config.VoltDropConfig)
	local first = string.lower(args[1] or "")

	if first == "" or first == "status" then
		print(string.format("%s /voltevent: %s", tag(player), eventLine(VoltDrops.eventStatus())))
		print(string.format("%s places: %s", tag(player), table.concat(VoltDropConfig.placeNames(), " ")))
		return
	end
	if first == "stop" or first == "off" or first == "end" then
		local was = VoltDrops.stopEvent()
		print(string.format("%s /voltevent stop — %s", tag(player),
			if was then "called off everywhere, leftovers swept" else "nothing was running; every server told anyway"))
		return
	end

	local seconds = parseDuration(args[2])
	local rec, why = VoltDrops.startEvent(
		args[1],
		if seconds then seconds / 60 else nil,
		tonumber(args[3]),
		tonumber(args[4]),
		tonumber(args[5]) or tonumber(args[4]),
		player.DisplayName
	)
	if not rec then
		warn(string.format("%s /voltevent: %s   ·   places: %s", tag(player), why or "failed",
			table.concat(VoltDropConfig.placeNames(), " ")))
		return
	end
	print(string.format("%s /voltevent armed on EVERY server — %s", tag(player), eventLine(rec)))
end

-- /voltdrop [place] [count] [min] [max] — scatter Volts at a place on THIS server: a map's racing
-- line, the lobby, the training area, or a ring around you when nothing else is named. /voltdrop
-- global ... hands the same drop to every server (see /voltevent), /voltdrop clear sweeps.
local function cmdVoltDrop(deps: Deps, player: Player, args: { string })
	local VoltDrops = Import("VoltDropService")
	local VoltDropConfig = require(ReplicatedStorage.Config.VoltDropConfig)
	local first = string.lower(args[1] or "")

	if first == "clear" or first == "off" or first == "sweep" then
		print(string.format("%s /voltdrop clear — swept %d", tag(player), VoltDrops.clear()))
		return
	end
	if first == "global" or first == "everyserver" or first == "event" then
		return cmdVoltEvent(deps, player, { args[2], args[3], args[4], args[5], args[6] })
	end
	if first == "status" then
		print(string.format("%s /voltdrop: %d live here · %s", tag(player), VoltDrops.count(),
			eventLine(VoltDrops.eventStatus())))
		return
	end

	local placeKey = if first ~= "" and not tonumber(first) then (VoltDropConfig.place(first)) else nil
	if first ~= "" and not tonumber(first) and not placeKey then
		warn(string.format("%s /voltdrop [place] [count] [min] [max]   ·   places: %s", tag(player),
			table.concat(VoltDropConfig.placeNames(), " ")))
		return
	end

	local shift = if placeKey then 1 else 0
	local count = tonumber(args[1 + shift])
	local min = tonumber(args[2 + shift])
	local max = tonumber(args[3 + shift]) or (if min then min else nil)
	local here = callerPosition(player)

	if placeKey then
		local placed, where = VoltDrops.scatterAt(placeKey, count, min, max, here)
		if placed == 0 then
			warn(string.format("%s /voltdrop %s: nothing placed — that place isn't in this server right now",
				tag(player), placeKey))
			return
		end
		print(string.format("%s /voltdrop: %d Volts pickups at %s", tag(player), placed, where))
		return
	end

	local placed, maps = VoltDrops.scatter(count, min, max, here)
	if placed == 0 then
		warn(string.format("%s /voltdrop: nothing placed — no live map with a racing line, and nowhere to put you", tag(player)))
		return
	end
	print(string.format("%s /voltdrop: %d Volts pickups %s", tag(player), placed,
		if maps > 0 then string.format("across %d map(s)", maps) else "around you"))
end

-- /volttest [count] [min] [max] — hang Volts in the air in front of your face so the animation can
-- actually be looked at: they pop in, spin and bob where you're aiming, and collect when you walk or
-- drive into them. Works on foot and on a kart, in the lobby or mid-race.
local function cmdVoltTest(_deps: Deps, player: Player, args: { string })
	local VoltDrops = Import("VoltDropService")
	local count = tonumber(args[1])
	if args[1] and not count then
		warn(string.format("%s /volttest [count] [min] [max]", tag(player)))
		return
	end
	local placed = VoltDrops.dropInFront(player, count, tonumber(args[2]), tonumber(args[3]))
	if placed == 0 then
		warn(string.format("%s /volttest: nowhere to put them — no character and no kart", tag(player)))
		return
	end
	print(string.format("%s /volttest: %d in front of you — drive into one to collect it, /voltdrop clear to sweep",
		tag(player), placed))
end

-- /voltrush [on|off|auto] [place] [duration] — volt day: the finale is busier and pays double. Armed
-- on EVERY server by default, for an hour unless a duration says otherwise; a place ("training",
-- "desert", "lobby+maps") is also kept stocked with bolts for the whole run. `local` in front of the
-- mode keeps it to this server, `auto` hands the day back to the calendar.
local function cmdVoltRush(_deps: Deps, player: Player, args: { string })
	local VoltDropConfig = require(ReplicatedStorage.Config.VoltDropConfig)
	local VoltDrops = Import("VoltDropService")

	local function report()
		local override = workspace:GetAttribute(VoltDropConfig.Rush.Attr)
		print(string.format("%s /voltrush: %s (%s) · %s",
			tag(player),
			if VoltDropConfig.rushActive() then "ON" else "off",
			if type(override) == "boolean" then "forced" else "by calendar",
			eventLine(VoltDrops.eventStatus())))
	end

	local words = table.clone(args)
	local first = string.lower(words[1] or "")
	local isLocal = first == "local" or first == "server" or first == "here"
	if isLocal then
		table.remove(words, 1)
		first = string.lower(words[1] or "")
	end

	if first == "" or first == "status" then
		report()
		print(string.format("%s places: %s", tag(player), table.concat(VoltDropConfig.placeNames(), " ")))
		return
	end

	local on = first ~= "off" and first ~= "0" and first ~= "false"
	local auto = first == "auto" or first == "reset"

	if isLocal then
		workspace:SetAttribute(VoltDropConfig.Rush.Attr, if auto then nil else on)
		report()
		return
	end

	if auto or not on then
		workspace:SetAttribute(VoltDropConfig.Rush.Attr, nil)
		-- A plain /voltevent drop is somebody else's event: turning the day off must not call it off.
		local live = VoltDrops.eventStatus()
		local was = if live and live.rush then VoltDrops.stopEvent() else false
		print(string.format("%s /voltrush %s — called off everywhere%s", tag(player), first,
			if was then ", leftovers swept" else "; no global volt day was running"))
		return
	end

	-- "on" is optional: /voltrush training 30m reads the same as /voltrush on training 30m.
	local rest = if first == "on" or first == "1" or first == "true" then 2 else 1
	local placeWord = words[rest]
	local place = if placeWord and not parseDuration(placeWord) then placeWord else nil
	local seconds = parseDuration(if place then words[rest + 1] else placeWord)

	local rec, why = VoltDrops.startRush(place, if seconds then seconds / 60 else nil, nil, nil, nil, player.DisplayName)
	if not rec then
		warn(string.format("%s /voltrush: %s   ·   places: %s", tag(player), why or "failed",
			table.concat(VoltDropConfig.placeNames(), " ")))
		return
	end
	print(string.format("%s /voltrush armed on EVERY server — %s", tag(player), eventLine(rec)))
end

-- /give <kind> <id> [qty] [player] — the one grant command; every kind routes through AdminGifts, so
-- it hands over exactly what a purchase would.
--   /give volts 5000 [player]          /give item crate_gold 3 [player]
--   /give kart Kart3 [player]          /give ability NitroBoost [player]
--   /give paint Gold [player]          /give kartskin Kart1_HoverKart [player]
--   /give abilityskin Rocket_Wingman [player]
--   /give pass VIP [player]            -- VIP / SlimeBundle / VIPBundle, server-side (see AdminGifts)
--   /give all [player]                 -- the whole catalogue
-- /take <same args> is the mirror: same kinds, same ids, taken back instead of handed over.
local GIVE_KINDS: { [string]: string } = {
	volts = "Volts", v = "Volts", coins = "Volts",
	item = "Items", items = "Items",
	kart = "Karts", karts = "Karts",
	ability = "Abilities", abilities = "Abilities",
	paint = "Paints", paints = "Paints",
	kartskin = "ModelSkins", modelskin = "ModelSkins", kartskins = "ModelSkins",
	abilityskin = "AbilitySkins", abilityskins = "AbilitySkins",
	pass = "Passes", passes = "Passes", gamepass = "Passes", bundle = "Passes",
	all = "All", everything = "All",
}

-- /wheel is the ANIMATION, so the giving one is spelled out. Same grant path as
-- `/give item crate_gold 3`, minus having to remember which crate id is which wheel.
local WHEEL_IDS: { [string]: string } = {
	basic = "crate_basic",
	exclusive = "crate_gold",
	gold = "crate_gold",
}

-- `all` is the everyone-word every other command takes, and it is handled a level up: the dispatcher
-- replays this handler once per player with the word swapped for their Name. So `/wheels basic x5 all`
-- is one confirmation and one line per player, with no fan-out logic of its own down here.
local function cmdGiveWheel(_deps: Deps, player: Player, args: { string })
	local count: number
	count, args = wheelCount(args)
	local which = string.lower(args[1] or "")
	local crateId = WHEEL_IDS[which]
	-- The wheel is optional: a bare /givewheel hands over the one worth testing.
	local whoArg = if crateId then args[2] else args[1]
	crateId = crateId or WHEEL_IDS.exclusive
	local target = resolveTarget(player, whoArg)
	if not target then
		warn(string.format("%s /givewheel: no player matching %q", tag(player), tostring(whoArg)))
		return
	end
	local ok, why = Import("AdminGifts").give(target, "Items", crateId, count)
	if ok then
		-- Nothing else tells them. A gift lands in the profile with no surface open to see it in, so
		-- without this the wheels are simply there the next time they happen to open the Backpack.
		Import("Notify").gifted(target, { { kind = "Items", id = crateId, qty = count } }, senderName(player))
	end
	print(string.format("%s /givewheel %s x%d → %s: %s%s", tag(player), crateId, count, target.Name, why,
		if ok then "" else " FAILED"))
end

-- /take reads exactly the same arguments and routes to the same module, so the two can never disagree
-- about what a kind is called or which token is the id.
local function giveOrTake(taking: boolean, player: Player, args: { string })
	local AdminGifts = Import("AdminGifts")
	local verb = if taking then "/take" else "/give"
	local kind = GIVE_KINDS[string.lower(args[1] or "")]
	if not kind then
		warn(string.format("%s %s <volts|item|kart|ability|paint|kartskin|abilityskin|all> <id> [qty] [player]",
			tag(player), verb))
		return
	end

	if kind == "All" then
		local target = resolveTarget(player, args[2])
		if not target then
			warn(string.format("%s %s all: no player matching %q", tag(player), verb, tostring(args[2])))
			return
		end
		-- Statement, not an if-EXPRESSION: that yields exactly one value, so `total` was always nil and
		-- the %d below threw -- this whole command errored instead of reporting.
		local n, total
		if taking then
			n, total = AdminGifts.lockAll(target)
		else
			n, total = AdminGifts.unlockAll(target)
		end
		print(string.format("%s %s all %s %s: %d of %d %s", tag(player), verb, if taking then "←" else "→",
			target.Name, n, total, if taking then "taken" else "newly granted"))
		return
	end

	-- Volts reads args[2] as the amount; every other kind reads it as the id and args[3] as quantity.
	local id: string? = if kind == "Volts" then nil else args[2]
	local qty = if kind == "Volts" then tonumber(args[2]) else tonumber(args[3])
	-- The quantity is optional, so on Items a non-numeric third token is the player, not a count.
	local whoArg = if kind == "Volts" then args[3]
		elseif kind == "Items" then (if qty then args[4] else args[3])
		else args[3]
	if kind ~= "Volts" and not id then
		warn(string.format("%s %s %s needs an id — known: %s",
			tag(player), verb, kind, table.concat(AdminGifts.ids(kind), ", ")))
		return
	end
	local target = resolveTarget(player, whoArg)
	if not target then
		warn(string.format("%s %s: no player matching %q", tag(player), verb, tostring(whoArg)))
		return
	end
	-- Statement, not an if-EXPRESSION: `why` was always nil, so this reported every grant as "nil".
	local ok, why
	if taking then
		ok, why = AdminGifts.take(target, kind, id, qty)
	else
		ok, why = AdminGifts.give(target, kind, id, qty)
	end
	print(string.format("%s %s %s %s %s: %s%s", tag(player), verb, kind, if taking then "←" else "→",
		target.Name, why, if ok then "" else " FAILED"))
end

local function cmdGive(_deps: Deps, player: Player, args: { string })
	giveOrTake(false, player, args)
end

local function cmdTake(_deps: Deps, player: Player, args: { string })
	giveOrTake(true, player, args)
end

-- /football — the hidden football pitch (FootballConfig.Enabled). Two tiers: the join/leave verbs
-- any player may run (this is the only public command in the file), and an admin section that runs
-- a match for the lobby. Answers the player rather than the console, since callers are non-admins.
local FOOTBALL_ADMIN_VERBS: { [string]: true } = {
	start = true, gather = true, stop = true, ["end"] = true,
	team = true, shuffle = true, swap = true, reset = true, status = true, who = true,
}

local function footballHelp(player: Player, isCaller: boolean)
	print(string.format("%s /football [1|2|off] — join a side / leave", tag(player)))
	if not isCaller then return end
	print("           /football start          gather the lobby, wipe the score, kick off")
	print("           /football gather         pull the lobby on without touching the score")
	print("           /football team <who> <1|2>  move one player across")
	print("           /football shuffle        even, randomised re-split")
	print("           /football reset          wipe the score, kick off")
	print("           /football stop           clear the pitch")
	print("           /football status         roster + scoreline")
end

local function footballStatus(player: Player)
	local FootballService = Import("FootballService")
	local a, b = FootballService.scoreline()
	local entries = FootballService.roster()
	print(string.format("%s /football status — %d—%d, %d on the pitch", tag(player), a, b, #entries))
	for _, e in entries do
		print(string.format("   TEAM %d  %s", e.team, e.player.Name))
	end
	if #entries == 0 then
		print(string.format("   (lobby players available to gather: %d)", #FootballService.gatherable()))
	end
end

local function cmdFootball(_deps: Deps, player: Player, args: { string })
	local FootballService = Import("FootballService")
	local verb = string.lower(args[1] or "")

	if verb == "off" or verb == "leave" or verb == "exit" then
		FootballService.leave(player)
		print(string.format("%s /football left", tag(player)))
		return
	end

	if not FOOTBALL_ADMIN_VERBS[verb] then
		if verb ~= "" and not tonumber(verb) then
			footballHelp(player, isAdmin(player))
			return
		end
		local _, why = FootballService.join(player, tonumber(verb))
		print(string.format("%s /football %s: %s", tag(player), verb, why))
		FootballService.notify(player, why)
		return
	end

	-- Past here the verb is an admin one. /football itself is public, so this gate is the only
	-- thing standing between any player and yanking the lobby onto the pitch.
	if not isAdmin(player) then
		FootballService.notify(player, "that one's staff-only")
		return
	end

	local blocked = FootballService.readyReason()
	if blocked and verb ~= "status" and verb ~= "who" then
		warn(string.format("%s /football %s: pitch unavailable — %s", tag(player), verb, blocked))
		FootballService.notify(player, blocked)
		return
	end

	if verb == "status" or verb == "who" then
		footballStatus(player)
		if blocked then
			warn(string.format("%s   pitch unavailable — %s", tag(player), blocked))
		end
	elseif verb == "start" then
		local joined, skipped = FootballService.startMatch()
		local msg = string.format("kicked off — %d on, %d skipped", joined, skipped)
		print(string.format("%s /football start: %s", tag(player), msg))
		FootballService.notify(player, msg)
	elseif verb == "gather" then
		local joined, skipped = FootballService.gather()
		local msg = string.format("gathered %d, skipped %d", joined, skipped)
		print(string.format("%s /football gather: %s", tag(player), msg))
		FootballService.notify(player, msg)
	elseif verb == "stop" or verb == "end" then
		local n = FootballService.endMatch()
		print(string.format("%s /football stop: cleared %d", tag(player), n))
		FootballService.notify(player, string.format("pitch cleared (%d)", n))
	elseif verb == "shuffle" or verb == "swap" then
		local moved = FootballService.shuffle()
		print(string.format("%s /football shuffle: moved %d", tag(player), moved))
		FootballService.notify(player, string.format("teams shuffled (%d moved)", moved))
	elseif verb == "reset" then
		FootballService.resetScore()
		print(string.format("%s /football reset: score wiped", tag(player)))
		FootballService.notify(player, "score wiped")
	elseif verb == "team" then
		local target = resolveTarget(player, args[2])
		local side = tonumber(args[3])
		if not target then
			warn(string.format("%s /football team: no player matching %q", tag(player), tostring(args[2])))
			return
		end
		if not side then
			warn(string.format("%s /football team <who> <1|2>", tag(player)))
			return
		end
		local ok, why = FootballService.setTeam(target, side)
		print(string.format("%s /football team %s %d: %s%s", tag(player), target.Name, side, why,
			if ok then "" else " FAILED"))
		FootballService.notify(player, string.format("%s → %s", target.Name, why))
	end
end

-- /tag <player> <role> — the chat-side of the tag manager. /untag <player> clears the grant,
-- /tags lists the roles and who holds one right now.
local function cmdTag(_deps: Deps, player: Player, args: { string })
	local RoleService = Import("RoleService")
	local target = resolveTarget(player, args[1])
	if not target then
		warn(string.format("%s /tag <player> <role> — no player matching %q", tag(player), tostring(args[1])))
		return
	end
	local ok, why = RoleService.assign(player, target, args[2])
	print(string.format("%s /tag: %s%s", tag(player), why, if ok then "" else " FAILED"))
end

local function cmdUntag(_deps: Deps, player: Player, args: { string })
	local RoleService = Import("RoleService")
	local target = resolveTarget(player, args[1])
	if not target then
		warn(string.format("%s /untag <player> — no player matching %q", tag(player), tostring(args[1])))
		return
	end
	local ok, why = RoleService.assign(player, target, nil)
	print(string.format("%s /untag: %s%s", tag(player), why, if ok then "" else " FAILED"))
end

-- /hidetag [player] — no argument means yourself, which is the whole point of it.
local function hideCmd(hidden: boolean)
	return function(_deps: Deps, player: Player, args: { string })
		local RoleService = Import("RoleService")
		local target = if args[1] then resolveTarget(player, args[1]) else player
		if not target then
			warn(string.format("%s /hidetag [player] — no player matching %q", tag(player), tostring(args[1])))
			return
		end
		local ok, why = RoleService.setHidden(player, target, hidden)
		print(string.format("%s /%s: %s%s", tag(player), if hidden then "hidetag" else "showtag", why,
			if ok then "" else " FAILED"))
	end
end

local function cmdTags(_deps: Deps, player: Player, _args: { string })
	local RoleConfig = require(ReplicatedStorage.Config.RoleConfig)
	local RoleService = Import("RoleService")
	print(string.format("%s roles: %s", tag(player), table.concat(RoleConfig.ordered(), ", ")))
	for _, p in Players:GetPlayers() do
		local role = RoleService.trueRoleOf(p)
		if role then
			print(string.format("  %s — %s%s", p.Name, role,
				if RoleService.isHidden(p) then " (hidden)" else ""))
		end
	end
end

-- /plate <streak|level> [n] [player] — set what the overhead plate shows. Both are profile fields
-- published as attributes, so the plate (and the queue cards, the boards) repaint the moment this
-- lands. A streak of 0 puts the level badge back; the win streak itself is real — the next lost race
-- clears it.
local PLATE_FIELDS: { [string]: { key: string, min: number, label: string } } = {
	streak = { key = "WinStreak", min = 0, label = "win streak" },
	winstreak = { key = "WinStreak", min = 0, label = "win streak" },
	level = { key = "Level", min = 1, label = "level" },
	lvl = { key = "Level", min = 1, label = "level" },
}

-- /rank [win|loss|set <n>|reset] [player] — drive the ranked ladder by hand: walk the tiers, spend
-- the placement ladder and watch the tier rewards pay without queueing ten races for it.
--
-- `win`/`loss` go through RankService.settle with a mode forced ranked, which is the SAME path a real
-- match takes — an admin-set trophy count skips placements and rewards, and would prove nothing.
local RANK_TEST_MODE = "1v1"

local function cmdRank(deps: Deps, player: Player, args: { string })
	local RankConfig = require(ReplicatedStorage.Config.RankConfig)
	local RankService = Import("RankService")
	local verb = string.lower(args[1] or "")
	local target = resolveTarget(player, if verb == "set" then args[3] else args[2])
	if not target then
		warn(string.format("%s /rank no player matching %q", tag(player), tostring(args[2])))
		return
	end
	if not deps.DataService:GetProfile(target) then
		warn(string.format("%s /rank %s's profile isn't loaded yet", tag(player), target.Name))
		return
	end

	if verb == "win" or verb == "loss" or verb == "lose" then
		-- Forced for the length of the settle only: the flag is what makes the mode ranked, and
		-- restoring it is what keeps a real race on this server from paying trophies afterwards.
		-- `Enabled` rides with it, or this command would silently do nothing while the ladder is dark --
		-- which is exactly when it is most useful, since it is the only way to walk the tiers.
		local was = RankConfig.RankedModes[RANK_TEST_MODE]
		local wasEnabled = RankConfig.Enabled
		RankConfig.RankedModes[RANK_TEST_MODE] = true
		RankConfig.Enabled = true
		local result = RankService.settle(target, verb == "win", RANK_TEST_MODE)
		RankConfig.RankedModes[RANK_TEST_MODE] = was
		RankConfig.Enabled = wasEnabled
		if result then
			print(string.format("%s /rank %s %s: %d -> %d (%+d) %s%s%s", tag(player), target.Name, verb,
				result.before, result.after, result.delta, result.tier.label,
				if result.placement then string.format(" [placement, %d left]", result.placementsLeft) else "",
				if #result.rewarded > 0 then " · paid " .. table.concat(result.rewarded, ", ") else ""))
		end
	elseif verb == "set" then
		local n = math.max(0, math.floor(tonumber(args[2]) or 0))
		deps.DataService:Set(target, { "Ranked", "Trophies" }, n)
		deps.DataService:Set(target, { "Ranked", "Season" }, RankConfig.Season)
		print(string.format("%s /rank set %s to %d trophies (%s)", tag(player), target.Name, n,
			(RankConfig.tierAt(n)).label))
	elseif verb == "reset" then
		-- Season 0 is the "not of this season" stamp; the next settle soft-resets off it for real.
		deps.DataService:Set(target, { "Ranked", "Season" }, 0)
		deps.DataService:Set(target, { "Ranked", "ClaimedTiers" }, {})
		print(string.format("%s /rank reset %s — next settle re-places them", tag(player), target.Name))
	else
		local snap = RankService.snapshot(target)
		print(string.format("%s /rank %s: %d trophies, %s (peak %d) · %dW/%dL · %d placement(s) left",
			tag(player), target.Name, snap.trophies, snap.tier.label, snap.peak,
			snap.wins, snap.losses, snap.placementsLeft))
	end
end

local function cmdPlate(deps: Deps, player: Player, args: { string })
	local field = PLATE_FIELDS[string.lower(args[1] or "")]
	if not field then
		warn(string.format("%s /plate <streak|level> [n] [player]", tag(player)))
		return
	end
	local target = resolveTarget(player, args[3])
	if not target then
		warn(string.format("%s /plate no player matching %q", tag(player), tostring(args[3])))
		return
	end
	if not deps.DataService:GetProfile(target) then
		warn(string.format("%s /plate %s's profile isn't loaded yet", tag(player), target.Name))
		return
	end
	local n = math.max(field.min, math.floor(tonumber(args[2]) or 1))
	deps.DataService:Set(target, field.key, n)
	print(string.format("%s /plate set %s's %s to %d", tag(player), target.Name, field.label, n))
end

-- /boardtag <stat|off> [place] [player] — wear a world-rank tag without being top 100, which is the
-- only way to look at one on a test server. Pinned in LeaderboardService, so the next fetch does not
-- wipe it; `off` gives the real standing back. It shows in both places the tag lives: the overhead
-- plate and the chat prefix. A staff role still wins the slot, so /untag yourself to see it.
local function boardMatching(wanted: string): string?
	local needle = string.lower(wanted)
	for _, board in LeaderboardConfig.Boards do
		local stat = string.lower(board.stat)
		if stat == needle or string.find(stat, needle, 1, true) or string.find(string.lower(board.title), needle, 1, true) then
			return board.stat
		end
	end
	return nil
end

local function cmdBoardTag(_deps: Deps, player: Player, args: { string })
	local LeaderboardService = Import("LeaderboardService")
	local first = string.lower(args[1] or "")
	local target = resolveTarget(player, args[3])
	if not target then
		warn(string.format("%s /boardtag no player matching %q", tag(player), tostring(args[3])))
		return
	end
	if first == "off" or first == "clear" or first == "none" then
		LeaderboardService.preview(target, nil)
		print(string.format("%s /boardtag cleared %s's preview — their real standing is back", tag(player), target.Name))
		return
	end
	local stat = if first ~= "" then boardMatching(first) else nil
	if not stat then
		local names: { string } = {}
		for _, board in LeaderboardConfig.Boards do
			table.insert(names, board.stat)
		end
		warn(string.format("%s /boardtag <%s|off> [place] [player]", tag(player), table.concat(names, "|")))
		return
	end
	local place = math.max(1, math.floor(tonumber(args[2]) or 1))
	LeaderboardService.preview(target, stat, place)
	print(string.format("%s /boardtag %s wears %s", tag(player), target.Name,
		LeaderboardConfig.tagText(stat, place) or stat))
end

-- /cruise [kartId] [size] [abilityId …] — free-roam the LOBBY on a kart with abilities live, without
-- walking to the training area. Every argument is optional and order-free: each token is read as a
-- kart, a size or an ability, whichever it matches (case-insensitively), so /cruise Kart3 0.5 Shield
-- and /cruise shield kart3 0.5 are the same command.
--
-- Anything you name that you don't own is GRANTED first. This is a staff toy for looking at karts and
-- abilities in a space you can actually see them in — refusing to spawn the kart the admin just asked
-- for would only send them to /give and back.
--
-- The kart is shrunk because the lobby was modelled around a walking player: at full size it fills the
-- walkways. Small enough to fit between the props, not so small it stops reading as your kart.
local CRUISE_SIZE = 0.62
local CRUISE_SIZE_MIN, CRUISE_SIZE_MAX = 0.2, 1.5

local function matchId(wanted: string, ids: { string }): string?
	local needle = string.lower(wanted)
	for _, id in ids do
		if string.lower(id) == needle then
			return id
		end
	end
	return nil
end

local function cmdCruise(deps: Deps, player: Player, args: { string })
	local TrainingService = Import("TrainingService")
	local first = string.lower(args[1] or "")
	if first == "off" or first == "stop" or first == "leave" then
		if not TrainingService.isTraining(player) then
			warn(string.format("%s /cruise off — you aren't on a lobby kart", tag(player)))
			return
		end
		TrainingService.leaveTraining(player)
		print(string.format("%s /cruise off — kart away, back on foot", tag(player)))
		return
	end

	local kartId: string?, size: number? = nil, nil
	local abilityIds: { string } = {}
	local unknown: { string } = {}
	for _, token in args do
		local asNumber = tonumber(token)
		local asKart = if asNumber then nil else matchId(token, KartConfigs.allKartIds())
		local asAbility = if asNumber or asKart then nil else matchId(token, AbilityConfigs.allIds())
		if asNumber then
			size = asNumber
		elseif asKart then
			kartId = asKart
		elseif asAbility then
			table.insert(abilityIds, asAbility)
		else
			table.insert(unknown, token)
		end
	end
	if #unknown > 0 then
		warn(string.format("%s /cruise: ignored %s — not a kart id, an ability id or a size",
			tag(player), table.concat(unknown, ", ")))
	end

	local AdminGifts = Import("AdminGifts")
	-- Equipped by writing the profile rather than through SetEquippedKart: that one respawns the kart
	-- on a lobby PAD, which teleports the caller away from the spot they typed the command on — and
	-- cruise() is about to build the kart under them anyway.
	if kartId then
		AdminGifts.give(player, "Karts", kartId)
		local owned = deps.DataService:Get(player, "OwnedKarts")
		if type(owned) == "table" and table.find(owned, kartId) then
			deps.DataService:Set(player, "EquippedKart", kartId)
		else
			warn(string.format("%s /cruise: could not grant %q — cruising on your equipped kart", tag(player), kartId))
		end
	end
	if #abilityIds > 0 then
		local rack = deps.DataService:Get(player, "EquippedAbilities")
		rack = if type(rack) == "table" then table.clone(rack) else {}
		for i, id in abilityIds do
			AdminGifts.give(player, "Abilities", id)
			rack[i] = id
		end
		deps.DataService:Set(player, "EquippedAbilities", rack)
		deps.DataService:Set(player, "EquippedAbility", rack[1])
	end

	-- Re-entrant on purpose: running /cruise again while already cruising rebuilds the kart where you
	-- are, which is how you swap kart or abilities without putting it away first. The spot is captured
	-- BEFORE the teardown — leaving returns the character to the lobby spawn, so asking afterwards
	-- where to put the kart answers "at the spawn point" and teleports the caller across the lobby.
	local floor = TrainingService.cruiseFloor(player)
	if TrainingService.isTraining(player) then
		TrainingService.leaveTraining(player)
	end
	local ok, why = TrainingService.cruise(player, floor)
	if not ok then
		warn(string.format("%s /cruise: %s", tag(player), why))
		return
	end
	local scale = math.clamp(size or CRUISE_SIZE, CRUISE_SIZE_MIN, CRUISE_SIZE_MAX)
	Import("AdminActions").sizeOp({ player.UserId }, scale, nil)
	local loadout = deps.DataService:Get(player, "EquippedAbilities")
	print(string.format("%s /cruise — %s at x%.2f, abilities: %s. /cruise off to stop",
		tag(player),
		tostring(deps.DataService:Get(player, "EquippedKart")),
		scale,
		if type(loadout) == "table" then table.concat(loadout, ", ") else "none"))
end

type Handler = (deps: Deps, player: Player, args: { string }) -> ()
-- Forward-declared: cmdHelp audits the table for commands nobody documented.
local handlers: { [string]: Handler }

-- /help — the command list, on screen and in the console. Grouped by what you'd be doing; the
-- audit at the bottom of cmdHelp names any handler this table forgot, so a command added without
-- a line here is reported rather than silently undiscoverable.
-- Case-insensitive id lookup so `/forcekart tank` lands like `/forcekart Tank`. An exact hit always
-- wins; nothing here matches on a prefix, because "Rocket" and "RocketRain" would be a coin flip.
local function matchId(word: string, ids: { string }): string?
	local needle = string.lower(word)
	for _, id in ids do
		if string.lower(id) == needle then
			return id
		end
	end
	return nil
end

local function forceLine(rec: any): string
	if not rec then
		return "nothing is being forced"
	end
	local what = Import("AdminForceLoadout").describe(rec)
	local left = math.max(0, rec.endsAt - os.time())
	return string.format("everyone on %s, %dm%02ds left%s", what, left // 60, left % 60,
		if rec.by then " (by " .. rec.by .. ")" else "")
end

-- /forcekart <kartId> [minutes] [here]  ·  /forceability <id> [minutes] [here]  ·  both at once.
--
-- Arguments are read by SHAPE, not by position: a catalogue kart id, an ability id, a duration and
-- the word `here` can arrive in any order, because the thing an admin types under pressure is
-- "/forcekart tank 5" and remembering which slot the minutes go in is not the job.
--
-- GLOBAL by default -- that is the whole point of it, and `here` is the opt-out. Everyone is handed
-- back their real kart and rack when the clock runs out, on /unforce, or when they leave.
local function cmdForce(_deps: Deps, player: Player, args: { string })
	local Force = Import("AdminForceLoadout")

	local kartId, abilityId, minutes: number? = nil, nil, nil
	local here, stop, status = false, false, false
	local unknown: { string } = {}

	for _, word in args do
		local low = string.lower(word)
		local kart = matchId(word, KartConfigs.allKartIds())
		local ability = matchId(word, AbilityConfigs.allIds())
		local seconds = parseDuration(word)
		if low == "here" or low == "local" or low == "thisserver" then
			here = true
		elseif low == "stop" or low == "off" or low == "end" or low == "unforce" then
			stop = true
		elseif low == "status" then
			status = true
		elseif kart then
			kartId = kart
		elseif ability then
			abilityId = ability
		elseif seconds then
			minutes = seconds / 60
		else
			table.insert(unknown, word)
		end
	end

	if stop then
		local was = Force.stop(here)
		print(string.format("%s /unforce%s — %s", tag(player), if here then " here" else "",
			if was then "everyone back on their own kart" else "nothing was running; told anyway"))
		return
	end
	if #unknown > 0 then
		warn(string.format("%s /forcekart: no kart or ability called %q — /listkarts and /listabilities say what exists",
			tag(player), unknown[1]))
		return
	end
	if status or (not kartId and not abilityId) then
		print(string.format("%s /forcekart: %s", tag(player), forceLine(Force.status())))
		print(string.format("%s /forcekart <kartId> [minutes] [here]   ·   /forceability <id> …   ·   /unforce",
			tag(player)))
		return
	end

	local rec, why = Force.start(kartId, abilityId, minutes, player.DisplayName, here)
	if not rec then
		warn(string.format("%s /forcekart: %s", tag(player), why or "failed"))
		return
	end
	print(string.format("%s /forcekart armed on %s — %s", tag(player),
		if here then "THIS server" else "EVERY server", forceLine(rec)))
end

-- /loans [player] · /loans clean [player|all] — who is holding something an admin lent them.
--
-- Every temp grant (a forced kart, a forced ability) is written into OwnedKarts / OwnedAbilities so
-- the spawn lifecycle will use it, and taken back when the event ends. That undo runs in three places
-- and one of them is a server that might die first, so the ledger is the only thing that can answer
-- "did anyone keep something". This prints it, and `clean` runs the sweep by hand.
--
-- A loan with NO event running is the leak this is looking for, and it is called out as one rather
-- than left for the reader to spot: during an event, every line here is expected.
-- /rental [player]                          what is RUNNING, and how long is left
-- /rental <abilityId> <minutes> [player]    start one now, skipping the token
-- /rental clear [abilityId|all] [player]    end one / all of them
--
-- The token half needs nothing of its own: `/additem tempab:900:Rocket` and `/give item <id>` already
-- hand one over, because a token IS an item id (Config/TokenConfig). This is the other half -- the
-- clock, which nothing could see or stop.
local function cmdRental(_deps: Deps, player: Player, args: { string })
	local Temp = Import("TempAbilityService")
	local first = string.lower(args[1] or "")
	local clearing = first == "clear" or first == "stop" or first == "end"

	if clearing then
		-- The middle word is optional and can be either thing, so it is read for what it IS: an ability
		-- id names one rental, anything else is the player whose lot is being ended.
		local which = if args[2] and AbilityConfigs.get(args[2]) then args[2] else nil
		local whoArg = if which or (args[2] and string.lower(args[2]) == "all") then args[3] else args[2]
		local target = resolveTarget(player, whoArg)
		if not target then
			warn(string.format("%s /rental clear: no player matching %q", tag(player), tostring(whoArg)))
			return
		end
		local ended = 0
		for _, id in Temp.activeIds(target) do
			if which == nil or id == which then
				ended += if Temp.revoke(target, id) then 1 else 0
			end
		end
		print(string.format("%s /rental clear%s → %s: ended %d", tag(player),
			if which then " " .. which else "", target.DisplayName, ended))
		return
	end

	local minutes = tonumber(args[2])
	if minutes then
		local abilityId = args[1]
		local target = resolveTarget(player, args[3])
		if not target then
			warn(string.format("%s /rental: no player matching %q", tag(player), tostring(args[3])))
			return
		end
		if not AbilityConfigs.get(abilityId) then
			warn(string.format("%s /rental unknown ability %q (see /listabilities)", tag(player), abilityId))
			return
		end
		local ok, why = Temp.grant(target, abilityId, math.max(1, math.floor(minutes * 60)),
			AnalyticsConfig.RewardSource.Admin)
		print(string.format("%s /rental %s %d min → %s: %s", tag(player), abilityId, minutes,
			target.DisplayName, if ok then "running" else tostring(why)))
		return
	end

	local who = args[1]
	local targets: { Player } = {}
	if who == nil or string.lower(who) == "all" or string.lower(who) == "everyone" then
		targets = Players:GetPlayers()
	else
		local one = resolveTarget(player, who)
		if not one then
			warn(string.format("%s /rental: no player matching %q", tag(player), tostring(who)))
			return
		end
		targets = { one }
	end
	local total = 0
	for _, target in targets do
		for _, id in Temp.activeIds(target) do
			total += 1
			print(string.format("%s   %s: %s — %ds left", tag(player), target.DisplayName, id,
				Temp.secondsLeft(target, id)))
		end
	end
	if total == 0 then
		print(string.format("%s /rental — nobody is renting anything", tag(player)))
	end
end

local function cmdLoans(_deps: Deps, player: Player, args: { string })
	local AdminLoan = Import("AdminLoan")
	local Force = Import("AdminForceLoadout")
	local running = Force.status() ~= nil

	local first = string.lower(args[1] or "")
	local clean = first == "clean" or first == "sweep" or first == "clear"
	local who = if clean then args[2] else args[1]

	local targets: { Player } = {}
	if who == nil or string.lower(who) == "all" or string.lower(who) == "everyone" then
		targets = Players:GetPlayers()
	else
		local one = resolveTarget(player, who)
		if not one then
			warn(string.format("%s /loans: no player matching %q", tag(player), tostring(who)))
			return
		end
		targets = { one }
	end

	if clean then
		local swept = 0
		for _, target in targets do
			local held = #AdminLoan.list(target)
			if held > 0 then
				-- The restores first, so the REAL kart and rack are written back while the loaned ids are
				-- still owned. The other way round the profile is left pointing at a kart it no longer has.
				Import("AdminVehicleSwap").restore(target.UserId, true)
				Force.forget(target.UserId)
				AdminLoan.closeAll(target)
				swept += held
			end
		end
		print(string.format("%s /loans clean — took back %d loan(s) across %d player(s)%s",
			tag(player), swept, #targets,
			if running then " (an event is still running; it will hand them out again)" else ""))
		return
	end

	local lines, total = 0, 0
	for _, target in targets do
		for _, entry in AdminLoan.list(target) do
			total += 1
			if lines < 20 then
				lines += 1
				print(string.format("%s   %s: %s (%s) — %ds ago%s", tag(player), target.DisplayName,
					entry.id, entry.field, os.time() - entry.at,
					if entry.by then " by " .. entry.by else ""))
			end
		end
	end
	if total == 0 then
		print(string.format("%s /loans — nothing is on loan%s", tag(player),
			if running then " yet (the event has not reached anyone here)" else ""))
		return
	end
	if total > lines then
		print(string.format("%s   …and %d more", tag(player), total - lines))
	end
	print(string.format("%s /loans — %d held.%s", tag(player), total,
		if running then " An event is running, so this is expected."
		else " NO event is running: these are leaks. /loans clean takes them back."))
end

local function discoLine(rec: any): string
	if not rec then
		return "no party running"
	end
	local left = math.max(0, rec.endsAt - os.time())
	return string.format("disco party, %dm%02ds left%s", left // 60, left % 60,
		if rec.by then " (by " .. rec.by .. ")" else "")
end

-- /disco [minutes] [here]  ·  /disco stop  ·  /disco status
--
-- The Disco Party: a ball out of the lobby hole, and for as long as it runs everyone has Dance Party
-- and Dance Party is on the shop shelf. GLOBAL by default, like /forcekart -- `here` is the opt-out.
local function cmdDisco(_deps: Deps, player: Player, args: { string })
	local Disco = Import("DiscoPartyService")

	local minutes: number? = nil
	local here, stop, status = false, false, false
	for _, word in args do
		local low = string.lower(word)
		local seconds = parseDuration(word)
		if low == "here" or low == "local" or low == "thisserver" then
			here = true
		elseif low == "stop" or low == "off" or low == "end" then
			stop = true
		elseif low == "status" then
			status = true
		elseif seconds then
			minutes = seconds / 60
		end
	end

	if stop then
		local was = Disco.stop(here)
		print(string.format("%s /disco stop%s — %s", tag(player), if here then " here" else "",
			if was then "party over" else "nothing was running; told anyway"))
		return
	end
	if status then
		print(string.format("%s /disco: %s", tag(player), discoLine(Disco.status())))
		return
	end

	local rec, why = Disco.start(minutes, player.DisplayName, here)
	if not rec then
		warn(string.format("%s /disco: %s", tag(player), why or "failed"))
		return
	end
	print(string.format("%s /disco armed on %s — %s", tag(player),
		if here then "THIS server" else "EVERY server", discoLine(rec)))
end

local HELP: { { title: string, lines: { string } } } = {
	{ title = "GRANT", lines = {
		"/give <volts|item|kart|ability|paint|kartskin|abilityskin|pass|all> <id> [qty] [player]",
		"/take <same args>              hand it back: same kinds, same ids, in reverse",
		"/givewheel [basic|exclusive] [xN] [player|all]   hand over Skin Wheels; `all` gives to EVERYONE",
		"                              also /wheels   ·   /wheel only ANIMATES one",
		"/volts [amount] [player]        top up a wallet (negative spends)",
		"/additem <itemId> [qty] [player]   ·   /removeitem <itemId> [qty] [player]",
		"/listitems  /listkarts  /listabilities      what exists + what's owned",
		"/grantkart <kartId> [player]   ·   /grantability <id> [player]",
		"/grantabilityskin <skinId> [player]",
		"/resetdots [player]            forget every 'seen' mark — owned cosmetics go NEW again",
		"/wipe [full] [player]          ERASE the profile back to a fresh account (type it twice to confirm)",
		"                               purchases + role survive unless you say full",
		"/lock [half|all]  strip ownership to see LOCKED states   ·   /unlock  grant everything",
		"/purge <player|userId>         strip THEIR catalogue to starters; offline players get it on next join",
		"/purgescan [status|stop]       sweep EVERY profile for the /unlock leak; rolls back or queues strips; resumable",
		"/rollback <player|userId>      restore ONE profile to its newest pre-leak version (30-day window)",
		"/voltdrop [place] [count] [min] [max]   scatter here: lobby | training | queue | shop | wheel",
		"                               | maps | <map> | hubs | all | everything | here | a+b",
		"/voltdrop clear                sweep them   ·   /voltdrop status  what's live",
		"/voltevent <place> [10m] [count] [min] [max]   EVERY server, restocked until time is up",
		"/voltevent stop|status         call the global drop off / report it",
		"/volttest [count]              hang some in front of your face to watch the pickup anim",
		"/voltrush [on|off] [place] [60m]   volt day on EVERY server: richer finale, and that place"
			.. " kept stocked",
		"/voltrush local on|off|auto    this server only   ·   /voltrush auto  back to the calendar",
		"/disco [minutes] [here]        DISCO PARTY: ball out of the lobby hole, everyone gets Dance",
		"                               Party and it stays on the shelf. EVERY server unless you say here",
		"/disco stop|status             call it off / report it",
		"/rental [player|all]           TEMPORARY abilities running right now, and how long is left",
		"/rental <abilityId> <minutes> [player]   start one without a token (1 min = watch it expire)",
		"/rental clear [abilityId|all] [player]   end it now",
		"/loans [player|all]            what admins have LENT people: forced karts + abilities",
		"/loans clean [player|all]      take them back by hand (the event end does it on its own)",
	} },
	{ title = "KART", lines = {
		"/size <0.15-6 | big | small | reset> [player]   grow or shrink a kart (mass + hitbox too)",
		"/equipkart <kartId> [player]   ·   /equipability <id> [slot] [player]",
		"/respawnkart [player]",
		"/gunner <player>  back-seat RPG rider   ·   /gunner ride <player>  YOU ride THEIRS",
		"/gunner off       ends whichever ride you are in, either end of it",
		"/speed [amount|off] [player]   held top-speed bonus (default 200); `all` for the server",
		"/cruise [kartId] [size] [abilityId …]   drive the LOBBY, abilities live   ·   /cruise off",
	} },
	{ title = "ROUND", lines = {
		"/skip  cut the current phase   ·   /endrace [player]  real result path now",
		"/fastwin [player|none]  fast-forward to the win screen   ·   /endmatch  bin it, no payout",
		"/matchmaking <format|matches bots [exclude]>  bot matches   ·   /matchclear",
		"/ffa [map] [count]            gather everyone in the LOBBY into ONE free-for-all with you",
		"                              also /freeforall, /gather   ·   /speed is also /fast",
		"                              names a map to skip the vote; a count fills the grid with bots",
		"RANKED IS IMMUNE: a player in a ranked match is skipped by every toy, loadout force and round",
		"                  control — an everyone-word names who it spared (Round/Ranked/RankGuard)",
		"/tutorial [reset|done]                        run the first-race tutorial (done = mark it, no race)",
		"/tutorialplace [on|off|status]                join AS a teleported first-timer (rejoin to see it)",
		"/matchserver [on|off|status] [mode]           boot Studio AS a reserved match server (Stop+Play)",
		"/lobbyguide [reset|status|off]                the post-race arrows: merchant, then the queue pads",
		"/onboarding                                   where every player in this server sits on the walkthrough",
		"/spectate [tutorial|<mode>|all|list]          watch a live match; the filter pins V + Switch to one mode",
		"/spectate <player>                            follow ONE person — their race, or the lobby if they are in it",
		"/void [status]                                drop under the world; the on-foot rescue should put you back",
		"/reset [seconds]                              reload your character and report which screens survived it",
		"/botperf [reset]                              ms/frame the AI costs this server",
		"/preloadaudit                                 failed fetches + hidden/unfetched, in YOUR F9 console",
		"/matchstatus  /matchcheck  /matchsplit  /matchverbose [on|off]",
		"/visible [fix]                 who is hidden from everyone else, and why (dead layer id, no body, travel flag)",
		"/leak [mark|now|<path>]        growth since the baseline · `now` counts what is here · a path drills in",
		"/duo [2|3|4]  driver + gunner pairs race (2v2 … 2v2v2v2)   ·   /duo status",
	} },
	{ title = "SHOW", lines = {
		"/testwin [n] [lose] [team] [cam] [karts [map]] [lvN|half] [off]   fake the win screen on your client",
		"/banner <overtime|victory|defeat|lap1|off>   ·   /overtime [off]",
		"/navarrow <wrongway|offroad|stopped|stalled|off>   hold a lost-driver state: banner, panel, road arrows",
		"/testinvite [party|1v1]   the Accept/Decline popup on your screen (answering it does nothing)",
		"/volthud [amount|off]   hold the Volts wallet open where you are standing (pays nothing)",
		"/day  /night  /lighting <day|night|auto>     server-wide lobby lighting",
		"/mothership   ·   /football [1|2|off|start|gather|team|shuffle|reset|stop|status]",
		"/wheel [crateId|Kind:id|gold] [xN] [player]   throw prize wheels on their screen (shows, grants nothing)",
		"/policy [on|off|real|status] [player]   fake the no-paid-random-items account policy: pulls the Wheels shelf and refuses crate buys for real",
		"/cover [seconds] [player]   play the zone-transition cover without travelling anywhere",
		"/testchat [player]   every economy chat line (unbox / buy / gift, [Server] + [Global]) on one screen",
	} },
	{ title = "STAFF", lines = {
		"/tag <player> <role>   ·   /untag <player>   ·   /tags",
		"/boardtag <stat|off> [place] [player]         wear a world-rank tag to look at it",
		"/hidetag [player]   ·   /showtag [player]     keep the rank, drop the plate",
		"/plate <streak|level> [n] [player]   what the overhead plate shows (streak 0 = level badge back)",
		"/rank [win|loss|set <n>|reset] [player]   drive the ranked ladder by hand",
		"/level <n|+n|-n> [player]   the account level (ranked wants 5)   ·   /xp <n> [player]",
		"/unlockranked [player]      put a profile on the ranked level floor, to test the queue",
		"/matchcount [player]        ranked vs normal: this server since boot, and one profile's lifetime",
		"/profile [player|userId] [key|json]   dump a profile: summary on screen, all of it in the console",
		"                               reads someone NOT in this server too — name or userId, read-only",
	} },
	{ title = "ALL", lines = {
		"<any command> everyone|server|*|@a   run it for EVERY player in the server",
		"                               type the exact same line twice: the first one only warns",
		"                               `all` works too, except where a command already means something by it",
		"<any command> global           …and on EVERY LIVE SERVER, not just this one",
		"                               implies `everyone` unless the command spends `all` on its own grammar",
		"                               (/give, /take, /lock, /task: write `all global` yourself)",
		"                               commands about YOUR session (/cruise, /gunner, /spectate) stay local",
		"/forcekart <kartId> [minutes] [here]     EVERY server drives it, then gets their own kart back",
		"/forceability <id> [minutes] [here]      same, into ability slot 1",
		"/forcekart <kartId> <abilityId> [mins]   both at once   ·   /unforce [here]  end it now",
		"/force  /forceloadout          same command; args are read by shape, so order never matters",
		"/forcekart                     what is running, and how long is left",
	} },
	{ title = "TASKS", lines = {
		"/task [list|complete|progress|celebrate|reset|roll|addrace|streak] …  daily-quest dev manager (id optional: slot number, or nothing = next open)",
	} },
}

-- Bare /help is an OVERVIEW: one line per group, names only. The screen mirror is capped at a
-- handful of lines (a centre toast, not a console), and full usage for every command at once would
-- be truncated to uselessness — `/help <word>` prints the matching usage lines instead.
local function cmdHelp(_deps: Deps, player: Player, args: { string })
	local filter = if args[1] then string.lower(args[1]) else nil
	local documented: { [string]: boolean } = {}
	local shown = 0
	for _, group in HELP do
		local hits: { string } = {}
		local names: { string } = {}
		for _, line in group.lines do
			for name in string.gmatch(line, "/([%a]+)") do
				if not documented[name] then
					documented[name] = true
					table.insert(names, "/" .. name)
				end
			end
			if filter and string.find(string.lower(line), filter, 1, true) then
				table.insert(hits, line)
			end
		end
		if filter then
			if #hits > 0 then
				print(string.format("%s ── %s", tag(player), group.title))
				for _, line in hits do
					print("   " .. line)
					shown += 1
				end
			end
		elseif #names > 0 then
			print(string.format("%s %-6s %s", tag(player), group.title, table.concat(names, " ")))
			shown += 1
		end
	end
	if filter then
		if shown == 0 then
			warn(string.format("%s /help: nothing matching %q", tag(player), filter))
		end
		return
	end
	print(string.format("%s /help <word> for usage (e.g. /help kart)", tag(player)))
	print(string.format("%s end any command with `everyone` to hit the whole server — twice to confirm", tag(player)))

	-- Aliases are legion (/gift, /coins, /rushwin …) and listing them all would bury the list, so
	-- only report a PRIMARY name nobody documented.
	local missing: { string } = {}
	for name in handlers do
		if not documented[name] then
			table.insert(missing, "/" .. name)
		end
	end
	table.sort(missing)
	if #missing > 0 then
		print(string.format("%s also (aliases / undocumented): %s", tag(player), table.concat(missing, " ")))
	end
end

-- /code <CODE> — PUBLIC. Every decision is CodeService's; this only carries the string across and
-- prints the answer, which the dispatcher mirrors onto the caller's screen.
local function cmdCode(_deps: Deps, player: Player, args: { string })
	local CodeService = Import("CodeService")
	if not args[1] then
		print("usage: /code <CODE>")
		return
	end
	local result = CodeService.redeem(player, args[1])
	if not result.ok then
		warn(result.reason)
		return
	end
	local parts: { string } = {}
	if (result.volts or 0) > 0 then
		table.insert(parts, string.format("%d Volts", result.volts))
	end
	if (result.given or 0) > 0 then
		table.insert(parts, string.format("%d item(s)", result.given))
	end
	print(string.format("Code redeemed: %s", #parts > 0 and table.concat(parts, " + ") or "done"))
end

-- /policy [on|off|real] [player] — see the shop the way a restricted account sees it. `real` drops the
-- override and puts Roblox's own answer back. Only the FORCED half is a test: the flag is the same one
-- the live gates read, so a forced `on` refuses purchases for real rather than only hiding the shelf.
local function cmdPolicy(_deps: Deps, player: Player, args: { string })
	if not isAdmin(player) then
		return
	end
	local PolicyGate = Import("PolicyGate")
	local sub = string.lower(args[1] or "status")
	local target = resolveTarget(player, args[2]) or player
	if sub == "status" then
		local forced = PolicyGate.overrideOf(target)
		print(string.format(
			"%s %s: paid random items %s (roblox says %s%s)",
			tag(player),
			target.Name,
			if PolicyGate.restricted(target) then "RESTRICTED" else "allowed",
			tostring(PolicyGate.actualOf(target)),
			if forced ~= nil then string.format("; forced %s", tostring(forced)) else ""
		))
		return
	end
	local forced: boolean? = if sub == "on" then true elseif sub == "off" then false elseif sub == "real" then nil else nil
	if sub ~= "on" and sub ~= "off" and sub ~= "real" then
		warn("usage: /policy [on|off|real|status] [player]")
		return
	end
	local now = PolicyGate.setOverride(target, forced)
	print(string.format("%s %s: paid random items %s%s", tag(player), target.Name,
		if now then "RESTRICTED" else "allowed",
		if sub == "real" then " (override cleared)" else " (forced)"))
end

-- /codes — ADMIN. list | reload | export
-- There is no `add` on purpose: experience configs are READ-ONLY to a running server. Codes are added
-- on Creator Hub, in Studio's File -> Open Configs, or via the Open Cloud Configs API, and land in
-- live servers with no restart. `export` prints the current set as JSON to edit and paste back.
local function cmdCodes(_deps: Deps, player: Player, args: { string })
	if not isAdmin(player) then
		return
	end
	local CodeService = Import("CodeService")
	local sub = string.lower(args[1] or "list")

	if sub == "reload" then
		print(if CodeService.refresh() then "codes re-read from the config" else "no config snapshot — built-ins only")
		return
	end
	if sub == "export" or sub == "json" then
		print("paste this into the `codes` config key:")
		print(CodeService.exportJson())
		return
	end

	local lines = CodeService.list()
	print(string.format("%d code(s) live:", #lines))
	for _, line in lines do
		print("  " .. line)
	end
end

-- /spectate — ADMIN. Drop into a live match from wherever you are, and decide which matches the V key
-- and the spectate bar's Switch button are allowed to land on.
--
-- The FILTER is the point of it. Watching first races on a busy server otherwise means cycling through
-- every 2v2 in between, and the one you wanted has ended by the time you get back to it. `tutorial` is
-- an alias for TutorialConfig.ModeId, so it keeps up if the mode is ever renamed.
local function cmdSpectate(_deps: Deps, player: Player, args: { string })
	if not isAdmin(player) then
		return
	end
	local Spectate = Import("SpectateService")
	local sub = string.lower(args[1] or "")

	if sub == "list" then
		local live = Spectate.live()
		print(string.format("%s %d live match(es):", tag(player), #live))
		for _, m in live do
			print(string.format("  %s  mode %s  %s  %d racer(s)", m.layer, m.mode or "?", m.phase or "?", m.racers))
		end
		return
	end

	if sub ~= "" then
		local id, ok = Spectate.setFilter(player, sub)
		if not ok then
			-- Not a mode, so try it as a PERSON: `/spectate bob` is the thing anyone types first, and
			-- it works whether they are racing or standing in the lobby.
			local who = resolveTarget(player, args[1])
			if who and who ~= player then
				local followed, why = Spectate.followPlayer(player, who)
				if followed then
					print(string.format("%s %s", tag(player), why))
				else
					warn(why)
				end
				return
			end
			warn(string.format("no mode or player called %q — try `tutorial`, `all`, a MatchModes id, or a"
				.. " username (/spectate list says what is running)", sub))
			return
		end
		print(string.format("%s spectate filter: %s", tag(player), id or "every match"))
	end

	local layer = Spectate.watchFirst(player)
	if layer then
		print(string.format("%s watching %s — arrows cycle racers, Switch hops matches, K leaves", tag(player), layer))
	else
		local filter = Spectate.filterOf(player)
		warn(string.format("nothing to watch%s", if filter then " in mode " .. filter else ""))
	end
end

handlers = {
	help = cmdHelp,
	spectate = cmdSpectate,
	spec = cmdSpectate,
	code = cmdCode,
	redeem = cmdCode,
	codes = cmdCodes,
	policy = cmdPolicy,
	size = cmdSize,
	scale = cmdSize,
	big = function(deps: Deps, player: Player, args: { string })
		cmdSize(deps, player, { "big", args[1] })
	end,
	small = function(deps: Deps, player: Player, args: { string })
		cmdSize(deps, player, { "small", args[1] })
	end,
	commands = cmdHelp,
	cmds = cmdHelp,
	tag = cmdTag,
	untag = cmdUntag,
	boardtag = cmdBoardTag,
	ranktag = cmdBoardTag,
	hidetag = hideCmd(true),
	showtag = hideCmd(false),
	unhidetag = hideCmd(false),
	tags = cmdTags,
	roles = cmdTags,
	rank = cmdRank,
	trophies = cmdRank,
	plate = cmdPlate,
	nameplate = cmdPlate,
	-- Their own module, forwarded rather than named here: this file's main chunk is at Luau's
	-- 200-local ceiling, and a `local function` per command is what pushed it over -- the failure is
	-- a require-time "Out of local registers", which takes LeakGuard and the server boot with it.
	level = function(...) return require(script.Parent.AdminProgressCommands).level(...) end,
	lvl = function(...) return require(script.Parent.AdminProgressCommands).level(...) end,
	xp = function(...) return require(script.Parent.AdminProgressCommands).xp(...) end,
	unlockranked = function(...) return require(script.Parent.AdminProgressCommands).unlockranked(...) end,
	rankedunlock = function(...) return require(script.Parent.AdminProgressCommands).unlockranked(...) end,
	matchcount = function(...) return require(script.Parent.AdminProgressCommands).matchcount(...) end,
	matchcounts = function(...) return require(script.Parent.AdminProgressCommands).matchcount(...) end,
	rankedcount = function(...) return require(script.Parent.AdminProgressCommands).matchcount(...) end,
	football = cmdFootball,
	volts = cmdVolts,
	coins = cmdVolts,
	voltdrop = cmdVoltDrop,
	voltdrops = cmdVoltDrop,
	dropvolts = cmdVoltDrop,
	voltevent = cmdVoltEvent,
	voltglobal = cmdVoltEvent,
	globalvolts = cmdVoltEvent,
	voltrush = cmdVoltRush,
	voltday = cmdVoltRush,
	volttest = cmdVoltTest,
	testvolt = cmdVoltTest,
	voltface = cmdVoltTest,
	give = cmdGive,
	gift = cmdGive,
	grant = cmdGive,
	givewheel = cmdGiveWheel,
	givewheels = cmdGiveWheel,
	wheels = cmdGiveWheel,
	take = cmdTake,
	revoke = cmdTake,
	lock = cmdLock,
	unlock = cmdUnlock,
	grantall = cmdUnlock,
	purge = cmdPurge,
	strip = cmdPurge,
	purgescan = cmdPurgeScan,
	rollback = cmdRollback,
	grantabilityskin = cmdGrantAbilitySkin,
	resetdots = cmdResetDots,
	resetnew = cmdResetDots,
	wipe = cmdWipe,
	resetdata = cmdWipe,
	mothership = cmdMothership,
	wheel = cmdWheel,
	testchat = cmdTestChat,
	chattest = cmdTestChat,
	spin = cmdWheel,
	wheelspin = cmdWheel,
	rollsim = cmdRollSim,
	simroll = cmdRollSim,
	odds = cmdRollSim,
	cover = cmdCover,
	transition = cmdCover,
	gunner = cmdGunner,
	duo = cmdDuo,
	ungunner = function(deps: Deps, player: Player, _args: { string })
		cmdGunner(deps, player, { "off" })
	end,
	banner = cmdBanner,
	navarrow = cmdNavArrow,
	navarrows = cmdNavArrow,
	testinvite = cmdTestInvite,
	invitepreview = cmdTestInvite,
	volthud = cmdVoltHud,
	voltpill = cmdVoltHud,
	wallet = cmdVoltHud,
	preloadaudit = cmdPreloadAudit,
	assetaudit = cmdPreloadAudit,
	overtime = cmdOvertime,
	testwin = AdminTestWin.run,
	winscreen = AdminTestWin.run,
	day = lightingCmd("day"),
	night = lightingCmd("night"),
	lighting = lightingCmd(nil),
	light = lightingCmd(nil),
	task = cmdTask,
	tasks = cmdTask,
	additem = cmdAddItem,
	rental = cmdRental,
	rentals = cmdRental,
	giveitem = cmdAddItem,
	removeitem = cmdRemoveItem,
	listitems = cmdListItems,
	items = cmdListItems,
	skip = roundCmd("skip", false),
	skipphase = roundCmd("skip", false),
	endrace = roundCmd("endrace", false),
	endround = roundCmd("endrace", false),
	fastwin = roundCmd("fastwin", true),
	rushwin = roundCmd("fastwin", true),
	endmatch = roundCmd("endmatch", false),
	abortmatch = roundCmd("endmatch", false),
	botperf = cmdBotPerf,
	tutorial = cmdTutorial,
	firstrace = cmdTutorial,
	lobbyguide = cmdLobbyGuide,
	lobbytutorial = cmdLobbyGuide,
	onboarding = cmdOnboarding,
	funnel = cmdOnboarding,
	flags = cmdFlags,
	exploitflags = cmdFlags,
	anticheat = cmdFlags,
	profile = cmdProfile,
	dumpprofile = cmdProfile,
	profiledump = cmdProfile,
	playerdata = cmdProfile,
	reset = cmdReset,
	reloadcharacter = cmdReset,
	void = cmdVoid,
	voidtest = cmdVoid,
	tutorialplace = cmdTutorialPlace,
	matchserver = cmdMatchServer,
	tutorialhub = cmdTutorialPlace,
	raceserver = cmdTutorialPlace,
	matchmaking = cmdMatchmaking,
	simmatch = cmdMatchmaking,
	ffa = cmdFFA,
	freeforall = cmdFFA,
	gather = cmdFFA,
	speed = cmdSpeed,
	fast = cmdSpeed,
	matchclear = cmdMatchClear,
	matchcheck = cmdMatchCheck,
	matchsplit = cmdMatchSplit,
	visible = cmdVisible,
	vis = cmdVisible,
	invisible = cmdVisible,
	whyinvisible = cmdVisible,
	matchstatus = cmdMatchStatus,
	matches = cmdMatchStatus,
	matchverbose = cmdMatchVerbose,
	leak = cmdLeak,
	leakprobe = cmdLeak,
	cruise = cmdCruise,
	drive = cmdCruise,
	lobbykart = cmdCruise,
	uncruise = function(deps: Deps, player: Player, _args: { string })
		cmdCruise(deps, player, { "off" })
	end,
	equipkart = cmdEquipKart,
	respawnkart = cmdRespawnKart,
	grantkart = cmdGrantKart,
	listkarts = cmdListKarts,
	karts = cmdListKarts,
	equipability = cmdEquipAbility,
	loans = cmdLoans,
	loan = cmdLoans,
	disco = cmdDisco,
	discoparty = cmdDisco,
	party = cmdDisco,
	force = cmdForce,
	forcekart = cmdForce,
	forceability = cmdForce,
	forceloadout = cmdForce,
	unforce = function(deps: Deps, p: Player, args: { string })
		cmdForce(deps, p, { "stop", args[1] or "" })
	end,
	grantability = cmdGrantAbility,
	listabilities = cmdListAbilities,
	abilities = cmdListAbilities,
}

-- Commands any player may run. /football is a hidden feature, not a dev tool — there is nothing to
-- find unless FootballConfig.Enabled is on, and the service does its own validation.
local PUBLIC_COMMANDS: { [string]: true } = {
	football = true,
	code = true, -- everyone redeems; /codes (the manager) stays admin-only
	redeem = true,
}

-- Aiming a command at EVERYONE is the one mistake that can't be walked back — `/wipe all` is every
-- profile on the server. Any of these words in the argument list turns the command into a broadcast,
-- and a broadcast only runs on the SECOND identical message, so the warning is read before it lands.
local EVERYONE_TOKENS: { [string]: true } = {
	all = true,
	everyone = true,
	everybody = true,
	server = true,
	["*"] = true,
	["@a"] = true,
}

-- These spend the word "all" on their own grammar (/lock all karts, /task complete all). They still
-- broadcast on the unambiguous words.
local ALL_IS_NOT_A_TARGET: { [string]: true } = {
	-- /ffa takes a map and a bot count, no target at all: the relay appending "all" made every
	-- `/ffa global` look for a map called "all" and start nothing anywhere.
	ffa = true,
	lock = true,
	unlock = true,
	grantall = true,
	task = true,
	tasks = true,
	give = true,
	gift = true,
	grant = true,
	take = true,
	revoke = true,
	voltdrop = true,
	voltdrops = true,
	dropvolts = true,
}

local CONFIRM_WINDOW = 30
local everyoneArmed: { [number]: { key: string, at: number } } = {}

local function everyoneIndex(cmd: string, args: { string }): number?
	for i, token in args do
		local word = string.lower(token)
		if EVERYONE_TOKENS[word] and not (word == "all" and ALL_IS_NOT_A_TARGET[cmd]) then
			return i
		end
	end
	return nil
end

local function confirmSpread(player: Player, cmd: string, message: string, global: boolean): boolean
	local key = string.lower(message)
	local armed = everyoneArmed[player.UserId]
	if armed and armed.key == key and os.clock() - armed.at < CONFIRM_WINDOW then
		everyoneArmed[player.UserId] = nil
		return true
	end
	everyoneArmed[player.UserId] = { key = key, at = os.clock() }
	warn(string.format("%s ARE YOU SURE? /%s will be applied to %s.", tag(player), cmd,
		if global then "EVERY PLAYER ON EVERY LIVE SERVER — you cannot see most of them"
		else string.format("EVERYONE in this server (%d player(s))", #Players:GetPlayers())))
	warn(string.format("Type the exact same command again within %ds to confirm.", CONFIRM_WINDOW))
	return false
end

-- Replay the command once per player with the everyone-word swapped for that player's Name, so each
-- handler keeps its normal single-target path and nothing has to learn about broadcasting.
local function runForEveryone(deps: Deps, caller: Player, cmd: string, handler: Handler, args: { string }, at: number)
	local thread = coroutine.running()
	-- N handlers' worth of output would bury the caller's screen under the 10-line cap; the console
	-- still gets every line, the screen gets the count.
	local reply = Reply.detach(thread)

	broadcasting = true
	-- An everyone-word does not refuse over one ranked racer: it applies to everyone it may and names
	-- who it left out (Round/Ranked/RankGuard).
	local RankGuard = Import("RankGuard")
	local immune = RankGuard.Commands[cmd] == true
	local done, failed, spared = 0, 0, {}
	for _, target in Players:GetPlayers() do
		if immune and RankGuard.protects(target) then
			table.insert(spared, target.Name)
			continue
		end
		local copy = table.clone(args)
		copy[at] = target.Name
		local ok, err = pcall(handler, deps, caller, copy)
		if ok then
			done += 1
		else
			failed += 1
			Reply.consoleWarn(string.format("%s /%s errored on %s: %s", tag(caller), cmd, target.Name, tostring(err)))
		end
	end
	broadcasting = false

	Reply.attach(thread, reply)
	print(string.format("%s /%s applied to EVERYONE — %d player(s)%s", tag(caller), cmd, done,
		if failed > 0 then string.format(", %d failed (see console)", failed) else ""))
	local line = RankGuard.line(spared)
	if line then
		warn(string.format("%s %s", tag(caller), line))
	end
end

-- Run a command the way this server would have run it if it had been typed here: fanned out over
-- every player when an everyone-word is present, once otherwise. Shared by the chat path and the
-- cross-server relay, so a relayed command can never drift from a local one.
local function runHere(deps: Deps, caller: Player, cmd: string, handler: Handler, args: { string }, everyoneAt: number?)
	if everyoneAt then
		runForEveryone(deps, caller, cmd, handler, args, everyoneAt)
		return
	end
	-- RANKED IS IMMUNE. Checked here rather than in each handler: this is the one place every command
	-- passes through with both its name and its arguments still intact.
	local blocked = Import("RankGuard").blocksCommand(caller, cmd, args)
	if blocked then
		warn(string.format("%s /%s refused — %s", tag(caller), cmd, blocked))
		return
	end
	local ok, err = pcall(handler, deps, caller, args)
	if not ok then
		warn(string.format("%s handler /%s errored: %s", tag(caller), cmd, tostring(err)))
	end
end

-- The GLOBAL half. Most commands only ever reached the server the admin was standing in, which for a
-- game that runs a hub plus match servers means "the handful of people who happened to be near you".
-- Adding `global` to any of them relays the line to every live server, which then runs it through
-- runHere -- same handlers, same everyone-fan-out, same confirmation already paid for.
local RELAY_TOPIC = "AdminCmd"

local GLOBAL_TOKENS: { [string]: true } = {
	global = true,
	allservers = true,
	everyserver = true,
	crossserver = true,
}

-- Handlers that already decide between here and everywhere on their own (/voltdrop global arms the
-- event, /forcekart is global unless you say `here`). Relaying these would arm the same event twice,
-- so the word is left in the args for the handler to read.
local OWNS_GLOBAL: { [string]: true } = {
	voltdrop = true,
	voltdrops = true,
	dropvolts = true,
	voltevent = true,
	voltglobal = true,
	globalvolts = true,
	force = true,
	forcekart = true,
	forceability = true,
	forceloadout = true,
	unforce = true,
	disco = true,
	discoparty = true,
	party = true,
}

-- Commands the relay must not carry. Two reasons, both fatal to a relay: it acts on the CALLER's own
-- kart/screen/session (there is no caller on the other servers), or it only prints (the answer would
-- land in a console nobody is reading). /wipe and /purge are excluded on purpose -- an irreversible
-- profile op should stay something you aim by hand.
local NEVER_GLOBAL: { [string]: true } = {
	help = true, commands = true, cmds = true,
	gunner = true, ungunner = true, duo = true,
	cruise = true, uncruise = true, drive = true, lobbykart = true,
	spectate = true, spec = true, cover = true, transition = true,
	preloadaudit = true, assetaudit = true,
	volttest = true, testvolt = true, voltface = true,
	profile = true, dumpprofile = true, profiledump = true, playerdata = true,
	loans = true, loan = true,
	listkarts = true, karts = true, listabilities = true, abilities = true,
	listitems = true, items = true, codes = true,
	matchstatus = true, matches = true, matchcheck = true,
	visible = true, vis = true, invisible = true, whyinvisible = true,
	leak = true, leakprobe = true,
	purgescan = true, rollback = true, purge = true, strip = true,
	wipe = true, resetdata = true,
	navarrow = true, navarrows = true, banner = true,
	testinvite = true, invitepreview = true,
	volthud = true, voltpill = true, wallet = true,
	rollsim = true, simroll = true, odds = true, onboarding = true, funnel = true,
}

local function globalIndex(args: { string }): number?
	for i, token in args do
		if GLOBAL_TOKENS[string.lower(token)] then
			return i
		end
	end
	return nil
end

local function publishRelay(caller: Player, cmd: string, args: { string })
	-- `global` on its own would land on ONE arbitrary player per server for the commands that take a
	-- trailing [player], which is never what it was typed to mean. The exceptions are the handlers
	-- that spend "all" on their own grammar (/give all, /lock all) -- there it stays explicit.
	local sent = table.clone(args)
	if not everyoneIndex(cmd, sent) and not ALL_IS_NOT_A_TARGET[cmd] then
		table.insert(sent, "all")
	end
	-- `by` is the log's name and `byDisplay` the one a player is ever shown; the console wants the
	-- unique one and a toast wants the one over their head.
	Import("Broadcast").publish(RELAY_TOPIC,
		{ cmd = cmd, args = sent, by = caller.Name, byDisplay = caller.DisplayName, byId = caller.UserId })
	print(string.format("%s /%s sent to EVERY server%s", tag(caller), cmd,
		if #sent > 0 then " — " .. table.concat(sent, " ") else ""))
end

local function handleMessage(deps: Deps, player: Player, message: string)
	if string.sub(message, 1, 1) ~= "/" then return end

	local tokens = tokenize(message)
	if #tokens == 0 then return end

	local cmd = string.lower(string.sub(tokens[1], 2))
	if not (isAdmin(player) or PUBLIC_COMMANDS[cmd]) then return end

	local args: { string } = {}
	for i = 2, #tokens do table.insert(args, tokens[i]) end

	local thread = coroutine.running()
	local reply = Reply.open(thread)

	local handler = handlers[cmd]
	local admin = isAdmin(player)
	local globalAt = if handler and admin and not OWNS_GLOBAL[cmd] then globalIndex(args) else nil
	if globalAt and NEVER_GLOBAL[cmd] then
		table.remove(args, globalAt)
		warn(string.format("%s /%s can't leave this server — it acts on YOUR session. Running it here.",
			tag(player), cmd))
		globalAt = nil
	end
	local everyoneAt = if handler and admin then everyoneIndex(cmd, args) else nil

	if not handler then
		warn(string.format("%s unknown command /%s — try /help", tag(player), cmd))
	elseif globalAt then
		table.remove(args, globalAt)
		-- Same two-type gate as an everyone-word, for the same reason: this one can't be walked back
		-- either, and it lands on servers the caller can't see.
		if confirmSpread(player, cmd, message, true) then
			publishRelay(player, cmd, args)
		end
	elseif everyoneAt and not confirmSpread(player, cmd, message, false) then
		-- confirmSpread said what is about to happen; it runs on the repeat.
	else
		runHere(deps, player, cmd, handler, args, everyoneAt)
	end

	Reply.close(thread)
	if #reply.lines > 0 then
		Network:FireClient("AdminNotice", player, table.concat(reply.lines, "\n"), reply.bad)
	end
end

function AdminCommands.attach(deps: Deps)
	-- The offline half of /purge: ProfileStore delivers it when a session next holds the profile —
	-- this server or any other — after ProfileLoaded, so the strip's writes land on live data.
	deps.DataService:OnMessage("StripCatalog", function(target: Player)
		local karts = stripCatalogue(deps, target, true)
		deps.DataService:Set(target, "LeakRepair", { at = os.time(), kind = "queued-strip" })
		print(string.format("[AdminCommands] queued purge landed on %s — karts kept: %s",
			target.Name, table.concat(karts, ", ")))
	end)

	-- The receiving end of `/<cmd> global`. Every server runs this, including the one the admin typed
	-- on (Broadcast dispatches locally first), so there is exactly one code path for both.
	Import("Broadcast").subscribe(RELAY_TOPIC, function(msg)
		if type(msg) ~= "table" or type(msg.cmd) ~= "string" or type(msg.args) ~= "table" then
			return
		end
		local cmd = string.lower(msg.cmd)
		local handler = handlers[cmd]
		if not handler or NEVER_GLOBAL[cmd] or OWNS_GLOBAL[cmd] then
			return
		end
		local args: { string } = {}
		for _, word in msg.args do
			if type(word) == "string" then
				table.insert(args, word)
			end
		end

		-- Handlers want a Player for their output prefix and for the [player] default. Nobody's screen
		-- should light up with another server's command output, so no reply thread is registered here
		-- and every line goes to the console only.
		local caller = (if type(msg.byId) == "number" then Players:GetPlayerByUserId(msg.byId) else nil)
			or Players:GetPlayers()[1]
		if not caller then
			return -- empty server; nothing to apply the command to anyway
		end

		local co = coroutine.running()
		Reply.markRelay(co, msg.byDisplay)
		Reply.consolePrint(string.format("[AdminCommands] relayed /%s %s (from %s)", cmd,
			table.concat(args, " "), tostring(msg.by)))
		local ok, err = pcall(runHere, deps, caller, cmd, handler, args, everyoneIndex(cmd, args))
		Reply.clearRelay(co)
		if not ok then
			Reply.consoleWarn(string.format("[AdminCommands] relayed /%s errored: %s", cmd, tostring(err)))
		end
	end)

	local function bind(player: Player)
		PlayerConns.track(player, player.Chatted:Connect(function(message)
			handleMessage(deps, player, message)
		end))
	end
	Players.PlayerAdded:Connect(bind)
	Players.PlayerRemoving:Connect(function(player)
		everyoneArmed[player.UserId] = nil
		wipeArmed[player.UserId] = nil
	end)
	for _, p in Players:GetPlayers() do
		bind(p)
	end
end

return AdminCommands
