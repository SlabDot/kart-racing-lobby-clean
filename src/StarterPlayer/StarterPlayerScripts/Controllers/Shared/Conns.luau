--!strict
--@title: Conns
--[[@description:
	Client-side connection ownership: hold the connections made to signals ON a Player or ON a world
	instance, and drop them when that thing goes away. The client half of ServerScriptService's
	PlayerConns.

	Why this has to exist: `kart:GetAttributeChangedSignal(X):Connect(function() ... kart ... end)`
	builds a ring the engine roots -- the connection lives on the instance, the closure it holds
	captures the instance, and a live connection is a GC root. The instance and every upvalue those
	closures captured with it (typically an array of its parts) survive for the session, which is
	what the instance-census retention paths keep pointing at.

	Track EVERY connection made to a signal owned by a Player or a transient world instance:

		Conns.player(p, p:GetAttributeChangedSignal(ATTR):Connect(read))
		Conns.instance(kart, kart:GetAttributeChangedSignal(ATTR):Connect(apply))

	Both return the connection, so they wrap an existing call in place. Connections to a signal that
	is NOT owned by the key (Heartbeat, a remote, a service signal) do not belong here.

	`onRelease` hangs non-connection teardown off the same event -- clearing a cache keyed by the
	instance, destroying clones built for it.

	Pure helper: no Init/Start. ]]

local Players = game:GetService("Players")

local Conns = {}

type Bag = {
	conns: { RBXScriptConnection },
	fns: { () -> () },
	armed: RBXScriptConnection?,
}

local bags: { [Instance]: Bag } = {}

function Conns.release(key: Instance)
	local bag = bags[key]
	if not bag then
		return
	end
	bags[key] = nil
	if bag.armed then
		(bag.armed :: RBXScriptConnection):Disconnect()
	end
	for _, conn in bag.conns do
		conn:Disconnect()
	end
	for _, fn in bag.fns do
		task.spawn(fn)
	end
	table.clear(bag.conns)
	table.clear(bag.fns)
end

local function bagFor(key: Instance, arm: boolean): Bag
	local existing = bags[key]
	if existing then
		return existing
	end
	local bag: Bag = { conns = {}, fns = {} }
	bags[key] = bag
	if arm then
		-- A server-side Destroy and a stream-out both arrive here as Parent = nil, and neither fires
		-- Destroying reliably on this client. Deferred because a reparent passes through nil too.
		bag.armed = key.AncestryChanged:Connect(function(_, parent)
			if parent then
				return
			end
			task.defer(function()
				if not key:IsDescendantOf(game) then
					Conns.release(key)
				end
			end)
		end)
	end
	return bag
end

function Conns.instance(inst: Instance, conn: RBXScriptConnection): RBXScriptConnection
	table.insert(bagFor(inst, true).conns, conn)
	return conn
end

-- PlayerRemoving covers the whole player set, so no per-player ancestry watch is armed.
function Conns.player(player: Player, conn: RBXScriptConnection): RBXScriptConnection
	table.insert(bagFor(player, false).conns, conn)
	return conn
end

function Conns.onRelease(key: Instance, fn: () -> ())
	table.insert(bagFor(key, not key:IsA("Player")).fns, fn)
end

-- Bags and tracked connections, for _FrameProbe. A bag count that only ever climbs means a key that
-- is never released -- neither destroyed nor a leaving player.
function Conns.census(): (number, number)
	local keys, conns = 0, 0
	for _, bag in bags do
		keys += 1
		conns += #bag.conns
	end
	return keys, conns
end

-- Connected at require rather than from a Start(), so a controller that imports this can never be
-- the one that forgot to arm the teardown.
Players.PlayerRemoving:Connect(Conns.release)

return Conns
