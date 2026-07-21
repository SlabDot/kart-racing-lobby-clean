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

local function bodyOnLayer(kart: Model?, layer: string): BasePart?
	if not kart or MatchLayer.kartLayer(kart) ~= layer then
		return nil
	end
	local b = kart:FindFirstChild("Body")
	return if b and b:IsA("BasePart") then b :: BasePart else nil
end

-- Where the track should stream in for this player: their own kart, else the racer they're actually
-- watching, else any pinned kart as a seed. The watched racer matters because a spectator cycling
-- targets never changes layer -- focusing the layer's first kart leaves the camera looking at
-- unstreamed ground once the two drift apart.
local function refocus(player: Player)
	local layer = pinnedLayer[player]
	if not layer or layer == "" then
		return
	end
	local focus = bodyOnLayer(MatchScene.findByOwner(player.UserId), layer)
	if not focus then
		local watched = player:GetAttribute(MatchLayer.VIEW_KART_ATTR)
		if typeof(watched) == "number" and watched ~= 0 then
			focus = bodyOnLayer(MatchScene.findByOwner(watched), layer)
		end
	end
	local pinned = pinnedKarts[player]
	if not focus and pinned then
		for kart in pinned do
			focus = bodyOnLayer(kart, layer)
			if focus then
				break
			end
		end
	end
	if focus then
		player.ReplicationFocus = focus
	end
end

-- Pin every kart on the player's perceived match layer + focus replication there. Pinning is a no-op
-- while the layer is unchanged, but the focus is re-evaluated every call (the spectate target moves
-- within a layer); lobby ("") is skipped (distance streaming covers co-located lobby karts).
local function reconcile(player: Player)
	local layer = perceivedLayer(player)
	if pinnedLayer[player] == layer then
		refocus(player)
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
	for _, k in folder:GetChildren() do
		if k:IsA("Model") then
			pinKart(player, k)
		end
	end
	refocus(player)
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
			-- Covers a reconcile that ran before any kart on this layer existed (a racer whose own kart
			-- spawns after their MatchId is set) and a spectate target that only just streamed in.
			refocus(p)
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
	player:GetAttributeChangedSignal(MatchLayer.VIEW_KART_ATTR):Connect(function()
		refocus(player)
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
