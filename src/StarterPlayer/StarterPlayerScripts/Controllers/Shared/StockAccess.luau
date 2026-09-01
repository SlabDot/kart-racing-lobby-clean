--!nonstrict
--@title: StockAccess
--[[@description:
	The abilities on this player's current stock shelf, which they may EQUIP AND CAST without owning
	them until the shelf resets (StockShopService enforces the same rule server-side). Cached here
	because two pickers need it -- the match Selection phase and the training switcher -- and neither
	should invoke the shelf remote of its own accord.

	StockShopController owns the shop panel and its own copy; this is the loan half, kept apart so a
	picker never has to require a shop panel to know what it may offer.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Network = require(ReplicatedStorage.Scripts.Network)

local StockAccess = {}

local ids: { string } = {}
local resetsAt = 0
local skew = 0
local listeners: { () -> () } = {}
local started = false

local function fire()
	for _, fn in listeners do
		task.spawn(fn)
	end
end

local function absorb(payload: any)
	if type(payload) ~= "table" or type(payload.offers) ~= "table" then
		return
	end
	local next_: { string } = {}
	for _, offer in payload.offers do
		if type(offer) == "table" and type(offer.abilityId) == "string" then
			table.insert(next_, offer.abilityId)
		end
	end
	ids = next_
	resetsAt = tonumber(payload.resetsAt) or 0
	skew = workspace:GetServerTimeNow() - os.time()
	fire()
end

-- Idempotent, and lazy: the first picker to ask starts the subscription. The RF is invoked off the
-- caller's thread, so a picker binding during boot is never parked on the round trip.
function StockAccess.start()
	if started then
		return
	end
	started = true
	skew = workspace:GetServerTimeNow() - os.time()
	Network.onClient("StockShelfUpdate", absorb)
	task.spawn(function()
		local ok, payload = Network.invoke("StockShelf")
		if ok then
			absorb(payload)
		end
	end)
end

function StockAccess.ids(): { string }
	StockAccess.start()
	return ids
end

function StockAccess.has(abilityId: string?): boolean
	StockAccess.start()
	return abilityId ~= nil and table.find(ids, abilityId) ~= nil
end

-- THE CLOCK EVERY LOAN COUNTDOWN READS. `resetsAt` is stamped off the SERVER's clock, and a device
-- clock a minute slow would show a minute of loan that is already spent -- the shelf turning over
-- while the card still reads 01:00. So the skew is measured against GetServerTimeNow when a shelf
-- LANDS and added to os.time() after that: the call is a service call and these clocks repaint every
-- second, while two Unix clocks drift by seconds a day, not inside one ten-minute cycle.
function StockAccess.now(): number
	StockAccess.start()
	return os.time() + skew
end

-- The server-clock instant this shelf ends. Zero before the first shelf lands.
function StockAccess.resetsAt(): number
	StockAccess.start()
	return resetsAt
end

function StockAccess.secondsLeft(): number
	return math.max(0, StockAccess.resetsAt() - StockAccess.now())
end

function StockAccess.onChange(fn: () -> ())
	StockAccess.start()
	table.insert(listeners, fn)
end

return StockAccess
