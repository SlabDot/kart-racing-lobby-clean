--!strict
--@title: HubRemotes
--[[@description:
	Declares the round-phase remotes (RoundPhase + RoundPhaseSyncRequest) on the hub. Lobby/training
	client controllers listen to them (MusicController, KartController's KartHUD) and
	Network.OnClientEvent WaitForChilds the remote, so without these the clients hang forever.
	Nothing fires them on the hub, so those controllers just keep their default lobby state.
	Idempotent: MatchManager:Init creates the same instances on a server running matches.

	RoundPhaseSyncRequest is fired by several clients and answered by NOBODY — the handler went with
	the match-place round loop. Declared so those fires don't yield; a late-join phase resync for the
	arena matches has yet to be written.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)

local HubRemotes = {}

function HubRemotes:Init()
	Network.getRemoteEvent("RoundPhase")
	Network.getRemoteEvent("RoundPhaseSyncRequest")
	-- Same reason for the loading gate's pair: LoadingScreenController connects MatchLoadProgress and
	-- MatchViewController fires MapLoaded, both from clients that may never be in a match here.
	Network.getRemoteEvent("MapLoaded")
	Network.getRemoteEvent("MatchLoadProgress")
end

return HubRemotes
