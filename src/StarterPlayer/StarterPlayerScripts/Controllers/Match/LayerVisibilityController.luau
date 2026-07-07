--@title: LayerVisibilityController
--[[@description:
	Client half of match instancing ("layers"): hides karts that belong to a different layer
	than the one the local player is viewing (their own match, or a spectated one). Uses
	`LocalTransparencyModifier` — a client-only knob that never replicates and is never
	overwritten by the server's real Transparency — plus toggling other-layer nametags. The
	local player's OWN kart is left alone (KartController manages its view). Collision/abilities/
	VFX scoping live elsewhere; this is purely "what you see". See MatchLayer.
]]

local Players = game:GetService("Players")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)

local LayerVisibilityController = {}

local player = Players.LocalPlayer
local OWNER_ATTR = "OwnerUserId"
-- Server flag (PodiumShowcase) marking a kart out of the victory shot: hidden regardless of layer, and
-- overrides the "leave the local player's own kart alone" rule (a losing local player is hidden too).
local SHOWCASE_HIDDEN_ATTR = "ShowcaseHidden"

local kartConns: { [Instance]: { RBXScriptConnection } } = {}
-- Remember the intended state of suppressed effects/sounds so re-showing restores it, instead of
-- force-enabling an emitter meant to be off / un-muting an idle sound. Weak keys = auto-collected.
local effectStash: { [Instance]: boolean } = (setmetatable({}, { __mode = "k" }) :: any)
local decalStash: { [Instance]: number } = (setmetatable({}, { __mode = "k" }) :: any)
local soundStash: { [Instance]: number } = (setmetatable({}, { __mode = "k" }) :: any)

-- These render independently of a BasePart's LocalTransparencyModifier (which only dims BaseParts),
-- so a hidden cross-layer kart would still show drift smoke / boost trails / glow / a livery decal /
-- a nameplate / a highlight outline. `Enabled`-driven ones (toggle Enabled); Decal/Texture carry
-- their own Transparency (handled separately).
local function isEnabledEffect(d: Instance): boolean
	return d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam")
		or d:IsA("Smoke") or d:IsA("Fire") or d:IsA("Sparkles") or d:IsA("Light")
		or d:IsA("BillboardGui") or d:IsA("SurfaceGui") or d:IsA("Highlight")
end

local function applyKart(kart: Instance)
	local showcaseHidden = kart:GetAttribute(SHOWCASE_HIDDEN_ATTR) == true
	-- Never touch the local player's own kart (KartController owns its view) — UNLESS the victory showcase
	-- has flagged it hidden, in which case a losing local player's kart is dimmed out of the shot too.
	if not showcaseHidden and kart:GetAttribute(OWNER_ATTR) == player.UserId then
		return
	end
	local hidden = showcaseHidden or not MatchLayer.shares(MatchLayer.kartLayer(kart), MatchLayer.viewLayer(player))
	local mod = if hidden then 1 else 0
	for _, d in kart:GetDescendants() do
		if d:IsA("BasePart") then
			d.LocalTransparencyModifier = mod
		elseif isEnabledEffect(d) then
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
		elseif d:IsA("Decal") then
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
		elseif d:IsA("Sound") then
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
		end
	end
end

local function trackKart(kart: Instance)
	if not kart:IsA("Model") then
		return
	end
	local conns = {}
	table.insert(conns, kart.DescendantAdded:Connect(function()
		applyKart(kart)
	end))
	table.insert(conns, kart:GetAttributeChangedSignal(MatchLayer.KART_ATTR):Connect(function()
		applyKart(kart)
	end))
	table.insert(conns, kart:GetAttributeChangedSignal(SHOWCASE_HIDDEN_ATTR):Connect(function()
		applyKart(kart)
	end))
	kartConns[kart] = conns
	applyKart(kart)
end

local function untrackKart(kart: Instance)
	local conns = kartConns[kart]
	if conns then
		for _, c in conns do
			c:Disconnect()
		end
		kartConns[kart] = nil
	end
end

local function applyAll()
	for _, kart in MatchScene.eachKart() do
		applyKart(kart)
	end
end

function LayerVisibilityController:Init() end

function LayerVisibilityController:Start()
	-- Karts live in per-match scenes (MatchScene); track them all (present + future matches).
	MatchScene.observeKarts(trackKart, untrackKart)

	-- Switching the layer you're viewing (entering a match / changing spectate target)
	-- re-evaluates every kart.
	player:GetAttributeChangedSignal(MatchLayer.VIEW_ATTR):Connect(applyAll)
end

return LayerVisibilityController
