--@title: PlayerConns
--[[@description:
	Holds the connections a service makes to signals ON a Player, and drops them when that player
	leaves.

	Why this has to exist: `player.CharacterAdded:Connect(function() ... player ... end)` builds a
	cycle the engine roots. The connection lives on the Player, the closure it holds captures the
	Player, and the engine's reference to a live connection is a GC root — so the whole ring survives
	the player leaving and the Player instance is never collected. It reads as a tiny leak (a Player is
	~3 instances) but it pins every upvalue those closures captured with it, and it grows for the life
	of the server.

	Track EVERY connection made to a player-owned signal:

		PlayerConns.track(player, player.CharacterAdded:Connect(onSpawn))

	track returns the connection, so it wraps an existing call in place. Connections to a signal that
	is NOT on the player (Heartbeat, a remote, a service signal) do not belong here — those outlive the
	player by design and each owner disconnects its own.

	Pure helper: no Init/Start. ]]

local Players = game:GetService("Players")

local PlayerConns = {}

local byPlayer: { [Player]: { RBXScriptConnection } } = {}

function PlayerConns.track(player: Player, conn: RBXScriptConnection): RBXScriptConnection
	local list = byPlayer[player]
	if not list then
		list = {}
		byPlayer[player] = list
	end
	table.insert(list, conn)
	return conn
end

-- Connected at require rather than from a Start(), so a service that imports this can never be the one
-- that forgot to arm the teardown.
Players.PlayerRemoving:Connect(function(player)
	local list = byPlayer[player]
	byPlayer[player] = nil
	if not list then
		return
	end
	for _, conn in list do
		conn:Disconnect()
	end
end)

return PlayerConns
