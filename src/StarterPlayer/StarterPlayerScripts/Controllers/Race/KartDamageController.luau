--!strict
--@title: KartDamageController
--[[@description:
	What kart HP looks like: a bar over any OTHER damaged kart (the slice a hit took stays white, then
	drains), your own HP on the HUD (KartHUD's PlayerHealth), a chassis jolt on every hit, and a kart that
	smokes, burns and sheds wheels as it drops. Reads KartHealthService's stamps; local and cosmetic.
]]

local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local Config = require(ReplicatedStorage.Config.KartHealthConfig)
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Conns = Import("Conns")
local ChassisTilt = Import("ChassisTilt")
local UIAnim = Import("UIAnim")
local ShieldBubble = require(ReplicatedStorage.Scripts.Abilities.Util.ShieldBubble)

local KartDamageController = {}

local WHEEL_TAG = "Wheel"
local RAGDOLL_GROUP = "BounceBall"
local SMOKE_TEXTURE = "rbxasset://textures/particles/smoke_main.dds"
local FIRE_TEXTURE = "rbxasset://textures/particles/fire_main.dds"
local STALE_SECONDS = 1

local BAR_TEMPLATE = "KartHealthBar"
-- Your own HP, on the HUD: KartHUD > … > PlayerHealth with a `Bar` fill and a `Health` label (the
-- billboard template's Healthbar shape). Missing, your own kart falls back to the billboard.
local HUD_NODE = "PlayerHealth"
local IMMUNE_ATTR = "Effect_Immune_Until"
local MIN_SHIELD_SECONDS = 0.5

local WHEEL_FLY_UP = 40
local WHEEL_FLY_OUT = 30
local JOLT_FULL_DAMAGE = 40
local CHUNK_HOLD = 0.35
local CHUNK_DRAIN = TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local BAR_PUNCH = 1.15
local CAMERA_VIEW_ATTR = "Setting_CameraView"
local FIRST_PERSON_BAR_LIFT = 3

type View = {
	gui: BillboardGui?,
	fill: GuiObject?,
	label: TextLabel?,
	band: number,
	missing: number,
	effects: { Instance },
	hiddenWheels: { BasePart },
	shieldUntil: number,
	shell: GuiObject?,
	chunk: GuiObject?,
	lastFrac: number,
}

local localPlayer = Players.LocalPlayer
local views: { [Model]: View } = {}
local rng = Random.new()
local warnedTemplate = false

type Hud = { root: GuiObject, fill: GuiObject?, label: TextLabel? }
local hud: Hud? = nil
local warnedHud = false

local function ownHud(): Hud?
	if hud and hud.root.Parent then
		return hud
	end
	hud = nil
	local pg = localPlayer:FindFirstChildOfClass("PlayerGui")
	local kartHud = pg and pg:FindFirstChild("KartHUD", true)
	local root = kartHud and kartHud:FindFirstChild(HUD_NODE, true)
	if not (root and root:IsA("GuiObject")) then
		if kartHud and not warnedHud then
			warnedHud = true
			warn(`[KartDamageController] no KartHUD.{HUD_NODE} — your own HP falls back to the billboard`)
		end
		return nil
	end
	local fill = root:FindFirstChild("Bar", true)
	local label = root:FindFirstChild("Health", true)
	local bound: Hud = {
		root = root,
		fill = if fill and fill:IsA("GuiObject") then fill else nil,
		label = if label and label:IsA("TextLabel") then label else nil,
	}
	hud = bound
	return bound
end

local function isOwn(kart: Model): boolean
	return kart:GetAttribute("OwnerUserId") == localPlayer.UserId
end

local function barTemplate(): BillboardGui?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local templates = assets and assets:FindFirstChild("Templates")
	local tpl = templates and templates:FindFirstChild(BAR_TEMPLATE)
	if tpl and tpl:IsA("BillboardGui") then
		return tpl
	end
	if not warnedTemplate then
		warnedTemplate = true
		warn(`[KartDamageController] missing ReplicatedStorage.Assets.Templates.{BAR_TEMPLATE} — no HP bars`)
	end
	return nil
end

local function perceives(kart: Model): boolean
	return MatchLayer.perceives(MatchLayer.kartLayer(kart), MatchLayer.perceivedLayer(localPlayer))
end

local function bandOf(hp: number): number
	if hp < Config.CrippledBelow then
		return 3
	elseif hp < Config.FireBelow then
		return 2
	elseif hp < Config.SmokeBelow then
		return 1
	end
	return 0
end

-- Same wheel test KartVisualGraft's sabotage channel uses.
local function wheelsOf(kart: Model): { BasePart }
	local out: { BasePart } = {}
	for _, d in kart:GetDescendants() do
		if d:IsA("BasePart") and (CollectionService:HasTag(d, WHEEL_TAG) or d.Name:sub(1, 5) == "Wheel") then
			table.insert(out, d)
		end
	end
	table.sort(out, function(a, b)
		return a.Name < b.Name
	end)
	return out
end

local function emitter(parent: Attachment, texture: string, color: Color3, rate: number, size: number, light: number)
	local pe = Instance.new("ParticleEmitter")
	pe.Texture = texture
	pe.Color = ColorSequence.new(color)
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.3),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Size = NumberSequence.new(size, size * 2.5)
	pe.Lifetime = NumberRange.new(0.8, 1.4)
	pe.Speed = NumberRange.new(3, 6)
	pe.SpreadAngle = Vector2.new(25, 25)
	pe.Acceleration = Vector3.new(0, 4, 0)
	pe.EmissionDirection = Enum.NormalId.Top
	pe.LightEmission = light
	pe.Rate = rate
	pe.Parent = parent
end

local function flyOff(wheel: BasePart, chassis: BasePart)
	local loose = wheel:Clone()
	for _, c in loose:GetChildren() do
		if c:IsA("JointInstance") or c:IsA("Constraint") or c:IsA("Attachment") or c:IsA("ParticleEmitter")
			or c:IsA("Trail") or c:IsA("Beam") or c:IsA("Sound") then
			c:Destroy()
		end
	end
	loose.LocalTransparencyModifier = 0
	loose.Anchored = false
	loose.Massless = false
	loose.CanCollide = true
	loose.CanQuery = false
	loose.CanTouch = false
	pcall(function()
		loose.CollisionGroup = RAGDOLL_GROUP
	end)
	local side = wheel.Position - chassis.Position
	local flat = Vector3.new(side.X, 0, side.Z)
	local out = if flat.Magnitude > 1e-3 then flat.Unit else Vector3.xAxis
	loose.Parent = MatchScene.localVfxParent()
	loose.AssemblyLinearVelocity = out * WHEEL_FLY_OUT + Vector3.new(0, WHEEL_FLY_UP, 0)
	loose.AssemblyAngularVelocity = Vector3.new(rng:NextNumber(-12, 12), rng:NextNumber(-12, 12), rng:NextNumber(-12, 12))
	Debris:AddItem(loose, 4)
end

local function applyBand(kart: Model, view: View, band: number)
	view.band = band
	for _, e in view.effects do
		e:Destroy()
	end
	table.clear(view.effects)
	for _, w in view.hiddenWheels do
		if w.Parent then
			w.LocalTransparencyModifier = 0
		end
	end
	table.clear(view.hiddenWheels)
	local missing = if band >= 3 then 2 elseif band >= 2 then 1 else 0
	local previouslyMissing = view.missing
	view.missing = missing
	if band == 0 then
		return
	end
	local chassis = MatchScene.bodyOf(kart)
	if not chassis then
		return
	end

	local att = Instance.new("Attachment")
	att.Name = "_KartDamage"
	att.Position = Vector3.new(0, chassis.Size.Y * 0.5, 0)
	att.Parent = chassis
	table.insert(view.effects, att)
	local smoke = if band >= 3 then Color3.fromRGB(35, 35, 35) else Color3.fromRGB(120, 120, 120)
	emitter(att, SMOKE_TEXTURE, smoke, 4 + band * 6, 1 + band * 0.4, 0)
	if band >= 2 then
		emitter(att, FIRE_TEXTURE, Color3.fromRGB(255, 140, 40), 14 + band * 4, 0.8, 1)
	end

	local wheels = wheelsOf(kart)
	for i = 1, math.min(missing, #wheels) do
		local wheel = wheels[i]
		if i > previouslyMissing then
			flyOff(wheel, chassis)
		end
		wheel.LocalTransparencyModifier = 1
		table.insert(view.hiddenWheels, wheel)
	end
end

local function placeBar(kart: Model, view: View)
	local gui, tpl = view.gui, barTemplate()
	if not gui or not tpl then
		return
	end
	local lifted = kart:GetAttribute("OwnerUserId") == localPlayer.UserId
		and localPlayer:GetAttribute(CAMERA_VIEW_ATTR) == "first"
	gui.StudsOffsetWorldSpace = tpl.StudsOffsetWorldSpace
		+ (if lifted then Vector3.new(0, FIRST_PERSON_BAR_LIFT, 0) else Vector3.zero)
end

local function ensureBar(kart: Model, view: View): GuiObject?
	local gui = view.gui
	local anchor = MatchScene.bodyOf(kart)
	if gui and view.fill and gui.Parent and gui.Adornee == anchor and anchor then
		return view.fill
	end
	if gui then
		gui:Destroy()
	end
	local playerGui = localPlayer:FindFirstChildOfClass("PlayerGui")
	local tpl = barTemplate()
	if not anchor or not playerGui or not tpl then
		return nil
	end
	local bar = tpl:Clone()
	bar.Name = "_KartHP"
	bar.ResetOnSpawn = false
	bar.Adornee = anchor
	local healthbar = bar:FindFirstChild("Healthbar", true)
	local fill = healthbar and healthbar:FindFirstChild("Bar")
	local label = healthbar and healthbar:FindFirstChild("Health")
	view.gui = bar
	view.fill = if fill and fill:IsA("GuiObject") then fill else nil
	view.label = if label and label:IsA("TextLabel") then label else nil
	view.shell = if healthbar and healthbar:IsA("GuiObject") then healthbar else nil
	view.chunk = nil
	local barFill = view.fill
	if barFill and healthbar then
		-- A plain white copy under the fill: what's left showing of it is the slice the last hit took.
		local chunk = barFill:Clone()
		chunk.Name = "_Chunk"
		for _, d in chunk:GetChildren() do
			if not d:IsA("UICorner") then
				d:Destroy()
			end
		end
		chunk.BackgroundColor3 = Color3.new(1, 1, 1)
		chunk.ZIndex = barFill.ZIndex
		barFill.ZIndex += 1
		if view.label then
			view.label.ZIndex = math.max(view.label.ZIndex, barFill.ZIndex + 1)
		end
		chunk.Parent = healthbar
		view.chunk = chunk
	end
	placeBar(kart, view)
	bar.Parent = playerGui
	return view.fill
end

local function refresh(kart: Model)
	local view = views[kart]
	if not view then
		return
	end
	local hp = kart:GetAttribute(Config.HPAttr)
	local own = if isOwn(kart) then ownHud() else nil
	if typeof(hp) ~= "number" or kart:GetAttribute(Config.ActiveAttr) ~= true or not perceives(kart) then
		if view.gui then
			view.gui.Enabled = false
		end
		if own and own.root.Visible then
			own.root.Visible = false
		end
		if view.band ~= 0 then
			applyBand(kart, view, 0)
		end
		return
	end
	local frac = math.clamp(hp / Config.MaxHP, 0, 1)
	-- Always up while HP counts, full included: it is a readout you glance at, not a damage alert.
	if own then
		if view.gui then
			view.gui.Enabled = false
		end
		own.root.Visible = true
		if own.fill then
			own.fill.Size = UDim2.fromScale(frac, own.fill.Size.Y.Scale)
		end
		if own.label then
			own.label.Text = `{math.ceil(hp)}/{Config.MaxHP}`
		end
		view.lastFrac = frac
		local ownBand = bandOf(hp)
		if ownBand ~= view.band then
			applyBand(kart, view, ownBand)
		end
		return
	end
	local showBar = frac < 1 and frac > 0
	local fill = if showBar then ensureBar(kart, view) else nil
	if view.gui then
		view.gui.Enabled = showBar
	end
	if fill then
		fill.Size = UDim2.fromScale(frac, fill.Size.Y.Scale)
		local chunk = view.chunk
		if chunk and frac < view.lastFrac then
			chunk.Size = UDim2.fromScale(math.max(chunk.Size.X.Scale, view.lastFrac), chunk.Size.Y.Scale)
			task.delay(CHUNK_HOLD, function()
				if chunk.Parent and view.lastFrac == frac then
					UIAnim.tween(chunk, CHUNK_DRAIN, { Size = UDim2.fromScale(frac, chunk.Size.Y.Scale) })
				end
			end)
		elseif chunk then
			chunk.Size = UDim2.fromScale(frac, chunk.Size.Y.Scale)
		end
	end
	view.lastFrac = frac
	if showBar and view.label then
		view.label.Text = `{math.ceil(hp)}/{Config.MaxHP}`
	end
	local band = bandOf(hp)
	if band ~= view.band then
		applyBand(kart, view, band)
	end
end

local function onHit(kart: Model)
	local at = kart:GetAttribute(Config.HitAttr)
	local dir = kart:GetAttribute(Config.HitDirAttr)
	local amount = kart:GetAttribute(Config.HitAmountAttr)
	if typeof(at) ~= "number" or workspace:GetServerTimeNow() - at > STALE_SECONDS then
		return
	end
	if typeof(dir) == "Vector3" and typeof(amount) == "number" then
		ChassisTilt.jolt(kart, dir, math.clamp(amount / JOLT_FULL_DAMAGE, 0.2, 1))
	end
	local view = views[kart]
	local own = if isOwn(kart) then ownHud() else nil
	if own and own.root.Visible then
		UIAnim.punch(own.root, BAR_PUNCH)
	elseif view and view.shell and view.gui and view.gui.Enabled then
		UIAnim.punch(view.shell, BAR_PUNCH)
	end
end

-- A faint Shield bubble for as long as the health system's immunity lasts (after a roll or a wreck).
local function onImmune(kart: Model)
	local view = views[kart]
	local untilAt = kart:GetAttribute(IMMUNE_ATTR)
	local owner = kart:GetAttribute("OwnerUserId")
	if not view or typeof(untilAt) ~= "number" or typeof(owner) ~= "number" or untilAt <= view.shieldUntil
		or kart:GetAttribute("ShieldActive") == true or not perceives(kart) then
		return
	end
	local seconds = untilAt - workspace:GetServerTimeNow()
	local body = MatchScene.bodyOf(kart)
	if seconds < MIN_SHIELD_SECONDS or not body then
		return
	end
	view.shieldUntil = untilAt
	ShieldBubble.spawn(owner, kart, body, nil, seconds, Config.ShieldBubbleTransparency)
end

local function watch(kart: Model)
	views[kart] = { band = 0, missing = 0, effects = {}, hiddenWheels = {}, shieldUntil = 0, lastFrac = 1 }
	Conns.instance(kart, kart:GetAttributeChangedSignal(IMMUNE_ATTR):Connect(function()
		onImmune(kart)
	end))
	local function onChange()
		refresh(kart)
	end
	Conns.instance(kart, kart:GetAttributeChangedSignal(Config.HPAttr):Connect(onChange))
	Conns.instance(kart, kart:GetAttributeChangedSignal(Config.ActiveAttr):Connect(onChange))
	Conns.instance(kart, kart:GetAttributeChangedSignal(Config.HitAttr):Connect(function()
		onHit(kart)
	end))
	refresh(kart)
end

local function unwatch(kart: Model)
	local view = views[kart]
	views[kart] = nil
	if view and view.gui then
		view.gui:Destroy()
	end
end

function KartDamageController:Init() end

function KartDamageController:Start()
	MatchScene.observeKarts(watch, unwatch)
	localPlayer:GetAttributeChangedSignal(CAMERA_VIEW_ATTR):Connect(function()
		for kart, view in views do
			placeBar(kart, view)
		end
	end)
end

return KartDamageController
