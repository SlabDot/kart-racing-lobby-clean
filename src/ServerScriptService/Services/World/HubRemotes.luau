--!strict
--@title: HubRemotes
--[[@description:
	Declares the round-phase remotes (RoundPhase + RoundPhaseSyncRequest) on the hub. They're
	normally created by RoundService, which is MatchOnly and skipped here — but lobby/training
	client controllers still listen to them (MusicController, KartController's KartHUD), and
	Network.OnClientEvent WaitForChilds the remote, so without these the clients hang forever.
	Nothing fires them on the hub, so those controllers just keep their default lobby state.
	Idempotent on a match server: RoundService's getRemoteEvent returns these same instances.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)

local HubRemotes = {}

function HubRemotes:Init()
	Network.getRemoteEvent("RoundPhase")
	Network.getRemoteEvent("RoundPhaseSyncRequest")
end

return HubRemotes
