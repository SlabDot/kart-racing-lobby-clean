--!strict
--@title: DiscoPartyService
--[[@description:
	The Disco Party: for N minutes, on every live server, everyone is handed Dance Party, the ability
	is held on the shop shelf whether or not the clock rolled it there, and a disco ball rises out of
	the lobby hole with the music.

	Carried exactly the way AdminForceLoadout and VoltDropService carry theirs -- Broadcast to the
	servers running when it is armed, plus a DataStore record read ONCE at boot so a server that starts
	mid-party catches up. The deadline travels with the record, so a server that misses the stop
	message still expires on its own.

	Two of the three halves are borrowed rather than rebuilt: the ability grant IS AdminForceLoadout's
	timed force (same temp-grant, same restore, same handling of joiners and leavers), and the shelf
	hold is StockShopService.setPin. What lives here is the party itself -- when it runs, and the two
	Workspace attributes the ball on each client hangs off.

	The ball is NOT built here. It is a spinning model with looping music: server-built it would
	replicate every frame to every client for the whole party. DiscoPartyController draws it, from
	these attributes, at whatever part the lobby tags.
]]

local DataStoreService = game:GetService("DataStoreService")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage.Config.DiscoPartyConfig)
local Network = require(ReplicatedStorage.Scripts.Network)

local Import = require(script:FindFirstAncestor("Services").Import)

local DiscoPartyService = {}

export type Party = {
	endsAt: number,
	startedAt: number?,
	by: string?,
}

local party: Party? = nil

local function announce(text: string)
	Network:FireAllClients("AdminAnnounce", nil, text, nil)
end

local function store(): any
	local ok, ds = pcall(function()
		return DataStoreService:GetDataStore(Config.Store)
	end)
	return if ok then ds else nil
end

-- STUDIO NEVER WRITES IT. Broadcast already keeps a Studio publish local (there is nowhere else to
-- send it), but the record is the other half of "global" and it outlives the session: a `/disco` typed
-- to see what it looks like would be picked up by every LIVE server that booted afterwards, for the
-- rest of its window. Testing must not reach production, so in Studio the event is this session only.
local function writeRecord(rec: Party?)
	if RunService:IsStudio() then
		return
	end
	local ds = store()
	if not ds then
		return
	end
	task.spawn(function()
		local ok, err = pcall(function()
			if rec then
				ds:SetAsync(Config.Key, rec)
			else
				ds:RemoveAsync(Config.Key)
			end
		end)
		if not ok then
			warn(`[DiscoPartyService] record not saved: {err} — servers starting from now will miss the party`)
		end
	end)
end

local function sanitize(raw: any): Party?
	if type(raw) ~= "table" or type(raw.endsAt) ~= "number" then
		return nil
	end
	return {
		endsAt = math.floor(raw.endsAt),
		startedAt = if type(raw.startedAt) == "number" then math.floor(raw.startedAt) else nil,
		by = if type(raw.by) == "string" then raw.by else nil,
	}
end

local function setParty(rec: Party?)
	local previous = party
	if rec and previous and previous.endsAt == rec.endsAt then
		return
	end
	party = rec

	-- No remote and no join-time handshake: every client already has Workspace, and a countdown read
	-- off the server's own deadline can't drift out of agreement with it.
	-- Attr LAST: it is the one the client watches, and the deadline and the start stamp have to be
	-- readable by the time that change wakes it.
	workspace:SetAttribute(Config.EndsAttr, if rec then rec.endsAt else nil)
	workspace:SetAttribute(Config.StartAttr, if rec then (rec.startedAt or os.time()) else nil)
	workspace:SetAttribute(Config.Attr, if rec then (rec.by or "Admin") else nil)

	local Stock = Import("StockShopService")
	local Force = Import("AdminForceLoadout")

	if not rec then
		Stock.setPin("disco", nil)
		if previous then
			-- `here`: the stop message has already reached every other server on its own, and a second
			-- fan-out from each of them is the same event called off N times.
			Force.stop(true)
			announce("Disco Party over. Back to your own ability")
		end
		return
	end

	Stock.setPin("disco", Config.Ability)
	-- Armed with the party's EXACT remainder, and quiet: the two must end on the same second, and the
	-- force's own "Admin event over" would otherwise be a second, differently-worded ending.
	local left = math.max(1, rec.endsAt - os.time())
	Force.start(nil, Config.Ability, left / 60, rec.by, true, true)
	local minutes = math.max(1, math.floor(left / 60 + 0.5))
	-- No dash joining two clauses: this lands as a global message row, and docs/notifications.md
	-- rule 3 applies to anything the GAME says to a player.
	announce(string.format("DISCO PARTY%s. Dance Party for everyone, %d min",
		if rec.by then " by " .. rec.by else "", minutes))

	task.spawn(function()
		while party == rec do
			if os.time() >= rec.endsAt then
				setParty(nil)
				return
			end
			task.wait(1)
		end
	end)
end

-- Arm the party on EVERY live server. `here` keeps it to this one: no record, no publish, so no other
-- server and no future one ever hears about it. Returns the party, or nil + why not.
function DiscoPartyService.start(minutes: number?, by: string?, here: boolean?): (Party?, string?)
	local mins = math.clamp(minutes or Config.DefaultMinutes, 1, Config.MaxMinutes)
	local rec: Party = { endsAt = os.time() + math.floor(mins * 60), startedAt = os.time(), by = by }
	if here then
		setParty(rec)
		return rec
	end
	writeRecord(rec)
	-- Dispatches locally before it leaves, so this server arms itself through the same subscriber.
	Import("Broadcast").publish(Config.Topic, rec :: any)
	return rec
end

function DiscoPartyService.stop(here: boolean?): boolean
	local was = party ~= nil
	if here then
		setParty(nil)
		return was
	end
	writeRecord(nil)
	Import("Broadcast").publish(Config.Topic, { stop = true })
	return was
end

-- The running party, or nil. Copied -- callers print it, they don't own it.
function DiscoPartyService.status(): Party?
	return if party then table.clone(party) else nil
end

function DiscoPartyService:Start()
	Import("Broadcast").subscribe(Config.Topic, function(msg)
		if type(msg) ~= "table" then
			return
		end
		if msg.stop then
			setParty(nil)
			return
		end
		local rec = sanitize(msg)
		if rec and os.time() < rec.endsAt then
			setParty(rec)
		end
	end)

	task.spawn(function()
		-- Isolated in both directions: a Studio session must not inherit a LIVE event either, or an
		-- admin testing something unrelated finds their kart swapped by a party running in production.
		if RunService:IsStudio() then
			return
		end
		local ds = store()
		if not ds then
			return
		end
		local ok, raw = pcall(function()
			return ds:GetAsync(Config.Key)
		end)
		local rec = if ok then sanitize(raw) else nil
		if rec and os.time() < rec.endsAt then
			setParty(rec)
		end
	end)
end

return DiscoPartyService
