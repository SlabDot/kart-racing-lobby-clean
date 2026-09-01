--@title: LayerVisibilityController
--[[@description:
	Client half of match instancing ("layers"): hides karts, player avatars and bot riders that belong
	to a different layer than the one the local player is viewing (their own match, or a spectated
	one) — both the racers you have no business seeing from the lobby and, from inside a race, the
	lobby itself. Two matches sharing one arena is the case that makes all three visible at once.
	Uses `LocalTransparencyModifier` — a client-only knob that never replicates and is never
	overwritten by the server's real Transparency — plus toggling other-layer nametags. The local
	player's OWN kart is left alone (KartController manages its view). Collision/abilities/VFX scoping live elsewhere; this is purely "what you
	see". See MatchLayer.

	DEMOTED, and worth knowing before you debug through it: scoping is now done upstream by not
	sending and not building. A player kart is parked out of every streaming region and its driver's
	body is destroyed (PlayerRider), a bot kart's skeleton was already parked, bodywork is never
	grafted for a layer we don't perceive (KartVisualGraft) and neither is a rider rig
	(BotRiderController). What is left here is the victory-shot dimmer (`ShowcaseHidden`, which is
	same-layer and has no upstream equivalent), the fallback path when a rider cannot be drawn (the
	avatar never published — that player still wears a real replicated body), and a failsafe for
	anything foreign that reaches us anyway. `Kart_StreamDebug`'s FOREIGN count is the test: at 0, every
	layer branch below is dead weight held for the fallback.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local PlayerState = require(script:FindFirstAncestor("Controllers").Shared.PlayerState)
local Conns = require(script:FindFirstAncestor("Controllers").Shared.Conns)

local LayerVisibilityController = {}

local player = Players.LocalPlayer
local OWNER_ATTR = "OwnerUserId"
-- Server flag (PodiumShowcase) marking a kart out of the victory shot: hidden regardless of layer, and
-- overrides the "leave the local player's own kart alone" rule (a losing local player is hidden too).
local SHOWCASE_HIDDEN_ATTR = "ShowcaseHidden"
-- MatchLaunch's "this party is on its way to a reserved server" flag. Their bodies keep standing here
-- for the whole reserve + teleport round-trip.
local TELEPORT_ATTR = "TeleportPending"
-- Layer-scoped rigs: bot/dummy drivers (DummyRider) sit in the scene's Riders folder, NOT inside the
-- kart — the kart build pass would weld their limbs rigid — so hiding a kart does nothing for the body
-- in it. LAYER_RIG_TAG covers the rest (the flag marshal each match gets on a shared arena): every one
-- of them stands in the world carrying a MatchId with no kart to inherit scoping from.
local RIG_TAGS = { "TrainingDummyRider", MatchLayer.LAYER_RIG_TAG }

local kartConns: { [Instance]: { RBXScriptConnection } } = {}
local riderConns: { [Instance]: { RBXScriptConnection } } = {}
local charConns: { [Player]: { RBXScriptConnection } } = {}
local bodyConns: { [Player]: RBXScriptConnection } = {}
-- Remember the intended state of suppressed effects/sounds so re-showing restores it, instead of
-- force-enabling an emitter meant to be off / un-muting an idle sound. Weak keys = auto-collected.
local effectStash: { [Instance]: boolean } = (setmetatable({}, { __mode = "k" }) :: any)
local decalStash: { [Instance]: number } = (setmetatable({}, { __mode = "k" }) :: any)
local soundStash: { [Instance]: number } = (setmetatable({}, { __mode = "k" }) :: any)

-- These render independently of a BasePart's LocalTransparencyModifier (which only dims BaseParts),
-- so a hidden cross-layer kart would still show drift smoke / boost trails / glow / a livery decal /
-- a nameplate / a highlight outline. `Enabled`-driven ones (toggle Enabled); Decal/Texture carry
-- their own Transparency (handled separately), and the Humanoid nameplate is not an instance at all
-- (see the Humanoid branch in setHidden).
-- Keyed by ClassName rather than an IsA ladder: applyOne runs on every descendant of every kart and
-- body on a transition, and each IsA rung is its own bridge call. None of these have subclasses.
local ENABLED_EFFECT: { [string]: true } = {
	ParticleEmitter = true, Trail = true, Beam = true, Smoke = true, Fire = true, Sparkles = true,
	PointLight = true, SpotLight = true, SurfaceLight = true,
	BillboardGui = true, SurfaceGui = true, Highlight = true,
}

-- One instance, one decision. Split out of setHidden so a DescendantAdded can dress the ONE part that
-- arrived: re-walking the whole model per added descendant made grafting a kart quadratic in its own
-- part count, and a 12-kart grid grafts at exactly the moment the grid becomes visible.
local function applyOne(d: Instance, hidden: boolean)
	if d:IsA("BasePart") then
		d.LocalTransparencyModifier = if hidden then 1 else 0
		return
	end
	local class = d.ClassName
	if ENABLED_EFFECT[class] then
		local fx = d :: any
		if hidden then
			if effectStash[d] == nil then
				effectStash[d] = fx.Enabled
			end
			fx.Enabled = false
		elseif effectStash[d] ~= nil then
			fx.Enabled = effectStash[d]
			effectStash[d] = nil
		end
	elseif class == "Decal" or class == "Texture" then
		-- Decal + Texture (Texture is a Decal subclass): own Transparency, untouched by
		-- LocalTransparencyModifier. Stash + blank so a cross-layer livery doesn't show.
		local dec = d :: Decal
		if hidden then
			if decalStash[d] == nil then
				decalStash[d] = dec.Transparency
			end
			dec.Transparency = 1
		elseif decalStash[d] ~= nil then
			dec.Transparency = decalStash[d]
			decalStash[d] = nil
		end
	elseif class == "Sound" then
		local snd = d :: Sound
		if hidden then
			if soundStash[d] == nil then
				soundStash[d] = snd.Volume
			end
			snd.Volume = 0
		elseif soundStash[d] ~= nil then
			snd.Volume = soundStash[d]
			soundStash[d] = nil
		end
	elseif class == "Humanoid" then
		-- The name over a character is drawn by the engine off DisplayDistanceType, not by any
		-- instance the branches above can dim -- and it draws THROUGH the map. A lobby body hidden from
		-- inside a race left its username hanging over the start grid.
		--
		-- NOT stashed and restored like the rest of this pass: nothing in the game ever wants the
		-- engine's own name (NameTagController silences every character on sight -- a lobby body wears
		-- the authored plate, a driver wears the kart's). Putting the authored value back on unhide is
		-- what put the default username over everyone coming home from a match, because the stash was
		-- taken in the window before NameTagController got to that character.
		local hum = d :: Humanoid
		hum.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
	end
end

-- What each model was last painted, so a transition that doesn't change a kart's answer costs the
-- attribute reads and nothing else. Every transition re-asks about EVERY kart, body and rig, and the
-- walk below is a bridge call per descendant. Weak keys, and a collected entry only costs one
-- redundant walk -- applyOne is idempotent. Parts that arrive later are dressed by DescendantAdded.
local painted: { [Instance]: boolean } = (setmetatable({}, { __mode = "k" }) :: any)

local function setHidden(model: Instance, hidden: boolean)
	if painted[model] == hidden then
		return
	end
	painted[model] = hidden
	-- Inside the early-out, so the profiler shows walks that actually happened rather than the count of
	-- times we were asked. A transition that repaints nothing should draw nothing here at all.
	debug.profilebegin("LayerVis setHidden")
	applyOne(model, hidden)
	for _, d in model:GetDescendants() do
		applyOne(d, hidden)
	end
	debug.profileend()
end

-- Racing wins over spectating, the order MatchStreaming resolves in too: our own match is the layer
-- we are in whatever a stale (or not-yet-written) ViewMatchId says, and hiding our own grid over that
-- gap would be the worst failure available.
local function viewLayer(): string
	local own = MatchLayer.kartLayer(player)
	return if own ~= "" then own else MatchLayer.viewLayer(player)
end

local function perceives(layer: string): boolean
	return MatchLayer.perceives(layer, viewLayer())
end

-- nil = leave this kart alone.
local function kartHidden(kart: Instance): boolean?
	local showcaseHidden = kart:GetAttribute(SHOWCASE_HIDDEN_ATTR) == true
	-- Never touch the local player's own kart (KartController owns its view) — UNLESS the victory showcase
	-- has flagged it hidden, in which case a losing local player's kart is dimmed out of the shot too.
	if not showcaseHidden and kart:GetAttribute(OWNER_ATTR) == player.UserId then
		return nil
	end
	return showcaseHidden or not perceives(MatchLayer.kartLayer(kart))
end

local function applyKart(kart: Instance)
	local hidden = kartHidden(kart)
	if hidden ~= nil then
		setHidden(kart, hidden)
	end
end

-- A player who has been handed to a match is GONE from the lobby, whatever their body is still doing.
-- It stands on the queue pad for the whole vote + arena load before the grid mounts it (and for the
-- reserve + teleport round-trip on a match server), which reads to everyone else as a launch that
-- didn't happen.
--
-- Match now stows the body at claim instead (Match.pinCharacter), so the branches below only fire for
-- a player whose rider cannot be drawn: no published avatar, or the flag off.
--
-- Same-match members still see each other — that is the driver sitting in the kart once the grid is
-- up. Our OWN body is exempt: it keeps standing in the lobby while we spectate, and CameraKit owns
-- its fade.
local function characterHidden(p: Player): boolean
	if p:GetAttribute(TELEPORT_ATTR) == true then
		return true
	end
	if p == player then
		return false
	end
	-- IN a match but not yet ON the grid. Match claims its players (setLayer) before the vote, so the
	-- body loiters in the lobby through the vote, the selection and the arena load -- and same-layer
	-- members are exempt below, on the reasoning that they are the driver in the kart. Until the kart
	-- exists there is no driver, just a body standing in the lobby wearing a name.
	local layer = MatchLayer.kartLayer(p)
	if MatchLayer.isMatch(layer) and not MatchScene.findByOwner(p.UserId) then
		return true
	end
	return not perceives(layer)
end

local function applyCharacter(p: Player)
	local character = p.Character
	if character then
		setHidden(character, characterHidden(p))
	end
end

-- A kart arriving or leaving decides whether its owner's BODY should show: no kart = loitering in the
-- lobby (hide), kart = the driver sitting in it (show). Nothing else re-runs applyCharacter at that
-- moment -- the player's own attributes were set back when the match claimed them.
local function refreshOwnerCharacter(kart: Instance)
	local owner = kart:GetAttribute(OWNER_ATTR)
	if typeof(owner) ~= "number" then
		return
	end
	local p = Players:GetPlayerByUserId(owner)
	if p then
		applyCharacter(p)
	end
end

local function trackKart(kart: Instance)
	if not kart:IsA("Model") then
		return
	end
	local conns = {}
	-- One instance, not the whole kart: the graft parents the bodywork in child by child, so this fires
	-- once per part of a kart that is mostly parts.
	table.insert(conns, kart.DescendantAdded:Connect(function(d)
		local hidden = kartHidden(kart)
		if hidden ~= nil then
			applyOne(d, hidden)
		end
	end))
	table.insert(conns, kart:GetAttributeChangedSignal(MatchLayer.KART_ATTR):Connect(function()
		applyKart(kart)
	end))
	table.insert(conns, kart:GetAttributeChangedSignal(SHOWCASE_HIDDEN_ATTR):Connect(function()
		applyKart(kart)
	end))
	kartConns[kart] = conns
	applyKart(kart)
	refreshOwnerCharacter(kart)
end

-- nil = leave this rig alone, the same exemption applyKart gives our own kart and characterHidden
-- gives our own body: under Kart_LocalRiders our DRIVER is one of these, FirstPersonBody hides it,
-- and repainting it on a transition would pop the body into the lens mid-race.
local function riderHidden(rig: Instance): boolean?
	if rig:GetAttribute(OWNER_ATTR) == player.UserId then
		return nil
	end
	return not perceives(MatchLayer.kartLayer(rig))
end

local function applyRider(rig: Instance)
	local hidden = riderHidden(rig)
	if hidden ~= nil then
		setHidden(rig, hidden)
	end
end

local function trackRider(rig: Instance)
	if riderConns[rig] then
		return
	end
	-- Via Conns as well as the tag signal: a rig the server removes reaches this client as
	-- Parent = nil with its tag intact, so GetInstanceRemovedSignal never fires for it.
	riderConns[rig] = {
		Conns.instance(rig, rig.DescendantAdded:Connect(function(d)
			local hidden = riderHidden(rig)
			if hidden ~= nil then
				applyOne(d, hidden)
			end
		end)),
		Conns.instance(rig, rig:GetAttributeChangedSignal(MatchLayer.KART_ATTR):Connect(function()
			applyRider(rig)
		end)),
	}
	Conns.onRelease(rig, function()
		riderConns[rig] = nil
	end)
	applyRider(rig)
end

local function untrackRider(rig: Instance)
	for _, c in riderConns[rig] or {} do
		c:Disconnect()
	end
	riderConns[rig] = nil
end

local function untrackKart(kart: Instance)
	local conns = kartConns[kart]
	if conns then
		for _, c in conns do
			c:Disconnect()
		end
		kartConns[kart] = nil
	end
	refreshOwnerCharacter(kart)
end

local function bindCharacter(p: Player, character: Model)
	local old = bodyConns[p]
	if old then
		old:Disconnect()
	end
	-- Accessories and the face arrive over the frames after the character does, so a body hidden on
	-- arrival grows a floating hat otherwise. Only re-walked while hidden — a visible character's new
	-- parts already carry the modifier we would write.
	bodyConns[p] = character.DescendantAdded:Connect(function(d)
		if characterHidden(p) then
			applyOne(d, true)
		end
	end)
	applyCharacter(p)
end

local function trackPlayer(p: Player)
	local conns = {}
	for _, attr in { MatchLayer.KART_ATTR, TELEPORT_ATTR } do
		table.insert(conns, p:GetAttributeChangedSignal(attr):Connect(function()
			applyCharacter(p)
		end))
	end
	table.insert(conns, p.CharacterAdded:Connect(function(character)
		bindCharacter(p, character)
	end))
	charConns[p] = conns
	if p.Character then
		bindCharacter(p, p.Character)
	end
end

local function untrackPlayer(p: Player)
	for _, c in charConns[p] or {} do
		c:Disconnect()
	end
	charConns[p] = nil
	local body = bodyConns[p]
	if body then
		body:Disconnect()
		bodyConns[p] = nil
	end
end

local function applyAll()
	debug.profilebegin("LayerVis applyAll")
	for _, kart in MatchScene.eachKart() do
		applyKart(kart)
	end
	for _, p in Players:GetPlayers() do
		applyCharacter(p)
	end
	for rig in riderConns do
		applyRider(rig)
	end
	debug.profileend()
end

-- The three subscriptions below all fire on one transition (ViewMatchId, MatchId and the Zone write
-- land in the same frame), and applyAll walks every kart on every layer plus every body. It is
-- idempotent and reads live state, so running it once at the end of the cycle is the same answer for a
-- third of the work.
local applyQueued = false
local function queueApplyAll()
	if applyQueued then
		return
	end
	applyQueued = true
	task.defer(function()
		applyQueued = false
		applyAll()
	end)
end

function LayerVisibilityController:Init() end

function LayerVisibilityController:Start()
	-- Karts live in per-match scenes (MatchScene); track them all (present + future matches).
	MatchScene.observeKarts(trackKart, untrackKart)

	for _, tag in RIG_TAGS do
		for _, rig in CollectionService:GetTagged(tag) do
			trackRider(rig)
		end
		CollectionService:GetInstanceAddedSignal(tag):Connect(trackRider)
		CollectionService:GetInstanceRemovedSignal(tag):Connect(untrackRider)
	end

	for _, p in Players:GetPlayers() do
		trackPlayer(p)
	end
	Players.PlayerAdded:Connect(trackPlayer)
	Players.PlayerRemoving:Connect(untrackPlayer)

	-- Switching the layer you're viewing (entering a match / changing spectate target)
	-- re-evaluates every kart and every body still standing in the lobby. Our own MatchId counts as a
	-- view change too — it is what viewLayer() answers with while we race.
	for _, attr in { MatchLayer.VIEW_ATTR, MatchLayer.KART_ATTR } do
		player:GetAttributeChangedSignal(attr):Connect(queueApplyAll)
	end

	-- BELT AND BRACES, because the two signals above are the ONLY thing that ever lifts a hide, and a
	-- missed one hides the entire lobby: perceives() rejects every lobby body while viewLayer() still
	-- answers with a match. A same-value write fires no changed signal (a redundant "" on a layer that
	-- is already ""), so the pair is not a guarantee -- which is exactly the symptom, an empty lobby that
	-- only comes back after a trip to training, because THAT forces the attribute to really change.
	--
	-- Zone is the one thing that always moves on a context switch, and applyAll is idempotent, so this
	-- costs a loop over the karts and players per transition and closes every missed trigger at once.
	PlayerState.observe(queueApplyAll)
end

return LayerVisibilityController
