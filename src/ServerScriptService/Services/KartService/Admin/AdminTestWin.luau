--!nonstrict
--@title: AdminTestWin
--[[@description:
	/testwin: the authored win screen on the caller's own screen, without racing. Split out of
	AdminCommands, which was at Luau's 200 top-level local cap.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local Enums = require(ReplicatedStorage.Scripts.Enums)
local Progression = require(ReplicatedStorage.Config.Progression)
local Rewards = require(ReplicatedStorage.Config.Rewards)
local Import = require(script:FindFirstAncestor("Services").Import)
local Reply = require(script.Parent.AdminReply)
local print, warn, tag = Reply.print, Reply.warn, Reply.tag

local AdminTestWin = {}

export type Deps = any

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
--   lvN    fake LEVELLING UP INTO level N (lv2, level15, lv40...): the XP bar runs out, the badges
--          roll over and that level's card plays. Bare `level` is lv2, the one the tutorial points at
--   half   the FIRST-RACE screen instead: level 1, bar stopped at half, level 2's reward advertised,
--          and the tutorial's NEW ABILITY UNLOCKED card, drawn even if you own the ability it names
--   off    clear it: sweeps any staged map and sends an Intermission phase to the caller
-- The level flags are DRAWING ONLY -- this fires the Scoreboard remote at the caller and writes no
-- profile, so previewing lv100 hands over nothing. Use /level to actually pay a rung.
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
	local levelAt: number? = nil
	for _, a in args do
		local low = string.lower(a)
		local n = tonumber(a)
		local lv = tonumber(string.match(low, "^lv(%d+)$") or string.match(low, "^level(%d+)$"))
		if lv then
			levelAt = math.clamp(math.floor(lv), 2, 100)
		elseif n then
			count = math.clamp(math.floor(n), 1, 8)
		else
			flags[low] = true
			table.insert(words, a)
		end
	end
	if flags.level and not levelAt then
		levelAt = 2 -- the rung the tutorial's half-full bar is pointing at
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

	-- THE XP HALF. Match.payout stamps both ends of the race onto the entry and the win screen animates
	-- between them, so faking a level-up is faking those four numbers -- no profile is touched.
	local mine: any = nil
	for _, e in results do
		if e.userId == player.UserId then
			mine = e
			break
		end
	end
	if mine and flags.half then
		-- The same stamp Match.payout puts on a tutorial result, so this previews the card by the door it
		-- actually comes through rather than by the empty-bar fallback.
		mine.tutorial = true
		mine.previewTeaser = true -- draw the card even though the caller owns the ability it names
		mine.levelBefore, mine.xpBefore = 1, 0
		mine.levelAfter = 1
		mine.xpAfter = math.floor(Progression.xpToNext(1) * (Rewards.FirstRaceXPFill or 0.5))
		mine.xp = mine.xpAfter
	elseif mine and levelAt then
		local from = math.max(1, levelAt - 1)
		local need = Progression.xpToNext(from)
		mine.levelBefore = from
		mine.xpBefore = math.floor(need * 0.7) -- starts near the end, so the run-out is worth watching
		mine.levelAfter = levelAt
		mine.xpAfter = math.floor(Progression.xpToNext(levelAt) * 0.25)
		mine.xp = (need - mine.xpBefore) + mine.xpAfter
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

	-- SHORT. This line is mirrored to the caller as a toast, and only ~42 characters fit on one
	-- (Notice.LINE_BUDGET) -- the old wording spent 44 of them re-explaining what /help already says.
	print(string.format("%s /testwin %d %s%s%s",
		tag(player), count, if isTeam then "team" else "ffa",
		if staged then (", podium on " .. tostring(mapName)) elseif flags.cam then ", cam" else "",
		if flags.half then ", half" elseif levelAt then string.format(", lv%d", levelAt) else ""))
end

AdminTestWin.run = cmdTestWin

return AdminTestWin
