--@title: MatchStreaming
--[[@description:
	Single owner of per-player kart replication under StreamingEnabled. Karts are PersistentPerPlayer,
	so a match's karts only reach a player who is explicitly pinned to them. Each player perceives ONE
	layer — their own match (MatchId) while racing, the match they spectate (ViewMatchId) in the lobby,
	else the lobby ("") — and we pin every kart on that layer to them + point ReplicationFocus there so
	the surrounding track streams in too. Reconciles whenever a player's layer changes and re-pins live
	as karts spawn, so racers see their whole grid and spectators never miss a late-spawned kart.

	Lobby karts ("") are left on normal distance streaming (lobby players are co-located, so pinning
	everyone to everyone would just waste bandwidth). SpectateService only sets ViewMatchId; this
	enforces the actual streaming.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local MatchLayer = require(Shared.MatchLayer)
local MatchScene = require(Shared.MatchScene)

local MatchStreaming = {}

local pinnedLayer: { [Player]: string } = {}
local pinnedKarts: { [Player]: { [Model]: true } } = {}

-- Racing wins over spectating (you can't spectate while in your own match), so a stale ViewMatchId
-- never overrides the match you're actually in.
local function perceivedLayer(player: Player): string
	local mid = player:GetAttribute(MatchLayer.KART_ATTR)
	if typeof(mid) == "string" and mid ~= "" then
		return mid
	end
	local view = player:GetAttribute(MatchLayer.VIEW_ATTR)
	if typeof(view) == "string" and view ~= "" then
		return view
	end
	return ""
end

local function pinKart(player: Player, kart: Model)
	local set = pinnedKarts[player]
	if not set then
		set = {}
		pinnedKarts[player] = set
	end
	if not set[kart] then
		pcall(function()
			kart:AddPersistentPlayer(player)
		end)
		set[kart] = true
	end
end

local function unpinAll(player: Player)
	local set = pinnedKarts[player]
	if set then
		for kart in set do
			if kart.Parent then
				pcall(function()
					kart:RemovePersistentPlayer(player)
				end)
			end
		end
		pinnedKarts[player] = nil
	end
	pinnedLayer[player] = nil
	player.ReplicationFocus = nil
end

-- Pin every kart on the player's perceived match layer + focus replication there. No-op while the
-- layer is unchanged; lobby ("") is skipped (distance streaming covers co-located lobby karts).
local function reconcile(player: Player)
	local layer = perceivedLayer(player)
	if pinnedLayer[player] == layer then
		return
	end
	unpinAll(player)
	pinnedLayer[player] = layer
	if layer == "" then
		return
	end
	local folder = MatchScene.kartsFolder(layer)
	if not folder then
		return
	end
	-- Focus on our own kart if we have one here (it sits where we are), else the first kart we pin
	-- (a spectator has no kart on the watched layer).
	local own = MatchScene.findByOwner(player.UserId)
	local focus: BasePart? = nil
	if own and MatchLayer.kartLayer(own) == layer then
		local b = own:FindFirstChild("Body")
		if b and b:IsA("BasePart") then
			focus = b :: BasePart
		end
	end
	for _, k in folder:GetChildren() do
		if k:IsA("Model") then
			pinKart(player, k)
			if not focus then
				local b = k:FindFirstChild("Body")
				if b and b:IsA("BasePart") then
					focus = b :: BasePart
				end
			end
		end
	end
	player.ReplicationFocus = focus
end

-- A kart streamed in / spawned: pin it to everyone already on its layer (covers bots spawned mid-race
-- and respawns that a one-shot reconcile would have missed).
local function onKartAdded(kart: Model)
	if not kart:IsA("Model") then
		return
	end
	local layer = MatchLayer.kartLayer(kart)
	if layer == "" then
		return
	end
	for _, p in Players:GetPlayers() do
		if pinnedLayer[p] == layer then
			pinKart(p, kart)
			-- Seed a focus if reconcile ran before any kart on this layer existed (e.g. a racer whose
			-- own kart spawns after their MatchId is set), so the track streams around them.
			if p.ReplicationFocus == nil then
				local b = kart:FindFirstChild("Body")
				if b and b:IsA("BasePart") then
					p.ReplicationFocus = b :: BasePart
				end
			end
		end
	end
end

local function onKartRemoved(kart: Model)
	for _, set in pinnedKarts do
		set[kart] = nil
	end
end

local function bindPlayer(player: Player)
	reconcile(player)
	player:GetAttributeChangedSignal(MatchLayer.KART_ATTR):Connect(function()
		reconcile(player)
	end)
	player:GetAttributeChangedSignal(MatchLayer.VIEW_ATTR):Connect(function()
		reconcile(player)
	end)
end

function MatchStreaming:Init() end

function MatchStreaming:Start()
	MatchScene.observeKarts(onKartAdded, onKartRemoved)
	for _, p in Players:GetPlayers() do
		bindPlayer(p)
	end
	Players.PlayerAdded:Connect(bindPlayer)
	Players.PlayerRemoving:Connect(unpinAll)
end

return MatchStreaming
