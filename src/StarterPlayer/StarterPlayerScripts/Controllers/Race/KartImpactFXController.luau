--!strict
--@title: KartImpactFXController
--[[@description:
	The payoff for landing a hit: sparks on every damaging hit, a shockwave for a roll, and the explosion,
	burning chunks and landing pop of the Inferno roll a nearly dead kart gets. Cosmetic.
]]

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local SoundKit = require(ReplicatedStorage.Scripts.SoundKit)
local VFX = require(ReplicatedStorage.Scripts.Abilities.Util.VFX)
local Config = require(ReplicatedStorage.Config.KartHealthConfig)
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Conns = Import("Conns")
local CameraShake = Import("CameraShake")
local PerfMode = Import("PerfMode")
local KartWreckController = require(script.Parent.KartWreckController)

local KartImpactFXController = {}

local STALE_SECONDS = 1
local HIT_FX_DIST = 260
local ROLL_FX_DIST = 320
local INFERNO_FX_DIST = 450
-- Damage at which a hit's sparks and ring reach full size.
local FULL_HIT_DAMAGE = 40
local SLAM_SOUND_DAMAGE = 20
-- The hit came from the side opposite HitDir (the push), about a half kart-width out.
local CONTACT_OFFSET = 3
-- A roll this client predicted and the server's stamp for it are one roll.
local PREDICT_DEDUPE = 1.5

local SPARK_TEXTURE = "rbxasset://textures/particles/sparkles_main.dds"
local DUST_TEXTURE = "rbxasset://textures/particles/smoke_main.dds"
local FIRE_TEXTURE = "rbxasset://textures/particles/fire_main.dds"
local SPARK_COLOR = Color3.fromRGB(255, 190, 90)
local SHOCK_COLOR = Color3.fromRGB(255, 240, 200)
local FIRE_COLOR = Color3.fromRGB(255, 130, 35)
local BURN_SMOKE_COLOR = Color3.fromRGB(30, 30, 30)

local VICTIM_SHAKE = 0.5
local EDGE_SECONDS = 0.4
local EDGE_PEAK = 0.45
-- UIGradient rotation points its opaque end at the screen edge.
local EDGES = {
	{ anchor = Vector2.new(0, 0), size = UDim2.fromScale(1, 0.2), rotation = 90 },
	{ anchor = Vector2.new(0, 1), size = UDim2.fromScale(1, 0.2), rotation = 270 },
	{ anchor = Vector2.new(0, 0), size = UDim2.fromScale(0.18, 1), rotation = 0 },
	{ anchor = Vector2.new(1, 0), size = UDim2.fromScale(0.18, 1), rotation = 180 },
}

local INFERNO_VICTIM_SHAKE = 1
local INFERNO_SHAKE = 0.7
-- Everyone near the blast feels it, fading to nothing this far out.
local INFERNO_SHAKE_STUDS = 140
local INFERNO_RING_STUDS = 34
local INFERNO_CHUNKS = 5
local INFERNO_CHUNK_BURN = 0.6
local POP_SCALE = 0.45

local localPlayer = Players.LocalPlayer
local fxPart: BasePart? = nil
local sparks: ParticleEmitter? = nil
local chips: ParticleEmitter? = nil
local slowSparks: ParticleEmitter? = nil
local dust: ParticleEmitter? = nil
local overlay: ScreenGui? = nil
local edges: { Frame } = {}
local edgeAt = -math.huge
local predictedAt: { [Model]: number } = setmetatable({}, { __mode = "k" }) :: any
local renderConn: RBXScriptConnection? = nil

local function perceives(kart: Model): boolean
	return MatchLayer.perceives(MatchLayer.kartLayer(kart), MatchLayer.perceivedLayer(localPlayer))
end

local function fresh(kart: Model, attr: string): boolean
	local at = kart:GetAttribute(attr)
	return typeof(at) == "number" and workspace:GetServerTimeNow() - at <= STALE_SECONDS
end

local function cameraDistance(pos: Vector3): number
	local cam = workspace.CurrentCamera
	return if cam then (cam.CFrame.Position - pos).Magnitude else math.huge
end

local function visibleFrom(pos: Vector3, maxDist: number): boolean
	local cam = workspace.CurrentCamera
	if not cam or (cam.CFrame.Position - pos).Magnitude > maxDist then
		return false
	end
	local _, onScreen = cam:WorldToViewportPoint(pos)
	return onScreen
end

local function emitter(parent: Attachment, props: { [string]: any }): ParticleEmitter
	local pe = Instance.new("ParticleEmitter")
	pe.Rate = 0
	pe.LockedToPart = false
	for k, v in props do
		(pe :: any)[k] = v
	end
	pe.Parent = parent
	return pe
end

local function ensureFx(): BasePart
	local part = fxPart
	if part and part.Parent then
		return part
	end
	local p = Instance.new("Part")
	p.Name = "_KartImpactFX"
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.Transparency = 1
	p.Size = Vector3.one
	local att = Instance.new("Attachment")
	att.Parent = p
	sparks = emitter(att, {
		Texture = SPARK_TEXTURE, Color = ColorSequence.new(SPARK_COLOR), LightEmission = 1,
		Size = NumberSequence.new(0.45, 0), Lifetime = NumberRange.new(0.25, 0.5), Speed = NumberRange.new(40, 85),
		SpreadAngle = Vector2.new(180, 180), Drag = 4, Acceleration = Vector3.new(0, -60, 0),
	})
	chips = emitter(att, {
		Color = ColorSequence.new(Color3.fromRGB(70, 70, 75)), Size = NumberSequence.new(0.35, 0.2),
		Lifetime = NumberRange.new(0.6, 1), Speed = NumberRange.new(18, 38), SpreadAngle = Vector2.new(70, 70),
		Rotation = NumberRange.new(0, 360), RotSpeed = NumberRange.new(-400, 400), Acceleration = Vector3.new(0, -90, 0),
		EmissionDirection = Enum.NormalId.Top,
	})
	-- TimeScale is what sells the slow-motion read; the sim and the clock are untouched.
	slowSparks = emitter(att, {
		Texture = SPARK_TEXTURE, Color = ColorSequence.new(SPARK_COLOR, Color3.fromRGB(255, 90, 40)), LightEmission = 1,
		Size = NumberSequence.new(0.6, 0), Lifetime = NumberRange.new(1.2, 2), Speed = NumberRange.new(35, 70),
		SpreadAngle = Vector2.new(180, 60), Drag = 1.5, Acceleration = Vector3.new(0, -25, 0), TimeScale = 0.35,
	})
	dust = emitter(att, {
		Texture = DUST_TEXTURE, Color = ColorSequence.new(Color3.fromRGB(190, 180, 165)),
		Transparency = NumberSequence.new(0.35, 1), Size = NumberSequence.new(3, 10), Lifetime = NumberRange.new(0.7, 1.1),
		Speed = NumberRange.new(10, 20), SpreadAngle = Vector2.new(180, 10), Drag = 2,
	})
	p.Parent = workspace.CurrentCamera
	fxPart = p
	return p
end

local function emitAt(pe: ParticleEmitter?, pos: Vector3, count: number)
	if pe and count > 0 then
		ensureFx().CFrame = CFrame.new(pos)
		pe:Emit(count)
	end
end

local function soundAt(name: string, pos: Vector3, volume: number)
	local att = Instance.new("Attachment")
	att.WorldPosition = pos
	att.Parent = workspace.Terrain
	SoundKit.play(name, att, volume)
	Debris:AddItem(att, 4)
end

local function ensureOverlay(): ScreenGui?
	if overlay and overlay.Parent then
		return overlay
	end
	local playerGui = localPlayer:FindFirstChildOfClass("PlayerGui")
	if not playerGui then
		return nil
	end
	local gui = Instance.new("ScreenGui")
	gui.Name = "_KartImpactEdges"
	gui.IgnoreGuiInset = true
	gui.ResetOnSpawn = false
	gui.DisplayOrder = 40
	gui.Enabled = false
	table.clear(edges)
	-- Four edges fading inward read as a red vignette without an image asset.
	for _, side in EDGES do
		local e = Instance.new("Frame")
		e.AnchorPoint = side.anchor
		e.Position = UDim2.fromScale(side.anchor.X, side.anchor.Y)
		e.Size = side.size
		e.BackgroundColor3 = Color3.fromRGB(255, 30, 30)
		e.BackgroundTransparency = 1
		e.BorderSizePixel = 0
		local grad = Instance.new("UIGradient")
		grad.Rotation = side.rotation
		grad.Transparency = NumberSequence.new(0, 1)
		grad.Parent = e
		e.Parent = gui
		table.insert(edges, e)
	end
	gui.Parent = playerGui
	overlay = gui
	return gui
end

local function step()
	local e = math.clamp(1 - (os.clock() - edgeAt) / EDGE_SECONDS, 0, 1)
	for _, edge in edges do
		edge.BackgroundTransparency = 1 - EDGE_PEAK * e
	end
	if overlay then
		overlay.Enabled = e > 0
	end
	if e <= 0 and renderConn then
		renderConn:Disconnect()
		renderConn = nil
	end
end

local function flashEdges()
	if not ensureOverlay() then
		return
	end
	edgeAt = os.clock()
	if not renderConn then
		renderConn = RunService.RenderStepped:Connect(step)
	end
end

local function isOwn(kart: Model): boolean
	return kart:GetAttribute("OwnerUserId") == localPlayer.UserId
end

-- The roll's shockwave, dust and slow sparks for anyone watching; the victim's own jolt on top.
local function rollBurst(kart: Model)
	local body = MatchScene.bodyOf(kart)
	if not body then
		return
	end
	local pos = body.Position
	if visibleFrom(pos, ROLL_FX_DIST) then
		local lite = PerfMode.on()
		VFX.burstRing(pos, SHOCK_COLOR, 2, 22, 0.45)
		emitAt(slowSparks, pos, if lite then 12 else 34)
		if not lite then
			emitAt(dust, pos, 14)
		end
		soundAt("Car Slam", pos, 0.8)
	end
	if isOwn(kart) then
		flashEdges()
		local dir = kart:GetAttribute(Config.HitDirAttr)
		CameraShake.impulse(VICTIM_SHAKE, if typeof(dir) == "Vector3" then dir else nil)
	end
end

local function blastShake(pos: Vector3, own: boolean, scale: number)
	if own then
		CameraShake.impulse(INFERNO_VICTIM_SHAKE * scale, nil)
		flashEdges()
		return
	end
	local near = 1 - cameraDistance(pos) / INFERNO_SHAKE_STUDS
	if near > 0 then
		CameraShake.impulse(INFERNO_SHAKE * scale * near, nil)
	end
end

-- Called by KartRollController the frame this client predicts rolling a kart it hit.
function KartImpactFXController.predictedRoll(kart: Model)
	predictedAt[kart] = os.clock()
	rollBurst(kart)
end

-- Fire and black smoke emitted in world space, so a part that moves trails them. Destroy the attachment to stop.
function KartImpactFXController.burn(part: BasePart, scale: number): Attachment
	local lite = PerfMode.on()
	local att = Instance.new("Attachment")
	att.Name = "_Burning"
	att.Parent = part
	emitter(att, {
		Texture = FIRE_TEXTURE, Color = ColorSequence.new(FIRE_COLOR), LightEmission = 1,
		Size = NumberSequence.new(2.2 * scale, 0.4 * scale), Lifetime = NumberRange.new(0.35, 0.6),
		Speed = NumberRange.new(2, 5), SpreadAngle = Vector2.new(25, 25), Acceleration = Vector3.new(0, 12, 0),
		Rate = (if lite then 18 else 40) * scale,
	})
	emitter(att, {
		Texture = DUST_TEXTURE, Color = ColorSequence.new(BURN_SMOKE_COLOR), Transparency = NumberSequence.new(0.2, 1),
		Size = NumberSequence.new(2 * scale, 6 * scale), Lifetime = NumberRange.new(0.9, 1.5),
		Speed = NumberRange.new(2, 4), SpreadAngle = Vector2.new(20, 20), Acceleration = Vector3.new(0, 6, 0),
		Rate = (if lite then 6 else 16) * scale,
	})
	return att
end

-- The Inferno roll's launch: the wreck's boom, a fire ring, a spark shower and burning panels flung off the kart.
function KartImpactFXController.inferno(kart: Model, body: BasePart, own: boolean)
	local pos = body.Position
	blastShake(pos, own, 1)
	if not own and cameraDistance(pos) > INFERNO_FX_DIST then
		return
	end
	local lite = PerfMode.on()
	KartWreckController.boom(pos)
	VFX.burstRing(pos, FIRE_COLOR, 3, INFERNO_RING_STUDS, 0.5)
	emitAt(sparks, pos, if lite then 25 else 60)
	emitAt(slowSparks, pos, if lite then 14 else 40)
	if lite then
		return
	end
	for _, chunk in KartWreckController.burst(kart, pos, INFERNO_CHUNKS) do
		KartImpactFXController.burn(chunk, INFERNO_CHUNK_BURN)
	end
end

-- The smaller second blast when the burning kart first lands.
function KartImpactFXController.infernoPop(pos: Vector3, own: boolean)
	blastShake(pos, own, POP_SCALE)
	if not own and cameraDistance(pos) > INFERNO_FX_DIST then
		return
	end
	KartWreckController.boom(pos, POP_SCALE)
	emitAt(sparks, pos, if PerfMode.on() then 12 else 30)
end

local function onHit(kart: Model)
	local amount = kart:GetAttribute(Config.HitAmountAttr)
	local body = MatchScene.bodyOf(kart)
	if not fresh(kart, Config.HitAttr) or typeof(amount) ~= "number" or amount <= 0 or not body or not perceives(kart) then
		return
	end
	local dir = kart:GetAttribute(Config.HitDirAttr)
	local away = if typeof(dir) == "Vector3" then dir else Vector3.zero
	local contact = body.Position - away * CONTACT_OFFSET + Vector3.new(0, 1, 0)
	local s = math.clamp(amount / FULL_HIT_DAMAGE, 0.15, 1)
	if not visibleFrom(contact, HIT_FX_DIST) then
		return
	end
	local lite = PerfMode.on()
	emitAt(sparks, contact, math.floor((10 + 40 * s) * (if lite then 0.5 else 1)))
	if not lite then
		emitAt(chips, contact, math.floor(3 + 10 * s))
	end
	VFX.burstRing(contact, SPARK_COLOR, 1, 4 + 9 * s, 0.28)
	if amount >= SLAM_SOUND_DAMAGE then
		soundAt("Car Slam", contact, 0.3 + 0.4 * s)
	end
end

local function onRoll(kart: Model)
	if fresh(kart, Config.RollAttr) and perceives(kart)
		and os.clock() - (predictedAt[kart] or -math.huge) >= PREDICT_DEDUPE then
		rollBurst(kart)
	end
end

local function watch(kart: Model)
	Conns.instance(kart, kart:GetAttributeChangedSignal(Config.HitAttr):Connect(function()
		onHit(kart)
	end))
	Conns.instance(kart, kart:GetAttributeChangedSignal(Config.RollAttr):Connect(function()
		onRoll(kart)
	end))
end

function KartImpactFXController:Init() end

function KartImpactFXController:Start()
	MatchScene.observeKarts(watch, function() end)
end

return KartImpactFXController
