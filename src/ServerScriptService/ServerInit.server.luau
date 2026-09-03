--@title: ServerInit
--@author: wharkk
--@date: 04/22/26
--[[@description:
    Server entry point. Hands ServerScriptService.Services to the
    ModuleLoader which requires every child, calls :Init() on each,
    then :Start() on each (two sequential phases).

    Add new services by dropping a ModuleScript under
    ServerScriptService.Services, add :Init()/:Start() 
    and you're good to go!
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local RunService = game:GetService("RunService")
local StarterGui = game:GetService("StarterGui")

local ModuleLoader = require(ReplicatedStorage.ModuleLoader)
local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)
local Log = require(ReplicatedStorage.Scripts.Log)

-- The server half of the same marker ClientInit prints; see there for why it exists. Keep the two
-- strings equal — a session where they disagree is one where only one side got the sync.
local BUILD = "2026-08-11 tutorial-arrival-9"
Log.print(`[ServerInit] build {BUILD} | place={game.PlaceId} reserved={game.PrivateServerId ~= ""}`)

-- The map/match services only matter on a reserved match server in the configured match place. The
-- lobby place (MatchmakingConfig not pointed here) skips Init/Start for anything attributed
-- MatchOnly — they stay require()-able (so LobbyQueueService:MatchService and Match:MapService still
-- work), they just never run a lifecycle here. Mirrors MatchService:ShouldRunRaceLoop.
-- A match server is ONLY a reserved instance the lobby queue teleported a party into (PrivateServerId
-- set, no owner). A NORMAL join — the public lobby OR any Studio session — is the lobby/hub and is never
-- auto-placed into a match; matches are tested in-lobby via /matchmaking, and the reserved-server flow
-- only runs on a published live place (Studio can't ReserveServer).
local reservedMatch = not RunService:IsStudio() and game.PrivateServerId ~= "" and game.PrivateServerOwnerId == 0
-- One question, one answer: IsMatchServer is the same test, plus the Studio Kart_ForceMatchServer
-- pretence. Asking it here is what makes that flag reach the MatchOnly gate — without it the flag
-- would flip every reader EXCEPT the one that decides which services exist.
local isMatchServer = MatchmakingConfig.IsMatchServer()
if workspace:GetAttribute("Kart_ForceHub") == true then
	warn("[ServerRole] Kart_ForceHub is SET — this server is a hub whatever it looks like. Clear it"
		.. " before publishing, or a real reserved match server will refuse to run its match.")
end
print(string.format(
	"[ServerRole] %s | IsStudio=%s IsStudioSession=%s PrivateServerId=%s owner=%d JobId=%s PlaceVersion=%d"
		.. " -> IsMatchServer=%s. A match server sends everyone home when it is done; a hub never teleports.",
	if isMatchServer then "MATCH SERVER" else "HUB (lobby)",
	tostring(RunService:IsStudio()), tostring(MatchmakingConfig.IsStudioSession()),
	if game.PrivateServerId == "" then "<empty>" else "<set>", game.PrivateServerOwnerId,
	if game.JobId == "" then "<empty>" else "<set>", game.PlaceVersion,
	tostring(isMatchServer)))
-- A reserved server we DIDN'T recognise as the match place is a PlaceId misconfiguration: a party was
-- teleported here, every MatchOnly service is about to be skipped, and the round loop will never
-- start. Without this the players just arrive in an empty world and nothing is logged on either end.
if reservedMatch and not isMatchServer then
	warn(string.format("[ServerInit] reserved server on place %d, but MatchmakingConfig.MatchPlaceId is %s — the round loop will NOT run here. Point MatchPlaceId at this place.",
		game.PlaceId, tostring(MatchmakingConfig.MatchPlaceId)))
end
-- SAID OUT LOUD FOR THE CLIENT. `PrivateServerId` reads empty on a client, so no client can work out
-- for itself that it landed on a race server — and the boot loading screen has to know: it is the
-- difference between lifting on schedule and holding to warm the track it is about to race
-- (ReplicatedFirst/LoadingScreen). Workspace because it must be readable before a single remote or
-- module has replicated. Stamped from the value above so the two can never disagree.
--
-- `Kart_ForceTutorialPlace` (Workspace, dev) makes a Studio session behave like the far side of the
-- tutorial teleport, which is the only way to walk through what a first-timer arrives into: Studio can
-- never be reserved, so the real thing cannot be joined from here. TutorialService reads the same
-- attribute and runs the first race on join. Same Kart_* dev-attribute convention as the sim flags.
local forcedTutorial = workspace:GetAttribute("Kart_ForceTutorialPlace") == true
if forcedTutorial then
	warn("[ServerInit] Kart_ForceTutorialPlace is set — this session is pretending to be the tutorial"
		.. " place: the boot screen holds + warms the track, and the first race starts on join."
		.. " Clear the attribute (or /tutorialplace off) to boot as an ordinary lobby.")
end
workspace:SetAttribute("RaceServer", (isMatchServer or forcedTutorial) or nil)

-- Said out loud for the client for the same reason RaceServer is: ClientInit strips its own half of
-- TutorialSkip, and under Kart_ForceTutorialPlace the PlaceId alone would not tell it.
local isTutorialPlace = MatchmakingConfig.IsTutorialPlace() or forcedTutorial
workspace:SetAttribute("TutorialPlace", isTutorialPlace or nil)

-- Said out loud for the client too: `PrivateServerOwnerId` reads 0 there, so no client can tell an
-- owner's server from a public one -- and the free cam (Shift+P) is only offered here.
workspace:SetAttribute("PrivateServer", MatchmakingConfig.IsPrivateServer() or nil)

-- NOT `not isMatchServer`: a hub hosts every match that does not travel, and ranked does not travel
-- today. Stripped, MapService:Init never ran, workspace.CurrentMap never existed, and an in-lobby match
-- opened on the bare road with the karts already on it -- the static arena renders either way.
if not isMatchServer and not MatchmakingConfig.RunsLocalMatches() then
	for _, m in ServerScriptService.Services:GetDescendants() do
		if m:IsA("ModuleScript") and m:GetAttribute("MatchOnly") then
			m:SetAttribute("IgnoreLoader", true)
		end
	end
end

-- THE SCREENS COME OUT OF THEIR FOLDERS HERE, ON THE SERVER, and it is not tidying. StarterGui is
-- copied into PlayerGui on every character spawn, and the engine decides what to re-copy per TOP-LEVEL
-- child: a ScreenGui answers with ResetOnSpawn, a FOLDER has no such property and is always replaced --
-- taking every screen inside it down with it, whatever each one's own flag says. Every authored screen
-- in here is already ResetOnSpawn = false and all seventeen were still destroyed and re-copied on a
-- reload, which is a HUD scattered across the screen with every controller holding orphans. Setting the
-- flag harder cannot fix that; being a top-level child is the only thing the engine asks about.
--
-- Before the first player joins, so what the engine ever copies is the screens themselves. The folders
-- stay for the Explorer, and the client's UI.hoist already handles a screen arriving either way.
local function flattenStarterGui(node: Instance)
	for _, child in node:GetChildren() do
		if child:IsA("Folder") then
			flattenStarterGui(child)
		elseif child:IsA("LayerCollector") and node ~= StarterGui then
			child.Parent = StarterGui
		end
	end
end
flattenStarterGui(StarterGui)

-- A tutorial server has no lobby to bind to: every shelf, pad, NPC and training prop is absent, so
-- the services that drive them are skipped rather than left to search an empty Workspace.
if isTutorialPlace then
	local skip = MatchmakingConfig.tutorialSkipSet("Services")
	for _, m in ServerScriptService.Services:GetDescendants() do
		if m:IsA("ModuleScript") and skip[m.Name] then
			m:SetAttribute("IgnoreLoader", true)
		end
	end
end

ModuleLoader.Start(ServerScriptService.Services)