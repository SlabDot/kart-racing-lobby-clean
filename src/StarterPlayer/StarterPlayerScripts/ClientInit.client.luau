--@title: ClientInit
--@author: Catalizn9
--@date: 04/22/26
--[[@description:
    Client entry point. ModuleLoader requires each Controllers child, runs :Init() on
    all, then :Start() on all. Add a controller by dropping a ModuleScript with :Init()/:Start().

    Controllers are grouped into folders (Menu/, Race/, Results/, Audio/, Monetization/,
    Shared/). The loader's FolderSearchDepth is 1, so it only auto-loads direct children of
    Controllers (DataController, KartController). A controller inside a group folder must carry
    a meta.json with Tags ["LOAD_MODULE"] (CollectionService loads it at any depth) AND the
    ClientOnly attribute -- without ClientOnly the server, which can see StarterPlayerScripts,
    would also require it. Shared/ holds lifecycle-free helpers (HudScale/Notice/UiConfig/
    MenuManager); they have no tag and are required on demand by the controllers that need them.
]]

local StarterPlayer = game:GetService("StarterPlayer")

if script.Parent == StarterPlayer.StarterPlayerScripts then
	return
end

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local ModuleLoader = require(ReplicatedStorage.ModuleLoader)
local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)
local Log = require(ReplicatedStorage.Scripts.Log)

-- WHICH BUILD AM I ACTUALLY RUNNING. Studio does not re-run a module when its source syncs, and Argon
-- does not sync at all while a session is in Play — so a test can silently exercise the code as it was
-- when Play was pressed. This line is the answer: bump the string with any change worth confirming
-- reached the session, and read it in the client Output before trusting anything else in there.
local BUILD = "2026-08-11 tutorial-arrival-9"
Log.print(`[ClientInit] build {BUILD} | place={game.PlaceId} raceServer={workspace:GetAttribute("RaceServer")}`)

-- WHICH PART OF THE BOOT. Every line below used to read "[ClientInit]" and every frame of it nested
-- under one ClientInit block in the profiler, so neither Output nor a capture could say which step
-- cost the time. `phase` names the step in both at once and the tail prints the ranked breakdown.
--
-- The ms is WALL CLOCK and counts the yields; the profiler label only covers the synchronous span,
-- because a scope left open across a frame boundary is closed by the engine. For a phase that yields
-- (UI.init, ModuleLoader) read the number, and read the profiler for the modules underneath it --
-- ModuleLoader labels each one Load::/Init::/Start::<module>.
local phaseTimes: { { name: string, ms: number } } = {}

local function phase<T>(name: string, fn: () -> T): T
	debug.profilebegin(`ClientInit/{name}`)
	local at = os.clock()
	local ok, result = pcall(fn)
	local ms = (os.clock() - at) * 1000
	debug.profileend()
	table.insert(phaseTimes, { name = name, ms = ms })
	if not ok then
		-- Never rethrow: a phase that fails must not take the rest of the boot with it, and the
		-- watchdog is what catches a boot that cannot continue.
		warn(`[ClientInit/{name}] FAILED after {string.format("%.0f", ms)}ms — {result}`)
		return nil :: any
	end
	return result
end

local function phaseSummary(): string
	local ranked = table.clone(phaseTimes)
	table.sort(ranked, function(a, b)
		return a.ms > b.ms
	end)
	local parts = {}
	for _, p in ranked do
		table.insert(parts, `{p.name} {string.format("%.0f", p.ms)}ms`)
	end
	return table.concat(parts, ", ")
end

-- Blink connects its OnClientEvent at REQUIRE time, and nothing required it until the loader reached
-- KartController -> RemoteKartView, seconds into boot. The server broadcasts kart poses at 30Hz from
-- its own boot, so every packet sent before that landed on a client with no listener and the engine
-- logged "BLINK_UNRELIABLE_REMOTE ... did you forget to implement OnClientEvent?". Requiring it here
-- closes the window; the module is cached, so RemoteKartView still gets the same table.
--
-- Off the boot thread with a bounded wait: BlinkClient bare-WaitForChilds its two remotes, and the
-- loader must never block on conditional content.
task.spawn(function()
	local net = ReplicatedStorage:WaitForChild("Net", 30)
	if not net then
		warn("[ClientInit] ReplicatedStorage.Net missing — kart pose replication is dead this session")
		return
	end
	require(net)
end)

-- The race controllers only matter on a match server. In the lobby they're useless, so anything
-- attributed MatchOnly is skipped.
--
-- ASKED OF THE SERVER. This used to compute the answer here, from `game.PrivateServerId` — which a
-- client cannot read at all: Roblox refuses it with "PrivateServerId cannot be checked on the client,
-- please check on the server" and hands back "". So the test was false on EVERY client including the
-- ones actually racing, and a real match server stripped its own match controllers. ServerInit stamps
-- the answer it already computed onto Workspace, which is replicated with the initial snapshot and so
-- is here before this script runs.
local isMatchServer = workspace:GetAttribute("RaceServer") == true
if not isMatchServer then
	local stripped = phase("strip:MatchOnly", function()
		local n = 0
		for _, m in script.Parent.Controllers:GetDescendants() do
			if m:IsA("ModuleScript") and m:GetAttribute("MatchOnly") then
				m:SetAttribute("IgnoreLoader", true)
				n += 1
			end
		end
		return n
	end)
	Log.print(`[ClientInit/strip:MatchOnly] {stripped} match controller(s) skipped — lobby server`)
end

-- Same idea one place further: on a tutorial server there is no lobby to open, so its shop panels
-- and world displays are skipped too (MatchmakingConfig.TutorialSkip). ServerInit stamps the flag.
if workspace:GetAttribute("TutorialPlace") == true then
	local stripped = phase("strip:Tutorial", function()
		local skip = MatchmakingConfig.tutorialSkipSet("Controllers")
		local n = 0
		for _, m in script.Parent.Controllers:GetDescendants() do
			if m:IsA("ModuleScript") and skip[m.Name] then
				m:SetAttribute("IgnoreLoader", true)
				n += 1
			end
		end
		return n
	end)
	Log.print(`[ClientInit/strip:Tutorial] {stripped} controller(s) skipped — tutorial server`)
end

-- Centralized UI: StarterGui is organized into Lobby/Training/Match/Spectate/Shared folders;
-- flatten them up to PlayerGui BEFORE the loader runs so every controller's
-- playerGui:WaitForChild("RaceHUD"/"MobileHud"/…) finds its ScreenGui (and ResetOnSpawn re-copies
-- are caught by the watcher UI.init connects). MUST be before ModuleLoader.Start.
local UI = require(script.Parent.Controllers:WaitForChild("Shared"):WaitForChild("UI"))
phase("UI.init", UI.init)

-- Never-stuck boot: start a top-level watchdog BEFORE the loader. It runs on its own timer thread,
-- so even if the loader's main thread freezes (server-wait, a controller Init yielding forever), it
-- still fires and shows a self-contained Rejoin card naming the stalled phase — instead of a frozen
-- screen. BootFailure/BootState depend on nothing the loader provides. Disarmed by markReady below,
-- once the boot overlay is actually gone.
local Shared = script.Parent.Controllers:WaitForChild("Shared")
local BootState = require(Shared:WaitForChild("BootState"))
local BootFailure = require(Shared:WaitForChild("BootFailure"))
BootState.onFail(BootFailure.show)
BootFailure.watchTeleports() -- a rejected teleport is otherwise completely silent on both ends
ModuleLoader.OnProgress(BootState.set)
BootState.startWatchdog()

-- Warm the icon cache from the earliest point in the boot we control, so the garage and the vote
-- don't open on empty tiles. PreloadAsync yields per asset, so never on the boot thread.
--
-- Not from THIS point, though: the boot screen's logo sequence is a per-frame simulation, and a few
-- hundred assets downloading under it is what made the letters stutter on their way in. The player is
-- looking at that screen for all of this, so the cache has nothing to be late for. `BootIntroDone` is
-- stamped by ReplicatedFirst/Loading when the sequence has played (or when there is no sequence to
-- play); the deadline covers a join where that screen never ran at all.
local AssetPreload = require(Shared:WaitForChild("AssetPreload"))
local function afterIntro(warm: () -> ())
	task.spawn(function()
		local deadline = os.clock() + 15
		while Players.LocalPlayer:GetAttribute("BootIntroDone") ~= true and os.clock() < deadline do
			task.wait(0.1)
		end
		warm()
	end)
end
afterIntro(AssetPreload.warm)
-- The kart we will actually race in, warmed while we are still in the lobby: its meshes otherwise
-- only start downloading when the grid spawns it, which is the one moment they cannot be late.
afterIntro(function()
	local DataController = require(script.Parent.Controllers:WaitForChild("DataController"))
	local function warmEquipped()
		local kartId = DataController:Get("EquippedKart")
		if typeof(kartId) ~= "string" or kartId == "" then
			return
		end
		local modelSkins = DataController:Get("EquippedKartModelSkins")
		local modelName = if typeof(modelSkins) == "table" then modelSkins[kartId] else nil
		AssetPreload.warmKart(kartId, if typeof(modelName) == "string" and #modelName > 0 then modelName else nil)
	end
	DataController:OnReady(function()
		warmEquipped()
		DataController:OnChange("EquippedKart", warmEquipped)
		DataController:OnChange("EquippedKartModelSkins", warmEquipped)
	end)
end)
AssetPreload.watchKarts()

phase("ModuleLoader", function()
	ModuleLoader.Start(script.Parent.Controllers)
end)
Log.print(`[ClientInit] boot phases — {phaseSummary()}`)

-- Every controller has now Init'd and Started. That is still not "the screen is dressed": the authored
-- StarterGui copy arrives with the character and can land after this line, so wait for it and let the
-- visibility pass run over it before telling the boot overlay it may go. ReplicatedFirst/LoadingScreen
-- holds on this attribute; without it the overlay lifted on the loader's clock and the player caught the
-- authored screens in their Studio state for a moment.
task.spawn(function()
	if not UI.waitForAuthored(10) then
		warn("[ClientInit] not every authored container landed in time; releasing the boot screen anyway")
	end
	task.wait() -- render the applied visibility before the overlay starts fading off it
	Players.LocalPlayer:SetAttribute("ClientBootReady", true)
end)

-- The last step of the Session funnel (docs/analytics.md): everything before it is observable from
-- the server, but the instant the overlay is actually GONE only exists here. Reported off
-- BootScreenDone rather than off ClientBootReady above, because the two are not the same moment — the
-- overlay still has its fade to play, and the funnel should measure what the player waited through.
local bootClock = os.clock()

-- A BOOT THAT WORKED IS NOT NEWS: these two fire on every client on every join, and as warns they
-- were the whole population of the log rather than the slow tail inside it. Only a boot past the
-- ceiling speaks -- the same threshold HubRemotes holds a match for, so a line here has a server-side
-- twin naming the same player.
local SLOW_BOOT = 25
local function bootLine(fmt: string, ...: any)
	local line = "[Boot] " .. string.format(fmt, ...)
	if os.clock() - bootClock >= SLOW_BOOT then
		warn(line)
	else
		Log.print(line)
	end
end
task.spawn(function()
	local player = Players.LocalPlayer
	while player:GetAttribute("BootScreenDone") ~= true do
		task.wait(0.25) -- polled, not signalled: a set that races the connect would never be seen
	end
	BootState.markReady() -- the player is looking at the game; the boot watchdog has nothing left to catch
	require(Shared:WaitForChild("Telemetry")).step("Session", "ScreenLifted")
	bootLine("boot screen gone after %.1fs", os.clock() - bootClock)
end)

-- ...AND TELL THE SERVER, which has no other way to know: a Player object exists from the moment a
-- teleport lands and a client-set attribute never replicates, so "this client will act on a phase" is
-- a fact only this line carries. MatchHost and Match both hold the map vote on it.
--
-- OFF A DIFFERENT MOMENT WHENEVER THE SCREEN IS HELD FOR A RACE. The boot screen holds until the
-- match's first phase lands (ReplicatedFirst/LoadingScreen) and the host holds that phase until every
-- client reports in -- reporting off BootScreenDone would be the two sides waiting on each other for
-- their full timeouts, which is 25s of loading screen on a first race. ClientBootReady is the fact the
-- server actually needs: the controllers are up, so the phase is received and replayed by the BootGate
-- resync as the screen lifts. Otherwise BootScreenDone stays the stricter signal -- a menu opened under
-- that overlay is unseen.
--
-- BOTH are polled rather than one being picked up front: MatchExpected is stamped when the server
-- decides this join gets a race (TutorialService), which can land either side of this line.
task.spawn(function()
	local player = Players.LocalPlayer
	local attr
	while true do
		if player:GetAttribute("BootScreenDone") == true then
			attr = "BootScreenDone"
			break
		end
		local heldForRace = isMatchServer or player:GetAttribute("MatchExpected") == true
		if heldForRace and player:GetAttribute("ClientBootReady") == true then
			attr = "ClientBootReady"
			break
		end
		task.wait(0.25) -- polled, not signalled: a set that races the connect would never be seen
	end
	bootLine("client ready after %.1fs (%s); telling the server", os.clock() - bootClock, attr)
	-- ReplicatedStorage.Scripts, NOT the `Shared` above -- that one is Controllers.Shared and has no
	-- Network in it, which yields for ever instead of failing.
	pcall(function()
		local Net = require(game:GetService("ReplicatedStorage"):WaitForChild("Scripts"):WaitForChild("Network"))
		Net:FireServer("ClientBootDone")
	end)
end)