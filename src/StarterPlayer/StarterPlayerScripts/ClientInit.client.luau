--@title: ServerInit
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

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local ModuleLoader = require(ReplicatedStorage.ModuleLoader)
local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)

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

-- The race controllers only matter in the configured match place. In the lobby place
-- (MatchmakingConfig not pointed here) they're useless — skip loading any module attributed
-- MatchOnly. Mirrors MatchService:ShouldRunRaceLoop, decided client-side from the replicated
-- private-server properties + place id so no server handshake is needed.
-- Match server = ONLY a reserved instance a party was teleported into. A normal join (public lobby) or
-- any Studio session is the lobby/hub. Mirrors MatchService:ShouldRunRaceLoop.
local reservedMatch = not RunService:IsStudio() and game.PrivateServerId ~= "" and game.PrivateServerOwnerId == 0
local isMatchServer = MatchmakingConfig.IsMatchPlace() and reservedMatch
if not isMatchServer then
	for _, m in script.Parent.Controllers:GetDescendants() do
		if m:IsA("ModuleScript") and m:GetAttribute("MatchOnly") then
			m:SetAttribute("IgnoreLoader", true)
		end
	end
end

-- Centralized UI: StarterGui is organized into Lobby/Training/Match/Spectate/Shared folders;
-- flatten them up to PlayerGui BEFORE the loader runs so every controller's
-- playerGui:WaitForChild("RaceHUD"/"MobileHud"/…) finds its ScreenGui (and ResetOnSpawn re-copies
-- are caught by the watcher UI.init connects). MUST be before ModuleLoader.Start.
local UI = require(script.Parent.Controllers:WaitForChild("Shared"):WaitForChild("UI"))
UI.init()

-- Never-stuck boot: start a top-level watchdog BEFORE the loader. It runs on its own timer thread,
-- so even if the loader's main thread freezes (server-wait, a controller Init yielding forever), it
-- still fires and shows a self-contained Rejoin card naming the stalled phase — instead of a frozen
-- screen. BootFailure/BootState depend on nothing the loader provides. LoadingScreenController calls
-- BootState.markReady() on join to disarm it.
local Shared = script.Parent.Controllers:WaitForChild("Shared")
local BootState = require(Shared:WaitForChild("BootState"))
local BootFailure = require(Shared:WaitForChild("BootFailure"))
BootState.onFail(BootFailure.show)
BootFailure.watchTeleports() -- a rejected teleport is otherwise completely silent on both ends
ModuleLoader.OnProgress(BootState.set)
BootState.startWatchdog()

ModuleLoader.Start(script.Parent.Controllers)