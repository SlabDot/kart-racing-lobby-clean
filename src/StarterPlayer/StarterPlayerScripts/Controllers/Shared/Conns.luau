--!strict
--@title: Conns
--@description: Holds connections made to a player or a world object and disconnects them when it goes
-- away. Otherwise the connection keeps the object in memory for the rest of the session.

local Players = game:GetService("Players")

type Bag = {
	conns: { RBXScriptConnection },
	onRelease: { () -> () },
	watch: RBXScriptConnection?,
}

local bags: { [Instance]: Bag } = {}

local Conns = {}

function Conns.release(key: Instance)
	local bag = bags[key]
	if not bag then
		return
	end
	bags[key] = nil

	local watch = bag.watch
	if watch then
		watch:Disconnect()
	end
	for _, conn in bag.conns do
		conn:Disconnect()
	end
	for _, fn in bag.onRelease do
		task.spawn(fn)
	end
end

local function watchRemoval(key: Instance): RBXScriptConnection
	-- Destroyed and streamed-out objects both just lose their parent. Wait a moment, since a move does too.
	return key.AncestryChanged:Connect(function(_, parent)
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

local function bagFor(key: Instance): Bag
	local bag = bags[key]
	if not bag then
		bag = {
			conns = {},
			onRelease = {},
			watch = if key:IsA("Player") then nil else watchRemoval(key),
		}
		bags[key] = bag
	end
	return bag
end

function Conns.instance(inst: Instance, conn: RBXScriptConnection): RBXScriptConnection
	table.insert(bagFor(inst).conns, conn)
	return conn
end

function Conns.player(player: Player, conn: RBXScriptConnection): RBXScriptConnection
	table.insert(bagFor(player).conns, conn)
	return conn
end

function Conns.onRelease(key: Instance, fn: () -> ())
	table.insert(bagFor(key).onRelease, fn)
end

function Conns.census(): (number, number)
	local keys, conns = 0, 0
	for _, bag in bags do
		keys += 1
		conns += #bag.conns
	end
	return keys, conns
end

Players.PlayerRemoving:Connect(Conns.release)

return Conns
