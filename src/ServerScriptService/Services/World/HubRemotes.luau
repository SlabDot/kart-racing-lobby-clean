--!strict
--@title: HubRemotes
--[[@description:
	Declares the round-phase remotes (RoundPhase + RoundPhaseSyncRequest) on the hub. Lobby/training
	client controllers listen to them (MusicController, KartController's KartHUD) and
	Network.OnClientEvent WaitForChilds the remote, so without these the clients hang forever.
	Nothing fires them on the hub, so those controllers just keep their default lobby state.
	Idempotent: MatchManager:Init creates the same instances on a server running matches.

	RoundPhaseSyncRequest is fired by several clients once BootGate releases; it is ANSWERED by
	MatchManager, which replays the caller's own match phase with the time that is actually left. On
	the hub there is nothing to replay, so the fires here are inert — the remote is declared so they
	don't yield.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local RateLimit = require(ReplicatedStorage.Scripts.RateLimit)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)
local Log = require(ReplicatedStorage.Scripts.Log)
local Import = require(script:FindFirstAncestor("Services").Import)

local HubRemotes = {}

-- WHO IS DRESSED. A client fires ClientBootDone once its controllers will actually act on a phase
-- (ClientInit). In the lobby that is the moment its boot overlay is gone; on a MATCH SERVER it is the
-- moment the controllers are up, because there the overlay is deliberately held until the first phase
-- lands and the two would otherwise wait on each other. The phase a still-covered client receives
-- opens on the BootGate resync as the screen lifts.
--
-- This USED to read RoundPhaseSyncRequest, which every client fires when BootGate releases and
-- therefore looked like the same fact. It is not: MatchViewController and KartHUD both fire that
-- remote unconditionally at controller start, so a client was marked dressed within a second of
-- joining and every wait built on this passed instantly — the bug it exists to prevent.
--
-- Match reads this before opening Selection: a picker, a grid and a set of bots built while the party
-- is still on its loading screen are a picker nobody sees and karts nobody has streamed, which is what
-- a tutorial server does every time (MatchHost begins the moment the Player objects exist).
--
-- Not an attribute — those replicate server → client only, so a client cannot answer that way. Here
-- rather than in MatchService because MatchService is MatchOnly and never starts on a lobby server,
-- and an in-lobby match needs the same answer.
local dressed: { [number]: boolean } = {}
local joinedAt: { [number]: number } = {}

-- HOW LONG ONE CLIENT'S BOOT SCREEN MAY HOLD A MATCH, counted from THAT player's join rather than
-- from the moment a caller starts waiting. A reserved server asks the same question three times in a
-- row — MatchHost's arrival hold, then Match before the ballot and again before Selection — and a
-- fresh ceiling per hold stacked them, so one slow phone in a 1v1 kept both players standing in the
-- lobby for the sum of all three.
HubRemotes.DressCeiling = 25

function HubRemotes.dressedCount(): number
	local n = 0
	for _ in dressed do
		n += 1
	end
	return n
end

function HubRemotes.clientReady(player: Player): boolean
	return dressed[player.UserId] == true
end

-- Still worth holding a match for: not dressed, and not yet past their own ceiling.
function HubRemotes.awaitingDress(player: Player): boolean
	if dressed[player.UserId] then
		return false
	end
	local joined = joinedAt[player.UserId]
	if not joined then
		joined = os.clock()
		joinedAt[player.UserId] = joined
	end
	return os.clock() - joined < HubRemotes.DressCeiling
end

-- THE ONLY JOIN THAT IS WORTH A LINE: one whose boot screen never cleared. Every wait in the round
-- loop hangs off ClientBootDone, and a client that never sends it is a player standing in a lobby
-- they cannot see — invisible from the server otherwise, since nothing errors.
local function watchBoot(player: Player)
	joinedAt[player.UserId] = os.clock()
	task.delay(HubRemotes.DressCeiling, function()
		if player.Parent and not dressed[player.UserId] then
			warn(string.format("[HubRemotes] %s has not finished booting after %ds — their boot screen"
				.. " never cleared (no ClientBootDone)", player.Name, HubRemotes.DressCeiling))
		end
	end)
end

function HubRemotes:Init()
	Network.getRemoteEvent("RoundPhase")
	Network.getRemoteEvent("RoundPhaseSyncRequest")
	-- Declared on EVERY server, hub included: ClientInit fires it from every client at boot, and a
	-- remote that only a match server owned would park all the others in WaitForChild for ever.
	Network.getRemoteEvent("ClientBootDone")
	-- Same reason for the loading gate's pair: MatchViewController fires MapLoaded from clients that
	-- may never be in a match here. MatchLoadProgress currently has no client listener at all — the
	-- round overlay that read it went with StarterGui.LoadingScreen — but Match still fires it.
	Network.getRemoteEvent("MapLoaded")
	Network.getRemoteEvent("MatchLoadProgress")
	-- MatchLaunch's teleport status (TeleportScreen raises the loading screen on it). Declared here
	-- because MatchLaunch is not a lifecycle module and only fires it on a server that teleports —
	-- every other client would sit in OnClientEvent's WaitForChild forever.
	Network.getRemoteEvent("MatchLaunchStatus")
	-- The HUB button (LobbyHUD.Hub), shown only on a reserved server. Declared everywhere for the same
	-- reason as the rest: a remote that exists nowhere hangs the client resolving it.
	Network.getRemoteEvent("HubReturnRequest")
end

function HubRemotes:Start()
	-- THE WAY OFF A RESERVED SERVER. Its party keeps it as their lobby once the match is over
	-- (MatchHost), so nothing else would ever move them back to a public instance of this place. The
	-- refusals are silent on purpose: the button is hidden in every one of these cases, so a fire that
	-- reaches them is a client saying something nobody asked it to.
	local returnLimit = RateLimit.New(1)
	Network.OnServerEvent("HubReturnRequest"):Connect(function(player: Player)
		if not returnLimit:CheckRate(player) then
			return
		end
		-- A private server is reserved too, and just as far from the ladder and the queues: the ranked
		-- pad offers the trip home from both (RankedDisplay).
		if not (MatchmakingConfig.IsMatchServer() or MatchmakingConfig.IsPrivateServer()) then
			return -- a hub IS the place this would send them to
		end
		if Import("MatchService"):HostedMatchPending() then
			return -- the party is still landing for the match they were teleported here for
		end
		if MatchLayer.isMatch(player:GetAttribute("MatchId") :: string?) then
			return -- mid-race the way out is the win screen's Leave, which releases them first
		end
		Log.printf("[HubRemotes] %s asked for a public lobby — sending them home", player.Name)
		Import("MatchHost").sendHome({ player })
	end)

	Network.OnServerEvent("ClientBootDone"):Connect(function(player: Player)
		if dressed[player.UserId] then
			return
		end
		dressed[player.UserId] = true
		local joined = joinedAt[player.UserId]
		local took = if joined then os.clock() - joined else 0
		-- A boot that outran its own ceiling already held a match; warn so the late arrival names
		-- itself next to the watchdog line that flagged it. Every other boot is routine.
		local line = string.format("[HubRemotes] %s is DRESSED (boot screen gone after %.1fs) — %d of %d player(s) ready",
			player.Name, took, HubRemotes.dressedCount(), #Players:GetPlayers())
		if took >= HubRemotes.DressCeiling then
			warn(line)
		else
			Log.print(line)
		end
	end)
	for _, p in Players:GetPlayers() do
		watchBoot(p)
	end
	Players.PlayerAdded:Connect(watchBoot)
	Players.PlayerRemoving:Connect(function(player: Player)
		dressed[player.UserId] = nil
		joinedAt[player.UserId] = nil
	end)
end

return HubRemotes
