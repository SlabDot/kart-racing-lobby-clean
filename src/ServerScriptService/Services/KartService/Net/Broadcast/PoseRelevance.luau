--!strict
--@title: PoseRelevance
--@description: Keeps a ready-made list of who should see each match: the players racing in it and the
-- ones spectating it. The lists only change when someone joins, leaves or switches what they watch.

local Players = game:GetService("Players")

local WATCHED_ATTRS = { "MatchId", "ViewMatchId" }
local FREE_ROAM = ""
local NOBODY: { Player } = table.freeze({} :: { Player })

type Tracked = {
	layers: { [string]: boolean },
	conns: { RBXScriptConnection },
}

local members: { [string]: { [Player]: boolean } } = {}
local recipientLists: { [string]: { Player } } = {}
local tracked: { [Player]: Tracked } = {}
local started = false

local PoseRelevance = {}

local function layerOf(value: any): string
	return if typeof(value) == "string" then value else FREE_ROAM
end

local function rebuildList(layer: string)
	local set = members[layer]
	if not set then
		recipientLists[layer] = nil
		return
	end
	local list = {}
	for player in set do
		table.insert(list, player)
	end
	recipientLists[layer] = list
end

local function join(layer: string, player: Player)
	local set = members[layer]
	if not set then
		set = {}
		members[layer] = set
	end
	set[player] = true
	rebuildList(layer)
end

local function leave(layer: string, player: Player)
	local set = members[layer]
	if not set then
		return
	end
	set[player] = nil
	if next(set) == nil then
		members[layer] = nil
	end
	rebuildList(layer)
end

local function layersFor(player: Player): { [string]: boolean }
	local layers = {}
	for _, attr in WATCHED_ATTRS do
		local layer = layerOf(player:GetAttribute(attr))
		if layer ~= FREE_ROAM then
			layers[layer] = true
		end
	end
	return layers
end

local function reindex(player: Player)
	local record = tracked[player]
	if not record then
		return
	end
	local layers = layersFor(player)
	for layer in record.layers do
		if not layers[layer] then
			leave(layer, player)
		end
	end
	for layer in layers do
		if not record.layers[layer] then
			join(layer, player)
		end
	end
	record.layers = layers
end

local function track(player: Player)
	if tracked[player] then
		return
	end
	local record: Tracked = { layers = {}, conns = {} }
	tracked[player] = record
	for _, attr in WATCHED_ATTRS do
		table.insert(record.conns, player:GetAttributeChangedSignal(attr):Connect(function()
			reindex(player)
		end))
	end
	reindex(player)
end

local function untrack(player: Player)
	local record = tracked[player]
	if not record then
		return
	end
	tracked[player] = nil
	for _, conn in record.conns do
		conn:Disconnect()
	end
	for layer in record.layers do
		leave(layer, player)
	end
end

function PoseRelevance.start()
	if started then
		return
	end
	started = true
	for _, player in Players:GetPlayers() do
		track(player)
	end
	Players.PlayerAdded:Connect(track)
	Players.PlayerRemoving:Connect(untrack)
end

-- nil means free roam, so send to everyone. An empty list means a real match nobody can see.
-- Don't modify the returned list; it's shared.
function PoseRelevance.recipients(layer: string): { Player }?
	PoseRelevance.start()
	if layer == FREE_ROAM then
		return nil
	end
	return recipientLists[layer] or NOBODY
end

return PoseRelevance
