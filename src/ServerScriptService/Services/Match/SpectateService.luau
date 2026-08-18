--@title: SpectateService
--[[@description:
	Server half of spectate: maps a spectate request to the watcher's ViewMatchId. A kart-less lobby
	client asks to watch a match (by id), the next/any live match, or a specific racer (cycling); we set
	their ViewMatchId to that match's layer so client visibility (LayerVisibilityController), server-side
	ability/VFX scoping, AND kart replication all follow it. Players actually IN a match (non-empty
	MatchId) are refused — their view is owned by the kart controller.

	Streaming is NOT done here: MatchStreaming owns it. It watches ViewMatchId and pins that match's
	karts to the spectator (PersistentPerPlayer) + sets ReplicationFocus, re-pinning as karts spawn. So
	this service just records intent.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local MatchLayer = require(Shared.MatchLayer)
local MatchScene = require(Shared.MatchScene)
local RateLimit = require(Shared.RateLimit)

local SpectateService = {}

-- Every accepted request writes two REPLICATED player attributes and re-pins streaming, so an
-- unthrottled cycle is a server-wide cost. Above a human's tap rate on the next/prev buttons.
local requestLimit = RateLimit.New(6)

local function racing(player: Player): boolean
	local mid = player:GetAttribute(MatchLayer.KART_ATTR)
	return typeof(mid) == "string" and mid ~= ""
end

local function hasKart(layer: string): boolean
	local folder = MatchScene.kartsFolder(layer)
	if folder then
		for _, k in folder:GetChildren() do
			if k:IsA("Model") then
				return true
			end
		end
	end
	return false
end

-- Match layers that currently have a racer to watch, name-sorted for deterministic cycling.
local function watchableLayers(): { string }
	local out: { string } = {}
	local root = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	if root then
		for _, scene in root:GetChildren() do
			-- isMatch, not "anything but Lobby": the training area is its own scene full of dummy karts,
			-- and it is not something the V key may drop a lobby player into.
			if MatchLayer.isMatch(scene.Name) and hasKart(scene.Name) then
				table.insert(out, scene.Name)
			end
		end
	end
	table.sort(out)
	return out
end

-- First watchable match (watchAny / the V key).
local function anyWatchableLayer(): string?
	return watchableLayers()[1]
end

-- The next watchable match after `current` (cyclic) — the spectate "Switch" button hops between live
-- matches. Falls back to the first if `current` isn't (or no longer is) watchable.
local function nextWatchableLayer(current: string?): string?
	local layers = watchableLayers()
	if #layers == 0 then
		return nil
	end
	local idx = current and table.find(layers, current)
	if not idx then
		return layers[1]
	end
	return layers[(idx % #layers) + 1]
end

-- `target` is the racer the camera is on, when known. Cycling within a match re-sets VIEW_ATTR to the
-- value it already holds (no change signal), so the target is what actually moves ReplicationFocus.
local function watch(player: Player, layer: string, target: number?)
	player:SetAttribute(MatchLayer.VIEW_KART_ATTR, target or 0)
	player:SetAttribute(MatchLayer.VIEW_ATTR, layer) -- MatchStreaming reacts: pins the match + focuses us
end

-- Nothing to watch. The client can't tell an empty match from one whose karts haven't streamed in
-- yet, so it needs to hear this to drop the spectate view and say so.
local function deny(player: Player)
	Network:FireClient("Spectate", player, "none")
end

local function onRequest(player: Player, action: any, arg: any)
	if not requestLimit:CheckRate(player) then
		return
	end
	if racing(player) then
		return -- in your own match: your kart controller owns the view
	end
	if action == "watchMatch" then
		-- A board row can outlive its match; only pin a layer that still has a racer in it.
		if typeof(arg) == "string" and arg ~= "" and hasKart(arg) then
			watch(player, arg)
		else
			deny(player)
		end
	elseif action == "watchAny" then
		local layer = anyWatchableLayer()
		if layer then
			watch(player, layer)
		else
			deny(player)
		end
	elseif action == "watchNext" then
		-- Switch to a different live match than the one we're watching.
		local layer = nextWatchableLayer(player:GetAttribute(MatchLayer.VIEW_ATTR))
		if layer then
			watch(player, layer)
		else
			deny(player)
		end
	elseif action == "watch" then
		-- Cycle to a specific racer; resolve their match layer (same match while cycling = no-op).
		if typeof(arg) ~= "number" then
			return
		end
		local kart = MatchScene.findByOwner(arg)
		if kart then
			watch(player, MatchLayer.kartLayer(kart), arg)
		end
	elseif action == "stop" then
		player:SetAttribute(MatchLayer.VIEW_KART_ATTR, 0)
		player:SetAttribute(MatchLayer.VIEW_ATTR, player:GetAttribute(MatchLayer.KART_ATTR))
	end
end

function SpectateService:Init()
	Network.getRemoteEvent("Spectate")
end

function SpectateService:Start()
	Network.OnServerEvent("Spectate"):Connect(onRequest)
end

return SpectateService
