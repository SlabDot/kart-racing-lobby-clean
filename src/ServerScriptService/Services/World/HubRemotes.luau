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

-- WHO IS DRESSED. A client fires ClientBootDone once its boot overlay is gone (ClientInit, off the
-- same BootScreenDone the Session funnel measures) — the moment its controllers will actually act
-- on a phase.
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
-- Only so the log can say how long a client took; nothing branches on it.
local joinedAt: { [number]: number } = {}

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
end

function HubRemotes:Start()
	Network.OnServerEvent("ClientBootDone"):Connect(function(player: Player)
		if dressed[player.UserId] then
			return
		end
		dressed[player.UserId] = true
		-- warn, not Log: every wait in the round loop hangs off this fact, and the only place it
		-- ever goes wrong is a live match server nobody can attach a Studio session to.
		local joined = joinedAt[player.UserId]
		warn(string.format("[HubRemotes] %s is DRESSED (boot screen gone%s) — %d of %d player(s) ready",
			player.Name,
			if joined then string.format(" after %.1fs", os.clock() - joined) else "",
			HubRemotes.dressedCount(), #Players:GetPlayers()))
	end)
	for _, p in Players:GetPlayers() do
		joinedAt[p.UserId] = os.clock()
	end
	Players.PlayerAdded:Connect(function(player: Player)
		joinedAt[player.UserId] = os.clock()
		warn(string.format("[HubRemotes] %s joined — waiting on their boot screen", player.Name))
	end)
	Players.PlayerRemoving:Connect(function(player: Player)
		dressed[player.UserId] = nil
		joinedAt[player.UserId] = nil
	end)
end

return HubRemotes
