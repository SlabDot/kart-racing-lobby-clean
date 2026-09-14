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

	A FILTER narrows what "the next match" means for one watcher (`/spectate tutorial`, admin). With one
	set, watchAny / watchNext only ever land on matches of that MODE, so a dev watching first races is
	not cycled through the 2v2s in between. It is set server-side and read here — the client never sends
	one, so it adds no remote surface — and a match PICKED explicitly (watchMatch, a board row) ignores
	it, because that click already said which one.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local MatchLayer = require(Shared.MatchLayer)
local MatchScene = require(Shared.MatchScene)
local KartRegistry = require(game:GetService("ServerScriptService").Services.KartService.Registry)
local RateLimit = require(Shared.RateLimit)
local MatchModes = require(ReplicatedStorage.Config.MatchModes)
local TutorialConfig = require(ReplicatedStorage.Config.TutorialConfig)
local Import = require(script:FindFirstAncestor("Services").Import)

local SpectateService = {}

-- Replicated so the watcher's own overlay can say what it is being shown (SpectatePlates' header).
local FILTER_ATTR = "SpectateFilter"
local filters: { [Player]: string } = {}

-- Who each admin is following around the LOBBY (LobbyFollowController), which is a different thing
-- from spectating: there is no layer to pin and no kart to point at, only a person walking about.
local following: { [Player]: Player } = {}
local FOLLOW_REFRESH = 1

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

-- The scene folder of a layer, or nil. Find-only for the same reason Match's own lookup is.
local function sceneOf(layer: string): Instance?
	local root = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	return root and root:FindFirstChild(layer)
end

-- The mode racing on a layer, stamped on the scene folder by Match's phase broadcast. Nil until that
-- match's first phase goes out; a filter reads nil as "not the mode you asked for" rather than
-- guessing, and the wait is one phase long.
local function modeOf(layer: string): string?
	local scene = sceneOf(layer)
	local mode = scene and scene:GetAttribute("Mode")
	return if typeof(mode) == "string" then mode :: string else nil
end

-- Match layers that currently have a racer to watch, name-sorted for deterministic cycling.
local function watchableLayers(filter: string?): { string }
	local out: { string } = {}
	local root = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	if root then
		for _, scene in root:GetChildren() do
			-- isMatchScene, not isMatch: that one takes a LAYER id, and the lobby's scene is NAMED
			-- "Lobby" — so it read as a match and the V key dropped you into the lobby you were
			-- standing in. Training is excluded the same way: dummy karts are not a match either.
			if MatchScene.isMatchScene(scene.Name) and hasKart(scene.Name)
				and (filter == nil or modeOf(scene.Name) == filter) then
				table.insert(out, scene.Name)
			end
		end
	end
	table.sort(out)
	return out
end

-- First watchable match (watchAny / the V key).
local function anyWatchableLayer(player: Player): string?
	return watchableLayers(filters[player])[1]
end

-- The next watchable match after `current` (cyclic) — the spectate "Switch" button hops between live
-- matches. Falls back to the first if `current` isn't (or no longer is) watchable.
local function nextWatchableLayer(player: Player, current: string?): string?
	local layers = watchableLayers(filters[player])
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
-- Bumped by every watch AND every stop, so a stop that yielded (coverAndWait waits on the client) can
-- tell whether it still owns the view when it wakes up. Leaving spectate and clicking straight back in
-- is well inside that yield.
local viewSeq: { [Player]: number } = {}

local function bumpView(player: Player): number
	local n = (viewSeq[player] or 0) + 1
	viewSeq[player] = n
	return n
end

local function watch(player: Player, layer: string, target: number?)
	bumpView(player)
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
	if action == "stop" then
		-- Answered BEFORE the racing guard: an admin who was following someone and then joined a race
		-- still has to be able to let go, or their ReplicationFocus stays pinned to that player for the
		-- rest of the session while MatchStreaming fights it for their own grid.
		SpectateService.stopWatching(player)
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
		local layer = anyWatchableLayer(player)
		if layer then
			watch(player, layer)
		else
			deny(player)
		end
	elseif action == "watchNext" then
		-- Switch to a different live match than the one we're watching.
		local layer = nextWatchableLayer(player, player:GetAttribute(MatchLayer.VIEW_ATTR))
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
	end
end

-- Narrow this watcher to one mode, or nil for every match. `name` is a MatchModes id or the alias
-- "tutorial"; returns the resolved id (nil = cleared) and false if the name meant nothing, so a caller
-- can tell "watch everything" from a typo.
function SpectateService.setFilter(player: Player, name: string?): (string?, boolean)
	if name == nil or name == "" or name == "all" or name == "off" then
		filters[player] = nil
		player:SetAttribute(FILTER_ATTR, nil)
		return nil, true
	end
	local id = if string.lower(name) == "tutorial" then TutorialConfig.ModeId else name
	if not MatchModes.byId(id) then
		return filters[player], false
	end
	filters[player] = id
	player:SetAttribute(FILTER_ATTR, id)
	return id, true
end

function SpectateService.filterOf(player: Player): string?
	return filters[player]
end

-- Watch the match `target` is racing in, with the camera on THEM rather than on whoever the client
-- would have picked first. The admin panel's roster rows are the caller: the row names a person, so
-- landing on someone else in their match is the wrong answer to the click.
function SpectateService.watchPlayer(watcher: Player, target: Player): (string?, string)
	local layer = target:GetAttribute(MatchLayer.KART_ATTR)
	layer = if typeof(layer) == "string" then layer else ""
	if not MatchLayer.isMatch(layer) then
		return nil, string.format("%s is not in a match", target.DisplayName)
	end
	if not hasKart(layer) then
		return nil, string.format("%s has no kart on the grid yet", target.DisplayName)
	end
	watch(watcher, layer, target.UserId)
	Network:FireClient("Spectate", watcher, "watch", layer, target.UserId)
	return layer, string.format("watching %s in %s", target.DisplayName, layer)
end

-- Drop out of spectate. The same two attributes the "stop" request writes, so the client's own
-- teardown runs off the zone change either way.
function SpectateService.stopWatching(player: Player)
	following[player] = nil
	local seq = bumpView(player)
	-- Cover before anything visible, and the focus counts: dropping ReplicationFocus starts the arena
	-- unloading around a camera still pointed at the racer.
	Import("ZoneService").coverAndWait({ player })
	-- THIS STOP IS STALE. That ack is a round trip (up to a second), and a watch granted inside it owns
	-- the view now -- clearing the attributes below would unpin the match the player is already watching
	-- and leave them in an empty arena. Leaving spectate and clicking the panel straight back in is
	-- exactly that order. The new session raised its own cover and drops it when its camera lands.
	if viewSeq[player] ~= seq then
		return
	end
	-- Same guard as MatchStreaming.unpinAll: `nil` does not mean "no focus", it means "use the
	-- character's root", and a drawn rider (PlayerRider) has none -- clearing it leaves them no
	-- streaming anchor at all. The reconcile this triggers re-answers it either way.
	if player.Character then
		player.ReplicationFocus = nil
	end
	player:SetAttribute(MatchLayer.VIEW_KART_ATTR, 0)
	player:SetAttribute(MatchLayer.VIEW_ATTR, player:GetAttribute(MatchLayer.KART_ATTR))
	-- WHOEVER COVERS SETTLES. A spectator is on no roster, so the landing that fires this for everyone
	-- else (LobbySpawnService.returnHome) never runs for them -- and the client's own release cannot
	-- cover for us, because coverAndWait raises a NEWER cover generation than the token it is holding,
	-- so its settle is discarded as superseded. Left unsent, the screen sat up for the client's 8s
	-- failsafe with the Matches board -- the way back into spectate -- behind it.
	Import("ZoneService").settleCover(player)
end

-- WATCH ONE PERSON, wherever they are. In a match this is ordinary spectate; out of one it is a lobby
-- follow, which the layer machinery cannot express -- everyone in the lobby shares one layer, so there
-- is nothing to pin and the answer is a camera plus a replication focus.
--
-- One entry point on purpose: every caller (a panel row, `/spectate <name>`) means "show me them", and
-- which of the two it turns into is this file's business rather than each caller's.
function SpectateService.followPlayer(watcher: Player, target: Player): (boolean, string)
	if target == watcher then
		return false, "that is you"
	end
	local layer = target:GetAttribute(MatchLayer.KART_ATTR)
	if MatchLayer.isMatch(if typeof(layer) == "string" then layer :: string else "") then
		local found, why = SpectateService.watchPlayer(watcher, target)
		return found ~= nil, why
	end

	following[watcher] = target
	Network:FireClient("Spectate", watcher, "follow", target.UserId)
	-- REAPPLIED, not set once. StreamingEnabled is on, so a player across the lobby streams out from
	-- under the camera; and MatchStreaming owns ReplicationFocus for anyone perceiving a match layer
	-- and clears it on every reconcile, so a follow that outlives one would go quietly blind.
	task.spawn(function()
		local anchor: Part? = nil
		while following[watcher] == target and target.Parent and watcher.Parent
			and not MatchLayer.isMatch(watcher:GetAttribute(MatchLayer.KART_ATTR)) do
			local root = target.Character and target.Character:FindFirstChild("HumanoidRootPart")
			-- HOLD, don't blind. A target claimed by a match has their body stowed for the whole race
			-- (PlayerRider), and `nil` here does not mean "no focus" -- it means "stream around the
			-- WATCHER's own root", i.e. the follow silently starts loading the wrong end of the map.
			-- Their kart's sim position is the answer while they have no body (its Body never moves on the
			-- server); failing that, whatever we were already pointed at beats somewhere known to be wrong.
			if root and root:IsA("BasePart") then
				watcher.ReplicationFocus = root :: BasePart
			else
				local at = KartRegistry.positionByUserId(target.UserId)
				if at then
					if not anchor then
						local part = Instance.new("Part")
						part.Name = `_Follow_{watcher.UserId}`
						part.Anchored = true
						part.CanCollide = false
						part.CanQuery = false
						part.CanTouch = false
						part.Transparency = 1
						part.Size = Vector3.one
						part.Parent = workspace
						anchor = part
					end
					(anchor :: Part).CFrame = CFrame.new(at)
					watcher.ReplicationFocus = anchor
				end
			end
			task.wait(FOLLOW_REFRESH)
		end
		if following[watcher] == target then
			following[watcher] = nil
			watcher.ReplicationFocus = nil
		end
		if anchor then
			anchor:Destroy()
		end
	end)
	return true, string.format("following %s (%s)", target.DisplayName,
		tostring(target:GetAttribute("Zone") or "lobby"))
end

-- Put this watcher on the first match their filter allows, and TELL THEIR CLIENT to enter spectate:
-- the camera, the bar and the cycle keys all live there, so setting the attributes alone would stream
-- a match in behind a lobby view. Returns the layer, or nil if nothing matched. It grants no view a
-- player could not reach by pressing V — the filter is the only privileged part.
function SpectateService.watchFirst(player: Player): string?
	local layer = anyWatchableLayer(player)
	if not layer then
		return nil
	end
	-- Name the PERSON in it. The client can only follow karts that have streamed in, and on a tutorial
	-- grid three of the four are bots -- so an arrival with nobody named opens on an AI racer most of
	-- the time. Read off the players rather than the karts: a human is a human before their kart
	-- exists, which is the whole window this is racing.
	local focus: number? = nil
	for _, other in Players:GetPlayers() do
		if other ~= player and other:GetAttribute(MatchLayer.KART_ATTR) == layer then
			focus = other.UserId
			break
		end
	end
	watch(player, layer, focus)
	Network:FireClient("Spectate", player, "watch", layer, focus)
	return layer
end

-- Every live match with a racer in it, for `/spectate list`. Unfiltered on purpose: the list is how
-- you find out what there is to filter for.
function SpectateService.live(): { { layer: string, mode: string?, phase: string?, racers: number } }
	local out = {}
	for _, layer in watchableLayers(nil) do
		local scene = sceneOf(layer)
		local phase = scene and scene:GetAttribute("Phase")
		local racers = 0
		local kf = MatchScene.kartsFolder(layer)
		if kf then
			for _, k in kf:GetChildren() do
				if k:IsA("Model") then
					racers += 1
				end
			end
		end
		table.insert(out, {
			layer = layer,
			mode = modeOf(layer),
			phase = if typeof(phase) == "string" then phase :: string else nil,
			racers = racers,
		})
	end
	return out
end

function SpectateService:Init()
	Network.getRemoteEvent("Spectate")
end

function SpectateService:Start()
	Network.OnServerEvent("Spectate"):Connect(onRequest)
	Players.PlayerRemoving:Connect(function(player)
		filters[player] = nil
		following[player] = nil
		viewSeq[player] = nil
		-- ...and anyone who was watching THEM: the loop above ends on its own, but a watcher left
		-- pointed at a character that is being destroyed keeps a dead focus until they next spectate.
		for watcher, target in following do
			if target == player then
				following[watcher] = nil
				watcher.ReplicationFocus = nil
			end
		end
	end)
end

return SpectateService
