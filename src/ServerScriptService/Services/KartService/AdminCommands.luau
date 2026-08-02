--!strict
--@title: AdminCommands
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Server-side chat-command interface for kart system testing (Studio
	iteration). Dispatches slash commands from Chatted when the caller passes
	the AdminAuth gate; output is server-console print/warn only.

	Commands: /give (/gift /grant), /volts, /equipkart, /respawnkart, /grantkart, /listkarts (/karts),
	/equipability, /grantability, /listabilities (/abilities),
	/grantabilityskin, /mothership, /task (/tasks) — daily-quest dev manager,
	/gunner <player> (/ungunner, /gunner off) — put another player on your back seat with an RPG,
	/testwin (/winscreen) — fake the win screen on your own client,
	/skip, /endrace [player], /fastwin [player|none], /endmatch — cut a LIVE race short
		(/fastwin fast-forwards every phase to a real win screen),
	/banner <overtime|victory|defeat|lap1|off> — slam a race banner on your own client,
	/overtime [off] — simulate sudden death on your own client (banner + final-stretch music),
	/day /night /lighting (/light) — force the lobby day/night half server-wide,
	/tag /untag /tags (/roles) — staff role tags (see Config.RoleConfig),
	/hidetag /showtag [player] — go incognito: keep the rank, drop the plate + chat prefix.

	/football is the exception to all of the above: any player may run it, and it answers on their
	screen rather than the console (see PUBLIC_COMMANDS). Its join/leave verbs are public; the
	match-running section (start/gather/team/shuffle/reset/stop/status) is gated on isAdmin inside
	the handler, not by PUBLIC_COMMANDS.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Network = require(ReplicatedStorage.Scripts.Network)
local Enums = require(ReplicatedStorage.Scripts.Enums)
local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local ItemConfig = require(ReplicatedStorage.Config.ItemConfig)
local AbilitySkinConfig = require(ReplicatedStorage.Config.AbilitySkinConfig)
local AbilityShopConfig = require(ReplicatedStorage.Config.AbilityShopConfig)
local KartShopConfig = require(ReplicatedStorage.Config.KartShopConfig)
local KartSkinConfig = require(ReplicatedStorage.Config.KartSkinConfig)
local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)
local RoundConfig = require(ReplicatedStorage.Config.RoundConfig)
-- Shared admin gate (same allowlist the abuse panel uses).
local Import = require(script:FindFirstAncestor("Services").Import)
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
	},
}

local isAdmin = AdminAuth.isAdmin

-- Same reason as Match's RaceOvertime: the client connects to this at boot, long before any
-- /banner is typed, and a remote that doesn't exist yet parks the listener on a WaitForChild.
Network.getRemoteEvent("ShowBanner")

local function tag(player: Player): string
	return string.format("[AdminCommands][%s]", player.Name)
end

local function tokenize(message: string): { string }
	local tokens: { string } = {}
	for token in string.gmatch(message, "%S+") do
		table.insert(tokens, token)
	end
	return tokens
end

local function cmdEquipKart(deps: Deps, player: Player, args: { string })
	local kartId = args[1]
	if not kartId then
		warn(string.format("%s /equipkart requires <kartId>", tag(player)))
		return
	end
	local ok, reason = deps.KartService.SetEquippedKart(player, kartId)
	if ok then
		print(string.format("%s equipped kart %q", tag(player), kartId))
	else
		warn(string.format("%s failed to equip kart %q: %s", tag(player), kartId, tostring(reason)))
	end
end

local function cmdRespawnKart(deps: Deps, player: Player, _args: { string })
	local ok = deps.KartService.RespawnKart(player)
	if ok then
		print(string.format("%s respawned kart", tag(player)))
	else
		warn(string.format("%s failed to respawn kart (no character or no profile?)", tag(player)))
	end
end

local function cmdGrantKart(deps: Deps, player: Player, args: { string })
	local kartId = args[1]
	if not kartId then
		warn(string.format("%s /grantkart requires <kartId>", tag(player)))
		return
	end
	if not KartConfigs.exists(kartId) then
		warn(string.format("%s /grantkart unknown kartId %q", tag(player), kartId))
		return
	end
	if not deps.DataService:GetProfile(player) then
		warn(string.format("%s /grantkart no profile loaded", tag(player)))
		return
	end
	local owned = deps.DataService:Get(player, "OwnedKarts")
	local newList: { string } = {}
	if type(owned) == "table" then
		for _, id in owned do
			table.insert(newList, id)
		end
	end
	if table.find(newList, kartId) then
		print(string.format("%s already owns %q", tag(player), kartId))
		return
	end
	table.insert(newList, kartId)
	deps.DataService:Set(player, "OwnedKarts", newList)
	Import("Analytics").reward(player, AnalyticsConfig.RewardKind.Kart, kartId, AnalyticsConfig.RewardSource.Admin)
	print(string.format("%s granted kart %q (OwnedKarts now: %s)",
		tag(player), kartId, table.concat(newList, ", ")))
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

local function cmdEquipAbility(deps: Deps, player: Player, args: { string })
	local abilityId = args[1]
	if not abilityId then
		warn(string.format("%s /equipability requires <abilityId>", tag(player)))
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
	local owned = deps.DataService:Get(player, "OwnedAbilities")
	if type(owned) ~= "table" or not table.find(owned, abilityId) then
		warn(string.format("%s /equipability player does not own %q", tag(player), abilityId))
		return
	end
	deps.DataService:Set(player, "EquippedAbility", abilityId)
	print(string.format("%s equipped ability %q", tag(player), abilityId))
end

local function cmdGrantAbility(deps: Deps, player: Player, args: { string })
	local abilityId = args[1]
	if not abilityId then
		warn(string.format("%s /grantability requires <abilityId>", tag(player)))
		return
	end
	if not AbilityConfigs.exists(abilityId) then
		warn(string.format("%s /grantability unknown abilityId %q", tag(player), abilityId))
		return
	end
	if AbilityConfigs.isDisabled(abilityId) then
		warn(string.format("%s /grantability %q is disabled", tag(player), abilityId))
		return
	end
	if not deps.DataService:GetProfile(player) then
		warn(string.format("%s /grantability no profile loaded", tag(player)))
		return
	end
	local owned = deps.DataService:Get(player, "OwnedAbilities")
	local newList: { string } = {}
	if type(owned) == "table" then
		for _, id in owned do table.insert(newList, id) end
	end
	if table.find(newList, abilityId) then
		print(string.format("%s already owns ability %q", tag(player), abilityId))
		return
	end
	table.insert(newList, abilityId)
	deps.DataService:Set(player, "OwnedAbilities", newList)
	Import("Analytics").reward(player, AnalyticsConfig.RewardKind.Ability, abilityId, AnalyticsConfig.RewardSource.Admin)
	print(string.format("%s granted ability %q (OwnedAbilities now: %s)",
		tag(player), abilityId, table.concat(newList, ", ")))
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

-- /matchverbose [on|off] — toggle the gated MatchLog.trace stream (arena slots, vote detail, …).
local function cmdMatchVerbose(_deps: Deps, player: Player, args: { string })
	local MatchLog = Import("MatchLog")
	local arg = (args[1] or ""):lower()
	local on = arg ~= "off" and arg ~= "0" and arg ~= "false"
	MatchLog.setVerbose(on)
	print(string.format("%s /matchverbose: %s", tag(player), if on then "ON" else "off"))
end

-- Resolve an optional trailing "who" arg (case-insensitive name prefix) to a player, defaulting to
-- the caller.
local function resolveTarget(caller: Player, who: string?): Player?
	if not who then
		return caller
	end
	local needle = string.lower(who)
	for _, p in Players:GetPlayers() do
		if string.sub(string.lower(p.Name), 1, #needle) == needle then
			return p
		end
	end
	return nil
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

local function cmdMothership(_deps: Deps, player: Player, _args: { string })
	Import("AdminMothership").summon()
	print(string.format("%s /mothership summoned", tag(player)))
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

	local who = args[1]
	local off = who ~= nil and (string.lower(who) == "off" or string.lower(who) == "stop")
	-- A bare /gunner drops the rider only when there IS one; otherwise it's someone reaching for the
	-- command without knowing its shape, and a refusal would read as the command being broken.
	if off or (who == nil and GunnerService.riderOf(player.UserId)) then
		if GunnerService.dismount(player.UserId) then
			print(string.format("%s /gunner off — rider dropped", tag(player)))
			say("Rider dropped")
		else
			say("You have no rider aboard")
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

-- /testwin [n] [team] [cam] [karts [map]] [off] — put the authored win screen on YOUR screen without
-- racing. Fires the real ShowBanner + WinnerShowcase + Scoreboard remotes at the caller only, so the
-- VICTORY slam, the banner, the stat cards and the rematch bar each run their real reveal against fake
-- rows.
--   n      1-8 racers to fake (default 3); you always finish 1st, the rest are other players then CPUs
--   team   split them into two teams — the team-match layout (Slot1 only, "{TEAM} TEAM WINS")
--   karts  stage the WORLD showcase too: load a map, pose placeholder karts on its podium Spots and
--          use the payload PodiumShowcase built from them, so the cards are checked against the real
--          framing. Add a map name (desert/forest/studs/underwater) to pick one; default Desert.
--   cam    take the camera + freeze kart views without staging a map (the bare cinematic path)
--   off    clear it: sweeps any staged map and sends an Intermission phase to the caller
-- The default is neither — UI only, no camera, no map, which is what makes it runnable in the lobby.
local TESTWIN_DURATION = 20 -- banner hold; longer than the real ShowcaseTime so it can be iterated on
local TESTWIN_LEAD = 0.35 -- banner before cards, mirroring Match's showcase -> Scoreboard gap
local TESTWIN_BANNER_LEAD = 2.9 -- VICTORY slam before the showcase; Match's RESULT_BANNER_LEAD
local TESTWIN_LINGER = 3 -- extra seconds the staged map outlives the cinematic before it is swept
local TESTWIN_OFFSET = Vector3.new(0, 2000, 0) -- staged well clear of any live arena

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

-- A map name from the loose args, matched case-insensitively against Assets.Maps ("desert" -> Desert).
local function resolveMapName(tokens: { string }): string?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local maps = assets and assets:FindFirstChild("Maps")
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
	local handle = Import("MapService"):LoadInstance(mapName, TESTWIN_OFFSET)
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

	local showcase = Import("PodiumShowcase").build(results, folder, handle.gameLogic(), TESTWIN_DURATION)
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
	task.delay(TESTWIN_DURATION + TESTWIN_LINGER, function()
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
		local root = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
		local anchor = if root and root:IsA("BasePart") then (root :: BasePart).CFrame else CFrame.new()
		payload = {
			anchorCFrame = anchor,
			focusPosition = anchor.Position,
			winners = winners,
			teamId = if isTeam then 1 else results[1].teamId,
			isTeam = isTeam,
			duration = TESTWIN_DURATION,
			uiOnly = not flags.cam,
		}
	end

	-- The full-screen VICTORY / DEFEAT slam runs AHEAD of the showcase in a real match, so the test has
	-- to lead with it too — otherwise the one part of the end screen this command can't check is the
	-- first thing the player sees.
	Network:FireClient("ShowBanner", player, { kind = if results[1].userId == player.UserId then "Victory" else "Defeat" })
	task.delay(TESTWIN_BANNER_LEAD, function()
		Network:FireClient("WinnerShowcase", player, payload)
		task.delay(TESTWIN_LEAD, function()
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
--   /task complete <id> [player]         — force-complete a quest in today's set (pays + toasts)
--   /task progress <id> <amount> [player]— set a quest's raw progress (auto-claims at target)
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
		local id = args[2]
		if not id then
			warn(string.format("%s /task complete <id> [player]", tag(player)))
			return
		end
		forTarget(args[3], function(target)
			if QuestService.DevComplete(target, id) then
				print(string.format("%s completed %q for %s", tag(player), id, target.Name))
				print(QuestService.Status(target))
			else
				warn(string.format("%s /task complete: %q not in %s's set (see /task) or already done", tag(player), id, target.Name))
			end
		end)
	elseif sub == "progress" or sub == "set" then
		local id = args[2]
		local amount = tonumber(args[3])
		if not id or not amount then
			warn(string.format("%s /task progress <id> <amount> [player]", tag(player)))
			return
		end
		forTarget(args[4], function(target)
			if QuestService.DevSetProgress(target, id, amount) then
				print(QuestService.Status(target))
			else
				warn(string.format("%s /task progress: %q not in %s's set (see /task)", tag(player), id, target.Name))
			end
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
		warn(string.format("%s /task: unknown %q — list|complete|progress|reset|roll|addrace|streak", tag(player), sub))
	end
end

-- /lock [half|all] — strip ownership back so the LOCKED states can actually be looked at. Starters
-- (free karts, 0-price abilities) are always kept: they are owned from the first join, so locking them
-- would show a state no real player is ever in. The dev top-ups are switched off at the same time or
-- this lasts exactly until the next rejoin, when they grant everything straight back.
local function cmdLock(deps: Deps, player: Player, args: { string })
	if not deps.DataService:GetProfile(player) then
		warn(string.format("%s /lock no profile loaded", tag(player)))
		return
	end
	local all = (args[1] or "half") == "all"
	workspace:SetAttribute("KartDevMode", false)
	workspace:SetAttribute("AbilityDevMode", false)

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
		return KartShopConfig.isFreeKart(id)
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

	-- An equipped kart that just became unowned would leave the player driving something they do not
	-- have, so the equip falls back to the first kart still on the list.
	local equipped = deps.DataService:Get(player, "EquippedKart")
	if type(equipped) == "string" and not table.find(karts, equipped) and karts[1] then
		deps.DataService:Set(player, "EquippedKart", karts[1])
		print(string.format("%s /lock equipped kart was stripped; fell back to %q", tag(player), karts[1]))
	end
	print(string.format("%s /lock %s — karts kept: %s (KartDevMode + AbilityDevMode now false)",
		tag(player), if all then "all" else "half", table.concat(karts, ", ")))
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
		table.insert(kartIds, desc.Id)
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

-- /give <kind> <id> [qty] [player] — the one grant command; every kind routes through AdminGifts, so
-- it hands over exactly what a purchase would.
--   /give volts 5000 [player]          /give item crate_gold 3 [player]
--   /give kart Kart3 [player]          /give ability NitroBoost [player]
--   /give paint Gold [player]          /give kartskin Kart1_HoverKart [player]
--   /give abilityskin Rocket_Wingman [player]
--   /give all [player]                 -- the whole catalogue
local GIVE_KINDS: { [string]: string } = {
	volts = "Volts", v = "Volts", coins = "Volts",
	item = "Items", items = "Items",
	kart = "Karts", karts = "Karts",
	ability = "Abilities", abilities = "Abilities",
	paint = "Paints", paints = "Paints",
	kartskin = "ModelSkins", modelskin = "ModelSkins", kartskins = "ModelSkins",
	abilityskin = "AbilitySkins", abilityskins = "AbilitySkins",
	all = "All", everything = "All",
}

local function cmdGive(_deps: Deps, player: Player, args: { string })
	local AdminGifts = Import("AdminGifts")
	local kind = GIVE_KINDS[string.lower(args[1] or "")]
	if not kind then
		warn(string.format("%s /give <volts|item|kart|ability|paint|kartskin|abilityskin|all> <id> [qty] [player]",
			tag(player)))
		return
	end

	if kind == "All" then
		local target = resolveTarget(player, args[2])
		if not target then
			warn(string.format("%s /give all: no player matching %q", tag(player), tostring(args[2])))
			return
		end
		local granted, total = AdminGifts.unlockAll(target)
		print(string.format("%s /give all → %s: %d newly granted of %d", tag(player), target.Name, granted, total))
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
		warn(string.format("%s /give %s needs an id — known: %s",
			tag(player), kind, table.concat(AdminGifts.ids(kind), ", ")))
		return
	end
	local target = resolveTarget(player, whoArg)
	if not target then
		warn(string.format("%s /give: no player matching %q", tag(player), tostring(whoArg)))
		return
	end
	local ok, why = AdminGifts.give(target, kind, id, qty)
	print(string.format("%s /give %s → %s: %s%s", tag(player), kind, target.Name, why, if ok then "" else " FAILED"))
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

local handlers: { [string]: (deps: Deps, player: Player, args: { string }) -> () } = {
	tag = cmdTag,
	untag = cmdUntag,
	hidetag = hideCmd(true),
	showtag = hideCmd(false),
	unhidetag = hideCmd(false),
	tags = cmdTags,
	roles = cmdTags,
	football = cmdFootball,
	volts = cmdVolts,
	coins = cmdVolts,
	give = cmdGive,
	gift = cmdGive,
	grant = cmdGive,
	lock = cmdLock,
	unlock = cmdUnlock,
	grantall = cmdUnlock,
	grantabilityskin = cmdGrantAbilitySkin,
	mothership = cmdMothership,
	gunner = cmdGunner,
	ungunner = function(deps: Deps, player: Player, _args: { string })
		cmdGunner(deps, player, { "off" })
	end,
	banner = cmdBanner,
	overtime = cmdOvertime,
	testwin = cmdTestWin,
	winscreen = cmdTestWin,
	day = lightingCmd("day"),
	night = lightingCmd("night"),
	lighting = lightingCmd(nil),
	light = lightingCmd(nil),
	task = cmdTask,
	tasks = cmdTask,
	additem = cmdAddItem,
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
	matchmaking = cmdMatchmaking,
	simmatch = cmdMatchmaking,
	matchclear = cmdMatchClear,
	matchcheck = cmdMatchCheck,
	matchsplit = cmdMatchSplit,
	matchstatus = cmdMatchStatus,
	matches = cmdMatchStatus,
	matchverbose = cmdMatchVerbose,
	equipkart = cmdEquipKart,
	respawnkart = cmdRespawnKart,
	grantkart = cmdGrantKart,
	listkarts = cmdListKarts,
	karts = cmdListKarts,
	equipability = cmdEquipAbility,
	grantability = cmdGrantAbility,
	listabilities = cmdListAbilities,
	abilities = cmdListAbilities,
}

-- Commands any player may run. /football is a hidden feature, not a dev tool — there is nothing to
-- find unless FootballConfig.Enabled is on, and the service does its own validation.
local PUBLIC_COMMANDS: { [string]: true } = {
	football = true,
}

local function handleMessage(deps: Deps, player: Player, message: string)
	if string.sub(message, 1, 1) ~= "/" then return end

	local tokens = tokenize(message)
	if #tokens == 0 then return end

	local cmd = string.lower(string.sub(tokens[1], 2))
	if not (isAdmin(player) or PUBLIC_COMMANDS[cmd]) then return end

	local handler = handlers[cmd]
	if not handler then
		warn(string.format("%s unknown command /%s", tag(player), cmd))
		return
	end

	local args: { string } = {}
	for i = 2, #tokens do table.insert(args, tokens[i]) end

	local ok, err = pcall(handler, deps, player, args)
	if not ok then
		warn(string.format("%s handler /%s errored: %s", tag(player), cmd, tostring(err)))
	end
end

function AdminCommands.attach(deps: Deps)
	local function bind(player: Player)
		player.Chatted:Connect(function(message)
			handleMessage(deps, player, message)
		end)
	end
	Players.PlayerAdded:Connect(bind)
	for _, p in Players:GetPlayers() do
		bind(p)
	end
end

return AdminCommands
