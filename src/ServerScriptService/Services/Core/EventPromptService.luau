--!strict
--@title: EventPromptService
--[[@description:
	Remembers which events a player has already been asked to RSVP to, so the ceilings in
	Config/EventPromptConfig survive a rejoin. The client owns the timing; this only records the ask.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local EventPromptConfig = require(ReplicatedStorage.Config.EventPromptConfig)
local Log = require(ReplicatedStorage.Scripts.Log)
local Network = require(ReplicatedStorage.Scripts.Network)
local RateLimit = require(ReplicatedStorage.Scripts.RateLimit)
local Import = require(script:FindFirstAncestor("Services").Import)

local EventPromptService = {}

local MAX_ID = 64
local askLimit = RateLimit.New(2)

-- Oldest first: the cap must drop the events nobody has been asked about in months.
local function prune(records: { [string]: any })
	local ids: { string } = {}
	for id in records do
		table.insert(ids, id)
	end
	if #ids <= EventPromptConfig.MaxRecords then
		return
	end
	table.sort(ids, function(a, b)
		return (tonumber(records[a].at) or 0) < (tonumber(records[b].at) or 0)
	end)
	for i = 1, #ids - EventPromptConfig.MaxRecords do
		records[ids[i]] = nil
	end
end

local function record(player: Player, eventId: any)
	if type(eventId) ~= "string" or eventId == "" or #eventId > MAX_ID then
		return
	end
	local DataService = Import("DataService")
	if not DataService:GetProfile(player) then
		return
	end
	local asks = 0
	-- The race count is stamped HERE rather than sent up: it is what the next ask is paced off, and
	-- the client has no business naming it.
	local races = tonumber(DataService:Get(player, "Races")) or 0
	DataService:Update(player, EventPromptConfig.ProfileField, function(old)
		local out = if type(old) == "table" then table.clone(old) else {}
		local row = out[eventId]
		asks = (if type(row) == "table" then tonumber(row.n) or 0 else 0) + 1
		out[eventId] = { n = asks, races = races, at = os.time() }
		prune(out)
		return out
	end)
	Log.printf("[EventPrompt] %s asked about %s (%d/%d) at race %d", player.Name, eventId, asks,
		EventPromptConfig.MaxAsksPerEvent, races)
end

function EventPromptService:Init() end

function EventPromptService:Start()
	Network.OnServerEvent(EventPromptConfig.Remote):Connect(function(player, eventId)
		if askLimit:CheckRate(player) then
			record(player, eventId)
		end
	end)
end

return EventPromptService
