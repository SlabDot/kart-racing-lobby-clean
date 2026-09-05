--!nonstrict
--@title: LimitedStock
--[[@description:
	How many copies of a limited item are left, as the server last said (Economy/LimitedStockService).
	Cached here because the garage card and the shop card both ask, and neither should invoke the
	remote of its own accord.

	Advisory only: the count moves on other servers between pushes, so the server refuses the last
	copy itself. This is what stops a player being offered one that is already gone.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Network = require(ReplicatedStorage.Scripts.Network)

local LimitedStock = {}

local left: { [string]: number } = {}
local listeners: { () -> () } = {}
local started = false

local function absorb(payload: any)
	if type(payload) ~= "table" then
		return
	end
	left = payload
	for _, fn in listeners do
		task.spawn(fn)
	end
end

-- Idempotent, and lazy: the first card to ask starts the subscription. The RF is invoked off the
-- caller's thread, so a panel binding during boot is never parked on the round trip.
function LimitedStock.start()
	if started then
		return
	end
	started = true
	Network.onClient("LimitedStockUpdate", absorb)
	task.spawn(function()
		local ok, payload = Network.invoke("LimitedStock")
		if ok then
			absorb(payload)
		end
	end)
end

-- Copies left, or nil for anything without a cap -- which is everything but a handful of ids, so a
-- caller that gets nil has nothing to draw.
function LimitedStock.remaining(id: string?): number?
	if not id then
		return nil
	end
	LimitedStock.start()
	return left[id]
end

function LimitedStock.isLimited(id: string?): boolean
	return LimitedStock.remaining(id) ~= nil
end

function LimitedStock.isSoldOut(id: string?): boolean
	local n = LimitedStock.remaining(id)
	return n ~= nil and n <= 0
end

function LimitedStock.onChange(fn: () -> ())
	table.insert(listeners, fn)
	LimitedStock.start()
end

return LimitedStock
