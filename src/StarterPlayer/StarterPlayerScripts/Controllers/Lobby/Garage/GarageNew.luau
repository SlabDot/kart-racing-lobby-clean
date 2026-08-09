--!nonstrict
--@title: GarageNew
--[[@description:
	Which garage items still wear a "new" dot. Owned minus seen (Scripts.CosmeticNew), read off the
	profile so a spray from a crate keeps its dot across a rejoin until it is actually clicked.

	Marking is OPTIMISTIC: the dot goes out on the click and the remote follows. The profile round-trip
	is a good 100ms and a badge that lingers through it reads as the click having missed. Pure helper,
	no Init/Start.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Controllers = script:FindFirstAncestor("Controllers")
local Data = require(Controllers:WaitForChild("DataController"))
local Network = require(ReplicatedStorage.Scripts.Network)
local CosmeticNew = require(ReplicatedStorage.Scripts.CosmeticNew)

local GarageNew = {}

-- Cleared the moment a fresh SeenCosmetics lands, so the server's answer takes over from the guess
-- rather than being shadowed by it forever.
local marked: { [string]: boolean } = {}
local listeners: { () -> () } = {}
-- Entries clicked but not yet sent. Batched by frame: opening a rail can mark a dozen tiles at once,
-- and one remote per tile is a dozen round trips for a single glance.
local queued: { [string]: boolean } = {}
local flushing = false

local function fire()
	for _, fn in listeners do
		task.spawn(fn)
	end
end

-- Anything that changes the answer: a grant landing (owned grew) or the server confirming a read.
function GarageNew.onChanged(fn: () -> ()): () -> ()
	table.insert(listeners, fn)
	return function()
		local i = table.find(listeners, fn)
		if i then
			table.remove(listeners, i)
		end
	end
end

local bound = false
local function bind()
	if bound then
		return
	end
	bound = true
	-- OnChange ERRORS before the replica lands, and the garage builds its rail from
	-- KartShowcaseController:Init — which is well before that. Subscribing straight from here threw
	-- inside GarageHud.build and took the whole controller's Init with it. OnReady fires immediately
	-- when data is already there, so this costs nothing once the session is up.
	Data:OnReady(function()
		Data:OnChange(CosmeticNew.SEEN_KEY, function()
			marked = {}
			fire()
		end)
		for _, key in CosmeticNew.KEYS do
			Data:OnChange(key, fire)
		end
		-- The rail was built against "nothing is new" (see isNew's not-ready guard). Now that the real
		-- answer exists, repaint — this is what puts the dots on after a join.
		fire()
	end)
end

local function seenSet(): { [string]: boolean }
	local out: { [string]: boolean } = {}
	local list = Data:Get(CosmeticNew.SEEN_KEY)
	if type(list) == "table" then
		for _, entry in list do
			if type(entry) == "string" then
				out[entry] = true
			end
		end
	end
	return out
end

-- Unseeded profiles answer NOTHING is new rather than everything. The server backfills on join, and
-- for the beat before that lands, a garage lit up end to end is a worse lie than an empty one.
function GarageNew.isNew(key: string, id: string?): boolean
	bind()
	if not id or id == "" then
		return false
	end
	-- Asked during Init, before the profile exists. Nothing is new until we can actually tell; the
	-- OnReady repaint above is what fills the dots in a moment later.
	if not Data:IsReady() or Data:Get(CosmeticNew.SEEDED_KEY) ~= true then
		return false
	end
	local entry = CosmeticNew.entry(key, id)
	if marked[entry] then
		return false
	end
	local owned = CosmeticNew.ownedEntries(function(k)
		return Data:Get(k)
	end)
	return owned[entry] == true and not seenSet()[entry]
end

local function flush()
	flushing = false
	local batch: { string } = {}
	for entry in queued do
		table.insert(batch, entry)
	end
	table.clear(queued)
	if #batch > 0 then
		Network:FireServer(CosmeticNew.REMOTE, batch)
	end
end

function GarageNew.markSeen(key: string, id: string?)
	bind()
	if not id or id == "" then
		return
	end
	local entry = CosmeticNew.entry(key, id)
	if marked[entry] then
		return
	end
	marked[entry] = true
	queued[entry] = true
	if not flushing then
		flushing = true
		task.defer(flush)
	end
	fire()
end

return GarageNew
