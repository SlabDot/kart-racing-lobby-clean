--!strict
--@title: PoseRelevance
--[[
	Cached match-membership for the pose broadcast fan-out. Reading MatchId/ViewMatchId off every
	player for every pose packet is thousands of attr reads/sec on the hot path, yet membership only
	changes when someone joins/leaves a match, starts/stops training, or spectates. So we bucket
	players by match layer and update on just those transitions (GetAttributeChangedSignal); the hot
	path then iterates one small set. MatchId "" is free-roam (visible to all) and isn't bucketed --
	members("") returns nil so callers fan out to every player for it.
]]

local Players = game:GetService("Players")

local PoseRelevance = {}

-- Epoch for the pose SendTime quantization. Broadcast SendTime is a u32 of MILLISECONDS since this
-- (captured at server start), keeping it in u32 range (~49 days). Both senders (Inbound, BotDriver)
-- encode against this ONE value so a kart's stream is self-consistent; the spectator's per-kart
-- timeOffset absorbs the constant epoch, so clients never need it. Module loads at server start.
PoseRelevance.EPOCH = workspace:GetServerTimeNow()
-- Published because clients now DO need it. While remote karts were only ever interpolated, the
-- per-kart timeOffset absorbed this constant and nobody had to know it. Predicting to present is
-- different: the client has to know its own one-way latency, and the only way to measure that from a
-- one-way stream is to compare a send time against a clock both ends share. GetServerTimeNow is that
-- clock, but the wire carries time as ms since THIS epoch, so the client needs the epoch to compare.
workspace:SetAttribute("Kart_PoseEpoch", PoseRelevance.EPOCH)

local membersByMatch: { [string]: { [Player]: boolean } } = {}
-- Array mirror of membersByMatch, rebuilt only on membership change so the hot path (Blink FireList,
-- which wants a {Player}) never allocates or scans a set per packet.
local listByMatch: { [string]: { Player } } = {}
local tracked: { [Player]: { ids: { [string]: boolean }, conns: { RBXScriptConnection } } } = {}
local started = false

-- Returned for a real layer that currently has no members (e.g. a bot-only sim match). Distinct from
-- the free-roam nil so callers send to NOBODY, not to everyone. Shared + frozen; never mutated.
local EMPTY: { Player } = table.freeze({})

local function keyOf(v: any): string
	return if typeof(v) == "string" then v else ""
end

-- Rebuild the array mirror for one layer from its set (called only on membership change).
local function rebuildList(matchId: string)
	local set = membersByMatch[matchId]
	if not set then
		listByMatch[matchId] = nil
		return
	end
	local list = {}
	for p in set do
		table.insert(list, p)
	end
	listByMatch[matchId] = list
end

local function addTo(matchId: string, player: Player)
	local set = membersByMatch[matchId]
	if not set then
		set = {}
		membersByMatch[matchId] = set
	end
	set[player] = true
	rebuildList(matchId)
end

local function removeFrom(matchId: string, player: Player)
	local set = membersByMatch[matchId]
	if not set then return end
	set[player] = nil
	if next(set) == nil then
		membersByMatch[matchId] = nil
	end
	rebuildList(matchId)
end

-- The (0..2) non-empty layers a player is relevant to: the one they race (MatchId) and the one
-- they spectate (ViewMatchId). A set, so a racer whose view is their own match counts once.
local function relevantIds(player: Player): { [string]: boolean }
	local ids: { [string]: boolean } = {}
	local m = keyOf(player:GetAttribute("MatchId"))
	local v = keyOf(player:GetAttribute("ViewMatchId"))
	if m ~= "" then ids[m] = true end
	if v ~= "" then ids[v] = true end
	return ids
end

local function reindex(player: Player)
	local rec = tracked[player]
	if not rec then return end
	local new = relevantIds(player)
	for id in rec.ids do
		if not new[id] then removeFrom(id, player) end
	end
	for id in new do
		if not rec.ids[id] then addTo(id, player) end
	end
	rec.ids = new
end

local function track(player: Player)
	if tracked[player] then return end
	local rec = { ids = {}, conns = {} }
	tracked[player] = rec
	table.insert(rec.conns, player:GetAttributeChangedSignal("MatchId"):Connect(function()
		reindex(player)
	end))
	table.insert(rec.conns, player:GetAttributeChangedSignal("ViewMatchId"):Connect(function()
		reindex(player)
	end))
	reindex(player)
end

local function untrack(player: Player)
	local rec = tracked[player]
	if not rec then return end
	for _, c in rec.conns do
		c:Disconnect()
	end
	for id in rec.ids do
		removeFrom(id, player)
	end
	tracked[player] = nil
end

function PoseRelevance.start()
	if started then return end
	started = true
	for _, p in Players:GetPlayers() do
		track(p)
	end
	Players.PlayerAdded:Connect(track)
	Players.PlayerRemoving:Connect(untrack)
end

-- Recipients for a kart on `matchId`, as a {Player} array for Blink FireList:
--   nil           -> free-roam (MatchId ""), caller fans out to ALL (FireAll / FireExcept sender)
--   an array      -> exactly the players on that layer (may be EMPTY = send to nobody)
-- Never returns nil for a real layer: an empty layer must send to nobody, not everybody (a bot-only
-- sim match has no human members but is NOT free-roam). The returned array is the live mirror --
-- callers read-only iterate, never mutate. Lazily starts tracking so a caller can't observe an empty
-- registry (which would hide match karts).
function PoseRelevance.recipients(matchId: string): { Player }?
	if not started then
		PoseRelevance.start()
	end
	if matchId == "" then return nil end
	return listByMatch[matchId] or EMPTY
end

return PoseRelevance
