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

local HubRemotes = {}

-- WHO IS DRESSED. A client fires RoundPhaseSyncRequest when BootGate releases — that is, once the boot
-- screen is gone and its controllers will actually act on a phase. It is the only thing a booting
-- client says to this server, and it says it at exactly the moment worth knowing about.
--
-- Match reads this before opening Selection: a picker, a grid and a set of bots built while the party
-- is still on its loading screen are a picker nobody sees and karts nobody has streamed, which is what
-- a tutorial server does every time (MatchHost begins the moment the Player objects exist).
--
-- Not an attribute — those replicate server → client only, so a client cannot answer that way. Here
-- rather than in MatchService because MatchService is MatchOnly and never starts on a lobby server,
-- and an in-lobby match needs the same answer.
local dressed: { [number]: boolean } = {}

function HubRemotes.clientReady(player: Player): boolean
	return dressed[player.UserId] == true
end

function HubRemotes:Init()
	Network.getRemoteEvent("RoundPhase")
	Network.getRemoteEvent("RoundPhaseSyncRequest")
	-- Same reason for the loading gate's pair: MatchViewController fires MapLoaded from clients that
	-- may never be in a match here. MatchLoadProgress currently has no client listener at all — the
	-- round overlay that read it went with StarterGui.LoadingScreen — but Match still fires it.
	Network.getRemoteEvent("MapLoaded")
	Network.getRemoteEvent("MatchLoadProgress")
	-- MatchLaunch's teleport status (TeleportScreen raises the loading screen on it). Declared here
	-- because MatchLaunch is not a lifecycle module and only fires it on a server that teleports —
	-- every other client would sit in OnClientEvent's WaitForChild forever.
	Network.getRemoteEvent("MatchLaunchStatus")
end

function HubRemotes:Start()
	-- A second listener on a remote MatchManager also answers: that one replays the phase, this one
	-- only notes that the caller is up. Neither cares about the other.
	Network.OnServerEvent("RoundPhaseSyncRequest"):Connect(function(player: Player)
		dressed[player.UserId] = true
	end)
	Players.PlayerRemoving:Connect(function(player: Player)
		dressed[player.UserId] = nil
	end)
end

return HubRemotes
