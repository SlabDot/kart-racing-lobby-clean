--@title: ExplosiveBarrelController
--[[@description:
	Plays the boom for the training explosive barrels. InteractiblePropService (server) stamps a
	`DetonatedAt` synced-clock timestamp on each ExplosiveBarrel-tagged instance when a kart sets it
	off; every client watches that attribute and fires TNTDrop's authored Explosion VFX + Boom sound
	at the barrel's position (procedural burst only as a fallback). Visual/audio only — the
	knockback is server-authoritative.
]]

local Debris = game:GetService("Debris")
local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Util = ReplicatedStorage.Scripts.Abilities.Util
local Assets = require(Util.Assets)
local VFX = require(Util.VFX)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local Conns = require(script:FindFirstAncestor("Controllers").Shared.Conns)

local ExplosiveBarrelController = {}

local TAG = "ExplosiveBarrel"

-- Reuse TNTDrop's authored assets (AbilityAssets.TNTDrop.VFX.Explosion / .Sounds.Boom) so the
-- barrel looks and sounds like the bomb. Fallbacks mirror TNTDrop.CONFIG for when the asset is absent.
local ABILITY_ID = "TNTDrop"
local BOOM_COLOR = Color3.fromRGB(255, 140, 30)
local BOOM_CORE = Color3.fromRGB(255, 90, 30)
local PEAK_STUDS = 34
local FALLBACK_BOOM_ID = "rbxassetid://138081500"

-- WEAK KEYS: barrels are destroyed and respawned, and tagged copies stream in and out. A strong key
-- pins every dead barrel for the session.
local seen: { [Instance]: number } = setmetatable({}, { __mode = "k" }) :: any

local function barrelPos(inst: Instance): Vector3?
	if inst:IsA("Model") then
		return inst:GetPivot().Position
	elseif inst:IsA("BasePart") then
		return inst.Position
	end
	return nil
end

-- Mirrors TNTDrop.playDetonationVFX: authored burst first, procedural + smoke as fallback, boom sound.
local function boom(pos: Vector3)
	local cf = CFrame.new(pos)

	-- Positional anchor: hosts the boom sound and the fallback smoke Attachment.
	local anchor = Instance.new("Part")
	anchor.Transparency = 1
	anchor.Size = Vector3.one
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.CanTouch = false
	anchor.CFrame = cf
	anchor.Parent = MatchScene.localVfxParent()
	Debris:AddItem(anchor, 3)

	if not Assets.burstVFX(ABILITY_ID, "Explosion", cf) then
		VFX.burstSphere(pos, BOOM_COLOR, 1, PEAK_STUDS, 0.4)
		VFX.burstRing(pos, BOOM_CORE, 2, PEAK_STUDS * 1.3, 0.55)
		local att = Instance.new("Attachment")
		att.Parent = anchor
		local pe = Instance.new("ParticleEmitter")
		pe.Texture = "rbxasset://textures/particles/smoke_main.dds"
		pe.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, Color3.fromRGB(80, 60, 50)),
			ColorSequenceKeypoint.new(1, Color3.fromRGB(40, 30, 25)),
		})
		pe.Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.1),
			NumberSequenceKeypoint.new(1, 1),
		})
		pe.Lifetime = NumberRange.new(0.6, 1.2)
		pe.Rate = 0
		pe.Size = NumberSequence.new(0.6, 1.8)
		pe.Speed = NumberRange.new(12, 22)
		pe.SpreadAngle = Vector2.new(180, 180)
		pe.Acceleration = Vector3.new(0, -40, 0)
		pe.Rotation = NumberRange.new(0, 360)
		pe.Parent = att
		pe:Emit(40)
		Debris:AddItem(att, 2)
	end

	Assets.playSoundWithFallback(ABILITY_ID, "Boom", anchor, 0.55, FALLBACK_BOOM_ID, 0.55)
end

local function watch(inst: Instance)
	local function check()
		local at = inst:GetAttribute("DetonatedAt")
		if typeof(at) ~= "number" or seen[inst] == at then
			return
		end
		seen[inst] = at
		local pos = barrelPos(inst)
		if pos then
			boom(pos)
		end
	end
	Conns.instance(inst, inst:GetAttributeChangedSignal("DetonatedAt"):Connect(check))
	check() -- a barrel that detonated before this ran in
end

function ExplosiveBarrelController:Init() end

function ExplosiveBarrelController:Start()
	for _, inst in CollectionService:GetTagged(TAG) do
		watch(inst)
	end
	CollectionService:GetInstanceAddedSignal(TAG):Connect(watch)
end

return ExplosiveBarrelController
