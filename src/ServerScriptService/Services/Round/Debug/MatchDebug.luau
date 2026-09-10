--@title: MatchDebug
--[[@description: On-demand match-isolation diagnostics + a fake-matchmaking sandbox. Pure helper
	(no lifecycle) — call from the command bar / Studio MCP on the SERVER, or via the /matchmaking
	chat command. simulate() loads the race map and drops concurrent matches of driving BotDriver
	bots onto distinct layers, putting you into one in a real kart, so layer isolation (visibility /
	abilities / VFX) can be verified solo. dump()/checkIsolation() report + assert no cross-layer leak. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local Karts = require(ReplicatedStorage.Scripts.Abilities.Util.Karts)
local MatchModes = require(ReplicatedStorage.Config.MatchModes)
local Import = require(script:FindFirstAncestor("Services").Import)
local BotDriver = Import("BotDriver")

local MatchDebug = {}

local SIM_PREFIX = "SIM"

local function isSimLayer(v: any): boolean
	return typeof(v) == "string" and string.sub(v, 1, #SIM_PREFIX) == SIM_PREFIX
end

local function kartModels(): { Model }
	return MatchScene.eachKart()
end

local function mapSpawnParts(): { BasePart }
	local MapService = Import("MapService")
	local ok, pads = pcall(function()
		return MapService:GetSpawnParts()
	end)
	return if ok and type(pads) == "table" then pads else {}
end

local function lobbySpawn(): BasePart?
	for _, name in { "LobbySpawnLocation", "SpawnLocation" } do
		local f = workspace:FindFirstChild(name, true)
		if f and f:IsA("BasePart") then
			return f :: BasePart
		end
	end
	return nil
end

-- ISOLATION REPORT ----------------------------------------------------------

-- Returns the list of leak strings (empty = isolated). Also prints a verdict.
function MatchDebug.checkIsolation(): { string }
	local leaks: { string } = {}
	local karts = kartModels()

	for _, m in karts do
		local oid = m:GetAttribute("OwnerUserId")
		if typeof(oid) == "number" then
			local p = Players:GetPlayerByUserId(oid :: number)
			if p then
				local kl = Karts.layer(m)
				local pl = tostring(p:GetAttribute("MatchId") or "")
				if kl ~= pl then
					table.insert(leaks, string.format("kart/owner layer mismatch — %s kart=%q player=%q", p.Name, kl, pl))
				end
			end
		end
	end

	for i = 1, #karts do
		for j = i + 1, #karts do
			local la, lb = Karts.layer(karts[i]), Karts.layer(karts[j])
			if la ~= lb and Karts.sameLayer(karts[i], karts[j]) then
				table.insert(leaks, string.format("LEAK — karts on %q and %q report sameLayer=true", la, lb))
			end
		end
	end

	if #leaks == 0 then
		print("[MatchDebug] isolation OK — no cross-match leaks detected")
	else
		warn("[MatchDebug] ISOLATION LEAKS (" .. #leaks .. "):\n  " .. table.concat(leaks, "\n  "))
	end
	return leaks
end

function MatchDebug.dump()
	local lines = { "=== MATCH ISOLATION REPORT ===", "-- Players --" }
	for _, p in Players:GetPlayers() do
		lines[#lines + 1] = string.format(
			"  %-18s MatchId=%-6q ViewMatchId=%-6q",
			p.Name,
			tostring(p:GetAttribute("MatchId") or ""),
			MatchLayer.viewLayer(p)
		)
	end
	lines[#lines + 1] = "-- Karts (all match scenes) --"
	for _, m in kartModels() do
		local oid = m:GetAttribute("OwnerUserId")
		local owner = if typeof(oid) == "number" then Players:GetPlayerByUserId(oid :: number) else nil
		lines[#lines + 1] = string.format(
			"  owner=%-18s layer=%q%s",
			owner and owner.Name or tostring(oid),
			Karts.layer(m),
			if m:GetAttribute("SimBot") then " [bot]" else ""
		)
	end
	print(table.concat(lines, "\n"))
	MatchDebug.checkIsolation()
end

-- A one-shot snapshot of every live match: phase, chosen map, player + bot counts. Pairs with the
-- always-on [Match <id>] log stream (MatchLog) for tracking the per-match flow.
function MatchDebug.status()
	local MatchManager = Import("MatchManager")
	local MatchLog = Import("MatchLog")
	local snap = MatchManager:GetActiveSnapshot()
	local lines = { string.format("=== LIVE MATCHES (%d)  verbose=%s ===", #snap, tostring(MatchLog.isVerbose())) }
	for _, m in snap do
		lines[#lines + 1] = string.format(
			"  %-5s phase=%-12s map=%-12s players=%d bots=%d",
			m.id, tostring(m.phase), tostring(m.mapName), #m.players, m.botCount
		)
	end
	if #snap == 0 then
		lines[#lines + 1] = "  (none)"
	end
	print(table.concat(lines, "\n"))
end

-- FAKE MATCHMAKING (on the map) ---------------------------------------------

-- Put `who` into a REAL match (the full Match flow: grid spawn → held on the start line → 3-2-1-GO
-- countdown → race → results → back to lobby), with `botsPerMatch` AI racers filling the grid. Any
-- extra `matches` spin up bot-only races on hidden SIM layers so cross-match isolation still gets
-- exercised. This is the real system — not a drop-in sandbox — so you feel the actual race.
-- excludeSelf: don't put `who` in a match — spin up ALL `matches` as bot-only races on SIM layers
-- and leave the caller in the lobby (free to spectate with V / watch the Matches board / checkIsolation).
function MatchDebug.simulate(matches: number?, botsPerMatch: number?, _joinIndex: number?, who: Player?, excludeSelf: boolean?)
	MatchDebug.clearSim()
	local nMatches = matches or 1
	local perMatch = botsPerMatch or 5

	local MatchManager = Import("MatchManager")

	if excludeSelf then
		if not MatchManager:EnsureMapLoaded() then
			warn("[MatchDebug] no map to host bot matches — aborting")
			return
		end
		local pads = mapSpawnParts()
		local base = (pads[1] and pads[1].CFrame) or CFrame.new(0, 8, 0)
		for mi = 1, nMatches do
			BotDriver.spawnMatch(SIM_PREFIX .. mi, perMatch, base)
		end
		print(string.format("[MatchDebug] %d bot-only match(es) × %d bots — caller excluded (spectate with V)", nMatches, perMatch))
		return
	end

	local me = who or Players:GetPlayers()[1]
	if not me then
		warn("[MatchDebug] no player to matchmake")
		return
	end

	local id = MatchManager:Begin({ players = { me }, bots = perMatch })
	if not id then
		warn("[MatchDebug] could not start a real match (no map / at capacity). Aborting.")
		return
	end
	print(string.format(
		"[MatchDebug] %s in REAL match %q (+%d bots) — grid → countdown → race → lobby.",
		me.Name, id, perMatch
	))

	-- Extra bot-only races on hidden SIM layers (isolation: you should never see/feel these).
	local extra = math.max(0, nMatches - 1)
	if extra > 0 then
		local pads = mapSpawnParts()
		local base = (pads[1] and pads[1].CFrame) or CFrame.new(0, 8, 0)
		for mi = 1, extra do
			BotDriver.spawnMatch(SIM_PREFIX .. mi, perMatch, base)
		end
		print(string.format("[MatchDebug] +%d bot-only SIM match(es) for isolation", extra))
	end
end

function MatchDebug.clearSim()
	-- SIM layers only, like every other line in here. This was clearAll, which also wiped the bots out
	-- of whatever real matches were running alongside the sim.
	BotDriver.clearLayersWhere(isSimLayer)
	local KartService = require(ServerScriptService.Services.KartService.Main)
	local spawn = lobbySpawn()
	for _, p in Players:GetPlayers() do
		if isSimLayer(p:GetAttribute("MatchId")) or isSimLayer(p:GetAttribute("ViewMatchId")) then
			p:SetAttribute("MatchId", "")
			p:SetAttribute("ViewMatchId", "")
			KartService:DespawnFor(p)
			local char = p.Character
			if char and spawn then
				-- Defer: the kart unmount settles a frame later, else the pivot is stomped.
				task.delay(0.1, function()
					if p.Character == char and char.Parent then
						char:PivotTo(spawn.CFrame + Vector3.new(0, 4, 0))
					end
				end)
			end
		end
	end
	-- Tear down the now-empty SIM scenes (their bot karts are already gone, above).
	local root = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	if root then
		for _, scene in root:GetChildren() do
			if isSimLayer(scene.Name) then
				scene:Destroy()
			end
		end
	end
	print("[MatchDebug] sim cleared")
end

-- FORMATTED MATCHMAKING (2v2 / 3v3 / 5v5 / ffa / 1v1v1 …) -------------------

-- Parse a format token into a list of team sizes (nil = unrecognized):
--   "1v1","2v2","3v3","5v5","1v1v1","2v2v2" → the v-separated sizes;
--   "ffa" / "ffaN" → N one-player teams (default 6).
function MatchDebug.parseFormat(token: string): { number }?
	local s = string.lower(token)
	local ffaN = string.match(s, "^ffa(%d*)$")
	if ffaN then
		local n = tonumber(ffaN) or 6
		local sizes = {}
		for _ = 1, math.max(2, n) do
			table.insert(sizes, 1)
		end
		return sizes
	end
	local sizes = {}
	for part in string.gmatch(s, "[^v]+") do
		local n = tonumber(part)
		if not n or n < 1 or n ~= math.floor(n) then
			return nil
		end
		table.insert(sizes, n)
	end
	if #sizes < 2 then
		return nil -- need at least two sides (1v1, 2v2, …)
	end
	return sizes
end

function MatchDebug.formatName(sizes: { number }): string
	return table.concat(sizes, "v")
end

-- Start a REAL match in the given format: you take one slot on team 1; bots fill the rest and are
-- assigned to teams so the scoreboard shows the right split (exactly 2 teams → team board; anything
-- else → the solo/FFA board).
function MatchDebug.matchmakeFormat(who: Player, sizes: { number }, wantMode: string?): string?
	MatchDebug.clearSim()
	local MatchManager = Import("MatchManager")

	local botTeamIds: { string } = {}
	for t, sz in sizes do
		local need = if t == 1 then sz - 1 else sz -- team 1 already has the human
		for _ = 1, need do
			table.insert(botTeamIds, "T" .. t)
		end
	end

	-- modeId names the shape when it maps to a real Play-menu mode, so the match runs that mode's race
	-- clock and payouts rather than the global default. A format with no mode row just goes without.
	-- A NAMED mode outranks the shape: several rows share one (a series 1v1 is still 1v1), and a caller
	-- that named one is asking for that mode's rules rather than for whatever matches first.
	local modeId: string? = wantMode
	if not modeId then
		for _, m in MatchModes.List do
			if #sizes == m.teamCount and sizes[1] == m.teamSize then
				modeId = m.id
				break
			end
		end
	end

	local id = MatchManager:Begin({
		players = { who },
		teams = { { who.UserId } },
		bots = #botTeamIds,
		botTeamIds = botTeamIds,
		modeId = modeId,
	})
	if not id then
		warn("[MatchDebug] could not start a formatted match (no map / at capacity / already in a match)")
		return nil
	end
	print(string.format(
		"[MatchDebug] %s in %s match %q — %d team(s), %d bot(s)",
		who.Name, MatchDebug.formatName(sizes), id, #sizes, #botTeamIds
	))
	return id
end

-- REAL MATCHES (need real drivers) ------------------------------------------
-- Karts are client-driven, so a moving racer must be a real connected player. Use Studio's Test tab
-- → "Clients and Server" with 2-3 players, then startSplit() for the true multi-match test.

function MatchDebug.startTogether(): string?
	local MatchManager = Import("MatchManager")
	local ps = Players:GetPlayers()
	if #ps == 0 then
		warn("[MatchDebug] no connected players")
		return nil
	end
	-- solo when there's only one of us: this is a debug start, not a real queue, so it should run
	-- rather than call itself off for having no opponent.
	local id = MatchManager:Begin({ players = ps, solo = #ps < 2 })
	print(string.format("[MatchDebug] started match %s with %d player(s)", tostring(id), #ps))
	return id
end

function MatchDebug.startSplit()
	local MatchManager = Import("MatchManager")
	local ps = Players:GetPlayers()
	if #ps < 2 then
		warn(string.format(
			"[MatchDebug] startSplit wants 2+ players (Test tab → 'Clients and Server'); got %d — starting anyway.",
			#ps
		))
	end
	for _, p in ps do
		-- solo: one player per match IS the test (two one-kart matches must stay separate), so these
		-- are exempt from the contest test that ends an opponentless match.
		local id = MatchManager:Begin({ players = { p }, solo = true })
		print(string.format("[MatchDebug] %s -> match %s", p.Name, tostring(id)))
	end
end

return MatchDebug
