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
-- Models that belong to a layer but are not karts -- today the per-match flag marshal copy a SHARED
-- arena hands out. They ride the same pin path, so a spectator sees them for the same reason a racer
-- does, instead of the caller pinning its own member list and missing everyone else.
local layerExtras: { [string]: { [Model]: true } } = {}

-- DIAGNOSTICS. Own switch (workspace attribute `Kart_StreamLog`), deliberately NOT behind
-- DebugFlags/LogVerbose: that arms every Kart_* flag at once and buries this under the pose spam.
-- `MatchStreaming.dump()` prints the whole picture on demand and is the fast way to answer
-- "why can't I see that player" -- it lists every kart, its layer, and who it is pinned to.
local LOG_ATTR = "Kart_StreamLog"

local function logging(): boolean
	return workspace:GetAttribute(LOG_ATTR) == true
end

local function slog(fmt: string, ...: any)
	if logging() then
		print("[MatchStreaming] " .. string.format(fmt, ...))
	end
end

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
		-- NOTHING IS PINNED HERE, and karts are PersistentPerPlayer (Lifecycle/Spawn) -- a mode that is
		-- NOT distance-streamed: such a model reaches only players passed to AddPersistentPlayer. So a
		-- kart left on the free-roam layer replicates to nobody at all, which is exactly what "I can't
		-- see other players in training" looks like. Logged rather than silently fixed, because the
		-- intended answer might instead be that free-roam karts should not be PersistentPerPlayer.
		slog("%s -> layer '' (free-roam): pinning SKIPPED; free-roam karts replicate to nobody", player.Name)
		return
	end
	local folder = MatchScene.kartsFolder(layer)
	if not folder then
		slog("%s -> layer %q but MatchScene.kartsFolder(%q) is nil; nothing to pin", player.Name, layer, layer)
		return
	end
	local n = 0
	for _, k in folder:GetChildren() do
		if k:IsA("Model") then
			pinKart(player, k)
			n += 1
		end
	end
	local extras = layerExtras[layer]
	if extras then
		for m in extras do
			pinKart(player, m)
		end
	end
	slog("%s -> layer %q: pinned %d kart(s)", player.Name, layer, n)
	refocus(player)
end

-- Register/forget a non-kart model owned by `layer`. Registering pins it to everyone already there,
-- the same way a kart spawning mid-race does.
function MatchStreaming.registerLayerModel(layer: string, model: Model)
	if not MatchLayer.isMatch(layer) then
		return
	end
	local set = layerExtras[layer]
	if not set then
		set = {}
		layerExtras[layer] = set
	end
	if not set[model] then
		set[model] = true
		-- Self-cleaning: callers destroy these on paths of their own (a collected volt bolt, a swept
		-- finale, a match teardown) and none of them should have to remember the registry.
		model.Destroying:Once(function()
			MatchStreaming.unregisterLayerModel(layer, model)
		end)
	end
	for _, p in Players:GetPlayers() do
		if pinnedLayer[p] == layer then
			pinKart(p, model)
		end
	end
end

function MatchStreaming.unregisterLayerModel(layer: string, model: Model)
	local set = layerExtras[layer]
	if not set then
		return
	end
	set[model] = nil
	if next(set) == nil then
		layerExtras[layer] = nil
	end
end

-- A kart streamed in / spawned: pin it to everyone already on its layer (covers bots spawned mid-race
-- and respawns that a one-shot reconcile would have missed).
local function onKartAdded(kart: Model)
	if not kart:IsA("Model") then
		return
	end
	local layer = MatchLayer.kartLayer(kart)
	if layer == "" then
		slog("kart %s spawned on layer '' -- PersistentPerPlayer, pinned to nobody, so INVISIBLE to all",
			kart:GetFullName())
		return
	end
	local pinned = 0
	for _, p in Players:GetPlayers() do
		if pinnedLayer[p] == layer then
			pinned += 1
			pinKart(p, kart)
			-- Covers a reconcile that ran before any kart on this layer existed (a racer whose own kart
			-- spawns after their MatchId is set) and a spectate target that only just streamed in.
			refocus(p)
		end
	end
	slog("kart %s spawned on layer %q: pinned to %d player(s)", kart.Name, layer, pinned)
end

-- One-shot picture of who can see what. Call from the server console (or an admin command) the moment
-- a kart is missing: it is the difference between "the model never replicated" and "it replicated and
-- the client is not drawing it", which are different bugs in different files.
function MatchStreaming.dump(): string
	local lines: { string } = { "=== MatchStreaming ===" }
	for _, p in Players:GetPlayers() do
		local set = pinnedKarts[p]
		local n = 0
		if set then
			for _ in set do
				n += 1
			end
		end
		table.insert(lines, string.format(
			"  %s  MatchId=%q ViewMatchId=%q perceived=%q pinnedLayer=%q pinnedKarts=%d focus=%s",
			p.Name,
			tostring(p:GetAttribute(MatchLayer.KART_ATTR)),
			tostring(p:GetAttribute(MatchLayer.VIEW_ATTR)),
			perceivedLayer(p),
			tostring(pinnedLayer[p]),
			n,
			p.ReplicationFocus and p.ReplicationFocus:GetFullName() or "nil"
		))
	end
	for _, kart in MatchScene.eachKart() do
		local viewers: { string } = {}
		for p, set in pinnedKarts do
			if set[kart] then
				table.insert(viewers, p.Name)
			end
		end
		table.insert(lines, string.format(
			"  KART %s  layer=%q mode=%s owner=%s -> visible to: %s",
			kart.Name,
			MatchLayer.kartLayer(kart),
			kart.ModelStreamingMode.Name,
			tostring(kart:GetAttribute("OwnerUserId")),
			#viewers > 0 and table.concat(viewers, ", ") or "NOBODY"
		))
	end
	local out = table.concat(lines, "\n")
	print(out)
	return out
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
