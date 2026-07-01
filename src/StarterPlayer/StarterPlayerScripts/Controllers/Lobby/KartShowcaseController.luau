--@title: KartShowcaseController
--[[@description:
	In-world kart showroom. Pressing Karts flies the camera into Workspace.ShopRoom's aisle of
	stands (ShopRoom.Kart Holders.Stands). One kart is placed per stand, rarity-ordered down the
	aisle (Common → Mythic); the ‹ › arrows dolly the camera stand-to-stand. Each stand's LED rings
	(ColorRing / ColorRing Top neon) are tinted to its kart's rarity — Mythic cycles a rainbow. Only
	the focused kart is shown (neighbours ghosted) so the hero stand reads cleanly, and the kart can
	be drag-rotated with the cursor / finger. The overlay is a glass HUD: kart name + rarity +
	animated stats, a Buy/Equip CTA, a colour-skin selector, and pagination dots. Everything is
	client-side (each player sees their own selection).

	Reads the replicated profile via DataController; talks to KartShopService and KartService
	(KartEquipRequest). Opened by LobbyUIController's Karts button; closed by its own ✕.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local KartConfigs = require(Shared.Kart.Config.KartConfigs)
local KartShopConfig = require(Config.KartShopConfig)
local RarityConfig = require(Config.RarityConfig)
local DataController = require(script.Parent.Parent.DataController)
local InteractionController = require(script.Parent.Parent.InteractionController)
local UIAnim = require(script.Parent.Parent:WaitForChild("Scripts"):WaitForChild("UIAnim"))
local UI = require(script.Parent.Parent:WaitForChild("Scripts"):WaitForChild("UI"))
local CameraKit = require(script.Parent.Parent:WaitForChild("Scripts"):WaitForChild("CameraKit"))
local AbilityLoadoutPanel = require(script.Parent.AbilityLoadoutPanel)

local KartShowcaseController = {}

local player = Players.LocalPlayer

-- PALETTE -------------------------------------------------------------------
local INK = Color3.fromRGB(14, 16, 24) -- glass base
local INK2 = Color3.fromRGB(26, 30, 44)
local LINE = Color3.fromRGB(70, 80, 112)
local TEXT = Color3.fromRGB(236, 240, 250)
local SUBTLE = Color3.fromRGB(150, 158, 180)
local GOLD = Color3.fromRGB(245, 205, 90)
local GREEN = Color3.fromRGB(100, 215, 140)
local BLUE = Color3.fromRGB(90, 150, 250)
local CYAN = Color3.fromRGB(120, 220, 235)
local RED = Color3.fromRGB(225, 95, 95)

local CAM_TWEEN = TweenInfo.new(0.75, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
local UI_TWEEN = TweenInfo.new(0.32, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
local STAT_TWEEN = TweenInfo.new(0.4, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
local SPIN_SPEED = 0.5
-- Per-stand hero shot (camera sits on the aisle side and looks across at the stand): smaller
-- BACK = closer; SIDE pushes the camera toward the aisle centre for a 3/4 angle.
local CAM_BACK = 24
local CAM_UP = 5
local CAM_SIDE = 15
local AISLE_X = 1755 -- centre of the showroom aisle; stands flank it at ~1716 / ~1794
local KART_FACE_OFFSET = 0 -- yaw added so the kart faces the camera (flip 180 if it faces away)
-- Drag-to-rotate: studs of cursor travel -> one full turn.
local DRAG_TURN_PER_PX = math.rad(0.6)
-- ShopRoom centre — used to stream the room in (it's far from spawn; with StreamingEnabled the
-- client doesn't replicate it until we ask).
local ROOM_FOCUS = Vector3.new(1755, -51, 223)
-- Cinematic feel: a tighter lens than the default 70, a dolly-in from behind, and a gentle idle
-- drift so the hero shot never feels static.
local CINEMATIC_FOV = 44 -- tight-ish lens; neighbours are hidden so the focused kart dominates
local DOLLY_BACK = CFrame.new(0, 2.5, 13) -- entry pose offset (camera space): up + behind the hero
local DRIFT_POS = 0.7 -- studs of idle sway
local DRIFT_ROT = math.rad(0.8) -- idle look sway

type Pad = {
	model: Model,
	rarity: string,
	rainbow: boolean,
	center: Vector3, -- world point the kart's bbox-centre sits at (platform top)
	baseHalfHeight: number, -- S=1 half-height of the placed kart (re-ground on scale)
	faceYaw: number, -- base yaw so the kart faces this pad's camera (spin is added on top)
	camCF: CFrame, -- hero shot framing this pad
	neon: { BasePart }, -- LED parts tinted to the kart's rarity
	decals: { [Instance]: number }, -- platform car-image decals hidden while open
	kart: Model?,
}

local roster: { any } = {}
local statMax = { Speed = 1, Accel = 1, Brake = 1 }
local templatesFolder: Folder? = nil

local pads: { Pad } = {}
local lightGroups: { { z: number, neon: { BasePart } } } = {} -- wall/ambient lights, tinted by nearest pad
local holder: Folder

local index = 1
local mode = "karts" -- "karts" | "abilities"
local selectedSkin = "Default"
local open = false
local resolved = false

local spinAngle = 0
local previewOffset = CFrame.identity -- set by AbilityLoadoutPanel so an ability preview can hop/move the kart despite the turntable spin
-- Some ability previews freeze the turntable + face the kart at the camera so a directional effect
-- (nitro/rockets/wall) reads head-on. holdTimer counts down; holdTarget is the camera-facing yaw.
local holdTimer = 0
local holdTarget = 0
-- A preview can dolly/shake the camera + flex the lens (camera-local) on top of the hero shot.
local camOffset = CFrame.identity
local camFovDelta = 0
local entryDone = false

-- Drag-to-rotate state (mouse/touch); while dragging the auto-spin is suspended.
local dragging = false
local dragLastX = 0
local dragVel = 0
local rainbowT = 0
local driftT = 0

local function focusedPad(): Pad?
	return pads[index]
end
local function focusedKart(): Model?
	local p = pads[index]
	return p and p.kart
end

-- Freeze the turntable for `dur` seconds, easing the kart back to its head-on pose (a preview can
-- be shown facing the camera). The kart's base orientation (pad.faceYaw) already faces the camera,
-- so the spin only needs to ease toward `yawOffsetDeg` (0 = head-on; a few degrees = 3/4 view, e.g.
-- BEWARE so the wall behind the kart swings into sight). Passed to AbilityLoadoutPanel as ctx.hold.
local function holdFacing(dur: number, yawOffsetDeg: number?)
	-- Normalize the accumulated spin to [-pi, pi] so easing to head-on is a short turn, not a
	-- many-revolution unwind.
	spinAngle = (spinAngle + math.pi) % (2 * math.pi) - math.pi
	holdTarget = math.rad(yawOffsetDeg or 0)
	holdTimer = dur
end

-- Camera offset/lens driver for previews (camera-local CFrame + FOV delta). Passed as ctx.cam.
local function setCam(offset: CFrame?, fovDelta: number?)
	camOffset = offset or CFrame.identity
	camFovDelta = fovDelta or 0
end

-- UI refs (built in Init)
local screen: ScreenGui
local group: CanvasGroup
local card: Frame
local letterTop: Frame
local letterBot: Frame
local tabKarts: TextButton
local tabAbilities: TextButton
local nameLabel: TextLabel
local rarityBadge: Frame
local rarityText: TextLabel
local indexLabel: TextLabel
local cardGlow: UIStroke
local statBars: { [string]: Frame } = {}
local actionBtn: TextButton
local actionGrad: UIGradient
local coinsLabel: TextLabel
local skinStrip: ScrollingFrame
local dots: { Frame } = {}

-- DATA HELPERS --------------------------------------------------------------

local function coins(): number
	return tonumber(DataController:Get("Coins")) or 0
end

local function ownedKartSet(): { [string]: boolean }
	local set = {}
	local owned = DataController:Get("OwnedKarts")
	if type(owned) == "table" then
		for _, id in owned do
			set[id] = true
		end
	end
	return set
end

-- Skins are owned GLOBALLY (they drop from crates, not bought per-kart). A legacy "kartId:skinId"
-- entry still counts as owning that skin.
local function ownsSkin(skinId: string): boolean
	local owned = DataController:Get("OwnedKartSkins")
	if type(owned) == "table" then
		for _, k in owned do
			if k == skinId or (type(k) == "string" and k:match(":" .. skinId .. "$")) then
				return true
			end
		end
	end
	return false
end

local function equippedSkinOf(kartId: string): string
	local map = DataController:Get("EquippedKartSkins")
	if type(map) == "table" and type(map[kartId]) == "string" then
		return map[kartId]
	end
	return "Default"
end

local function wrap(i: number): number
	-- Only the first #roster pads hold a kart; cycling stays within those.
	local n = math.max(math.min(#pads, #roster), 1)
	return ((i - 1) % n) + 1
end

local function currentKart()
	return roster[index]
end

-- SHOWROOM ------------------------------------------------------------------

-- A stand's car-image platform: the ~22-stud MeshPart that carries the painted-on car decals.
-- We hide its decals and sit the real kart on top of it.
local function findPlatform(stand: Model): BasePart?
	local best: BasePart? = nil
	for _, d in stand:GetDescendants() do
		if d:IsA("BasePart") and d:FindFirstChildWhichIsA("Decal") then
			if not best or d.Size.X > best.Size.X then
				best = d
			end
		end
	end
	return best
end

local function collectNeon(root: Instance): { BasePart }
	local out = {}
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") and d.Material == Enum.Material.Neon then
			table.insert(out, d)
		end
	end
	return out
end

-- Hero shot for a stand: sit on the aisle side and look across at the kart (3/4 angle).
local function padCamera(center: Vector3): CFrame
	local side = if center.X >= AISLE_X then 1 else -1 -- right column vs left column
	local focus = center + Vector3.new(0, 1.5, 0)
	local camPos = focus + Vector3.new(-side * CAM_SIDE, CAM_UP, -CAM_BACK)
	return CFrame.lookAt(camPos, focus)
end

local function resolvePads(): boolean
	table.clear(pads)
	table.clear(lightGroups)
	-- Recursive: "Kart Holders" moved (now under Workspace."Kart Selecting"); find it wherever it lives.
	local holders = Workspace:FindFirstChild("Kart Holders", true)
	local standsFolder = holders and holders:FindFirstChild("Stands")
	if not standsFolder then
		warn("[KartShowcase] 'Kart Holders'.Stands not found — needs a Stands folder of Stand* models")
		return false
	end
	local raw: { { stand: Model, platform: BasePart } } = {}
	for _, s in standsFolder:GetChildren() do
		if s:IsA("Model") and s.Name:match("^Stand") then
			local platform = findPlatform(s)
			if platform then
				table.insert(raw, { stand = s, platform = platform })
			end
		end
	end
	-- Camera travels down the aisle: order by Z, then left column (low X) before right.
	table.sort(raw, function(a, b)
		local pa, pb = a.platform.Position, b.platform.Position
		if math.abs(pa.Z - pb.Z) > 1 then
			return pa.Z < pb.Z
		end
		return pa.X < pb.X
	end)
	for _, r in raw do
		local p = r.platform
		local center = Vector3.new(p.Position.X, p.Position.Y + p.Size.Y / 2, p.Position.Z)
		local camCF = padCamera(center)
		local toCam = Vector3.new(camCF.Position.X - center.X, 0, camCF.Position.Z - center.Z)
		local faceYaw = if toCam.Magnitude > 0.01 then math.atan2(toCam.X, toCam.Z) + math.rad(KART_FACE_OFFSET) else 0
		local decals: { [Instance]: number } = {}
		for _, d in p:GetChildren() do
			if d:IsA("Decal") or d:IsA("Texture") then
				decals[d] = (d :: any).Transparency
			end
		end
		table.insert(pads, {
			model = r.stand,
			rarity = "Common",
			rainbow = false,
			center = center,
			baseHalfHeight = 0,
			faceYaw = faceYaw,
			camCF = camCF,
			neon = collectNeon(r.stand),
			decals = decals,
			kart = nil,
		})
	end
	-- Ambient strip lights, grouped by Z so each pad can tint its nearest set ("lights inside
	-- the stands and such").
	local lightFolder = holders:FindFirstChild("Small Lights Limited")
	if lightFolder then
		for _, m in lightFolder:GetChildren() do
			local neon = collectNeon(m)
			if #neon > 0 then
				local ok, cf = pcall(function()
					return m:GetPivot().Position
				end)
				table.insert(lightGroups, { z = if ok then cf.Z else 0, neon = neon })
			end
		end
	end
	return #pads > 0
end

-- Lazily resolve once the room is actually streamed in (can't do it at Init — the room is far from
-- spawn and StreamingEnabled means it isn't replicated to the client yet).
local function ensureResolved(): boolean
	if resolved then
		return true
	end
	if resolvePads() then
		resolved = true
	end
	return resolved
end

local function setDecalsHidden(pad: Pad, hidden: boolean)
	for d, original in pad.decals do
		(d :: any).Transparency = if hidden then 1 else original
	end
end

local function placeKart(kartId: string, pad: Pad, skinId: string?): (Model?, number)
	if not templatesFolder then
		return nil, 0
	end
	local tmpl = templatesFolder:FindFirstChild(kartId)
	if not (tmpl and tmpl:IsA("Model")) then
		return nil, 0
	end
	local model = tmpl:Clone()
	for _, d in model:GetDescendants() do
		if d:IsA("Script") or d:IsA("LocalScript") or d:IsA("Humanoid") then
			d:Destroy()
		elseif d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
		end
	end
	model.PrimaryPart = nil
	KartShopConfig.applySkin(model, skinId)
	model.Parent = holder
	local _, size = model:GetBoundingBox()
	local pos = Vector3.new(pad.center.X, pad.center.Y + size.Y / 2, pad.center.Z)
	model.WorldPivot = CFrame.new(pos)
	-- Yaw so the kart's front faces this pad's camera (the spin loop adds spinAngle on top).
	model:PivotTo(CFrame.new(pos) * CFrame.Angles(0, pad.faceYaw, 0))
	return model, size.Y / 2
end

local function tintNeon(neon: { BasePart }, color: Color3)
	for _, r in neon do
		r.Color = color
	end
end

local function nearestLights(z: number): { BasePart }?
	local best: { BasePart }?, bestD = nil, math.huge
	for _, g in lightGroups do
		local d = math.abs(g.z - z)
		if d < bestD then
			bestD, best = d, g.neon
		end
	end
	return if bestD < 40 then best else nil
end

-- Place every kart (rarity-ordered) onto a stand and colour that stand's LEDs by its rarity.
local function buildShowroom()
	for i, pad in pads do
		if pad.kart then
			pad.kart:Destroy()
			pad.kart = nil
		end
		local desc = roster[i]
		if not desc then
			tintNeon(pad.neon, Color3.fromRGB(40, 44, 60)) -- empty stand: dim
			pad.rainbow = false
			continue
		end
		pad.rarity = desc.Rarity or "Common"
		pad.rainbow = RarityConfig.isRainbow(pad.rarity)
		pad.kart, pad.baseHalfHeight = placeKart(desc.Id, pad, equippedSkinOf(desc.Id))
		local color = RarityConfig.color(pad.rarity)
		tintNeon(pad.neon, color)
		local lights = nearestLights(pad.center.Z)
		if lights then
			tintNeon(lights, color)
		end
		setDecalsHidden(pad, true)
	end
end

local function clearShowroom()
	for _, pad in pads do
		if pad.kart then
			pad.kart:Destroy()
			pad.kart = nil
		end
		setDecalsHidden(pad, false)
	end
end

local function replaceFocusedSkin(skinId: string)
	local pad = focusedPad()
	if not pad then
		return
	end
	if pad.kart then
		pad.kart:Destroy()
	end
	pad.kart, pad.baseHalfHeight = placeKart(currentKart().Id, pad, skinId)
end

-- Show only the focused kart; ghost the rest so the hero stand reads cleanly (the LEDs stay lit
-- so every pad's rarity is still visible as the camera travels).
local function applyFocusVisibility()
	for i, pad in pads do
		if pad.kart then
			local hide = i ~= index
			for _, d in pad.kart:GetDescendants() do
				if d:IsA("BasePart") or d:IsA("Decal") or d:IsA("Texture") then
					(d :: any).LocalTransparencyModifier = if hide then 1 else 0
				end
			end
		end
	end
end

local function enterRoom()
	CameraKit.push() -- remember the lobby camera + lens for exitRoom
	entryDone = false
	driftT = 0
	local pad = focusedPad()
	if not pad then
		return
	end
	-- Hard-cut to a pulled-back entry pose (no cross-map blur), then dolly into the hero shot with
	-- a tighter cinematic lens. The idle drift takes over once this lands.
	CameraKit.snapTo(pad.camCF * DOLLY_BACK)
	local t = CameraKit.moveTo(pad.camCF, CAM_TWEEN, CINEMATIC_FOV)
	if t then
		t.Completed:Once(function()
			if open then
				entryDone = true
			end
		end)
	end
end

-- Glide the camera to the focused pad (used when the arrows change selection).
local function moveCameraToFocus()
	local pad = focusedPad()
	if not pad then
		return
	end
	entryDone = false
	local t = CameraKit.moveTo(pad.camCF, CAM_TWEEN, CINEMATIC_FOV)
	if t then
		t.Completed:Once(function()
			if open then
				entryDone = true
			end
		end)
	else
		entryDone = true
	end
end

local function exitRoom()
	entryDone = false
	CameraKit.pop(CAM_TWEEN) -- tween back to the lobby camera + restore its lens/type
end

-- UI BUILD HELPERS ----------------------------------------------------------

local function corner(inst: Instance, r: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, r)
	c.Parent = inst
	return c
end

local function stroke(inst: Instance, color: Color3, thickness: number, transparency: number?): UIStroke
	local s = Instance.new("UIStroke")
	s.Color = color
	s.Thickness = thickness
	s.Transparency = transparency or 0
	s.Parent = inst
	return s
end

local function gradient(inst: Instance, a: Color3, b: Color3, rot: number): UIGradient
	local g = Instance.new("UIGradient")
	g.Color = ColorSequence.new(a, b)
	g.Rotation = rot
	g.Parent = inst
	return g
end

local function pad(inst: Instance, p: number)
	local u = Instance.new("UIPadding")
	u.PaddingLeft = UDim.new(0, p)
	u.PaddingRight = UDim.new(0, p)
	u.PaddingTop = UDim.new(0, p)
	u.PaddingBottom = UDim.new(0, p)
	u.Parent = inst
end

local function label(parent: Instance, text: string, size: UDim2, pos: UDim2, font: Enum.Font, color: Color3): TextLabel
	local l = Instance.new("TextLabel")
	l.Size = size
	l.Position = pos
	l.BackgroundTransparency = 1
	l.Text = text
	l.TextColor3 = color
	l.TextScaled = true
	l.Font = font
	l.Parent = parent
	return l
end

-- A frosted glass panel.
local function glass(parent: Instance, size: UDim2, pos: UDim2, anchor: Vector2): Frame
	local f = Instance.new("Frame")
	f.Size = size
	f.Position = pos
	f.AnchorPoint = anchor
	f.BackgroundColor3 = INK
	f.BackgroundTransparency = 0.12
	corner(f, 16)
	gradient(f, Color3.fromRGB(40, 46, 66), INK, 90)
	stroke(f, LINE, 1.5, 0.2)
	f.Parent = parent
	return f
end

-- A circular glass icon button with hover/press feel.
local function iconButton(parent: Instance, glyph: string, size: UDim2, pos: UDim2, anchor: Vector2, onClick: () -> ()): TextButton
	local b = Instance.new("TextButton")
	b.Size = size
	b.Position = pos
	b.AnchorPoint = anchor
	b.BackgroundColor3 = INK
	b.BackgroundTransparency = 0.12
	b.Text = glyph
	b.TextScaled = true
	b.Font = Enum.Font.GothamBlack
	b.TextColor3 = TEXT
	b.AutoButtonColor = false
	corner(b, 200)
	stroke(b, LINE, 1.5, 0.2)
	pad(b, 8)
	b.Parent = parent
	UIAnim.bindButton(b)
	b.Activated:Connect(onClick)
	return b
end

-- INTERACTION ---------------------------------------------------------------

-- Focus a pad: glide the camera to it, reveal only its kart, reset the turntable, refresh HUD.
local function show(i: number)
	if #pads == 0 then
		return
	end
	index = wrap(i)
	local pad = focusedPad()
	if pad then
		selectedSkin = equippedSkinOf(currentKart().Id)
	end
	spinAngle = 0
	previewOffset = CFrame.identity
	dragVel = 0
	applyFocusVisibility()
	moveCameraToFocus()
	KartShowcaseController._refresh()
	if mode == "abilities" then
		AbilityLoadoutPanel.onKartChanged() -- re-preview the picked ability on the newly-focused kart
	end
end

local function setMode(m: string)
	mode = m
	local abilities = m == "abilities"
	if card then
		card.Visible = not abilities -- swap the kart card for the ability codex
	end
	AbilityLoadoutPanel.setMode(abilities)
	if tabKarts and tabAbilities then
		tabKarts.BackgroundColor3 = if abilities then INK else BLUE
		tabKarts.TextColor3 = if abilities then SUBTLE else INK
		tabAbilities.BackgroundColor3 = if abilities then BLUE else INK
		tabAbilities.TextColor3 = if abilities then INK else SUBTLE
	end
end

local function onAction()
	local desc = currentKart()
	if not desc then
		return
	end
	local kartId = desc.Id
	local owned = ownedKartSet()[kartId] == true
	if not owned then
		if coins() >= (KartShopConfig.priceOf(kartId) or math.huge) then
			Network:FireServer("KartBuyRequest", kartId)
		end
	elseif DataController:Get("EquippedKart") ~= kartId then
		Network:FireServer("KartEquipRequest", kartId)
	end
end

-- SKIN SWATCHES -------------------------------------------------------------

local function clearStrip()
	for _, c in skinStrip:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
end

-- Skins are unlocked from crates, not bought. Owned → tap to equip; locked → a padlock (no price).
local function makeSwatch(order: number, kartId: string, skinId: string, skinName: string, color: Color3, ownedKart: boolean)
	local isDefault = skinId == "Default"
	local owned = isDefault or ownsSkin(skinId)
	local equipped = equippedSkinOf(kartId) == skinId
	local selected = skinId == selectedSkin

	local cell = Instance.new("Frame")
	cell.Size = UDim2.fromOffset(44, 44)
	cell.BackgroundColor3 = color
	cell.LayoutOrder = order
	corner(cell, 12)
	gradient(cell, color:Lerp(Color3.new(1, 1, 1), 0.18), color:Lerp(Color3.new(0, 0, 0), 0.25), 90)
	stroke(cell, if selected then TEXT elseif equipped then GREEN else Color3.fromRGB(60, 66, 90), if selected or equipped then 3 else 1.5, 0)
	cell.Parent = skinStrip

	if not owned then
		local lockShade = Instance.new("Frame")
		lockShade.Size = UDim2.fromScale(1, 1)
		lockShade.BackgroundColor3 = INK
		lockShade.BackgroundTransparency = 0.4
		corner(lockShade, 12)
		lockShade.Parent = cell
		local tag = label(cell, "🔒", UDim2.fromScale(0.5, 0.5), UDim2.fromScale(0.25, 0.25), Enum.Font.GothamBold, Color3.fromRGB(210, 214, 230))
		tag.ZIndex = 2
	elseif equipped then
		local check = label(cell, "✓", UDim2.fromScale(0.5, 0.5), UDim2.fromScale(0.25, 0.25), Enum.Font.GothamBlack, Color3.new(1, 1, 1))
		check.ZIndex = 2
	end

	local hit = Instance.new("TextButton")
	hit.Size = UDim2.fromScale(1, 1)
	hit.BackgroundTransparency = 1
	hit.Text = ""
	hit.ZIndex = 3
	hit.Parent = cell
	UIAnim.bindButton(hit)
	hit.Activated:Connect(function()
		if not owned then
			return -- locked skins come from crates; nothing to buy here
		end
		selectedSkin = skinId
		replaceFocusedSkin(skinId)
		applyFocusVisibility()
		if ownedKart then
			Network:FireServer("KartSkinEquipRequest", kartId, skinId)
		end
		KartShowcaseController._refresh()
	end)
end

-- REFRESH -------------------------------------------------------------------

local function setStat(name: string, value: number, max: number)
	local bar = statBars[name]
	if not bar then
		return
	end
	local fill = bar:FindFirstChild("Fill")
	local val = bar:FindFirstChild("Val")
	if fill and fill:IsA("Frame") then
		TweenService:Create(fill, STAT_TWEEN, { Size = UDim2.fromScale(math.clamp(value / math.max(max, 1), 0.05, 1), 1) }):Play()
	end
	if val and val:IsA("TextLabel") then
		val.Text = tostring(math.floor(value))
	end
end

local function refresh()
	local desc = currentKart()
	if not desc then
		return
	end
	local kartId = desc.Id
	local owned = ownedKartSet()[kartId] == true
	local equipped = DataController:Get("EquippedKart") == kartId
	local rarity = RarityConfig.color(desc.Rarity)

	nameLabel.Text = desc.Name
	indexLabel.Text = `{index} / {wrap(#roster)}`
	coinsLabel.Text = tostring(coins())
	cardGlow.Color = rarity

	if owned then
		rarityText.Text = string.upper(desc.Rarity)
		rarityBadge.BackgroundColor3 = rarity
		rarityText.TextColor3 = INK
	else
		rarityText.Text = "🔒 LOCKED"
		rarityBadge.BackgroundColor3 = Color3.fromRGB(60, 50, 50)
		rarityText.TextColor3 = Color3.fromRGB(230, 180, 180)
	end

	setStat("Speed", desc.BaseTopSpeed, statMax.Speed)
	setStat("Accel", desc.BaseAccel, statMax.Accel)
	setStat("Brake", desc.BrakeAccel, statMax.Brake)

	if not owned then
		local price = KartShopConfig.priceOf(kartId) or 0
		local can = coins() >= price
		actionBtn.Text = `BUY · {price} ⚡`
		actionGrad.Color = if can then ColorSequence.new(GOLD, Color3.fromRGB(220, 160, 60)) else ColorSequence.new(Color3.fromRGB(70, 64, 46))
		actionBtn.TextColor3 = if can then INK else SUBTLE
	elseif equipped then
		actionBtn.Text = "EQUIPPED ✓"
		actionGrad.Color = ColorSequence.new(GREEN, Color3.fromRGB(70, 165, 110))
		actionBtn.TextColor3 = INK
	else
		actionBtn.Text = "EQUIP"
		actionGrad.Color = ColorSequence.new(CYAN, BLUE)
		actionBtn.TextColor3 = INK
	end

	clearStrip()
	makeSwatch(0, kartId, "Default", "Default", Color3.fromRGB(150, 152, 162), owned)
	for i, skin in KartShopConfig.Skins do
		makeSwatch(i, kartId, skin.Id, skin.Name, skin.Color, owned)
	end
	skinStrip.CanvasSize = UDim2.fromOffset((#KartShopConfig.Skins + 1) * 52, 0)

	for i, dot in dots do
		local on = i == index
		TweenService:Create(dot, UI_TWEEN, {
			Size = if on then UDim2.fromOffset(22, 8) else UDim2.fromOffset(8, 8),
			BackgroundColor3 = if on then rarity else Color3.fromRGB(80, 88, 110),
		}):Play()
	end
end
KartShowcaseController._refresh = refresh

-- BUILD HUD -----------------------------------------------------------------

local function buildHUD()
	screen = Instance.new("ScreenGui")
	screen.Name = "KartShowcase"
	screen.ResetOnSpawn = false
	screen.IgnoreGuiInset = true
	screen.DisplayOrder = 8
	screen.Enabled = false
	screen.Parent = player:WaitForChild("PlayerGui")

	group = Instance.new("CanvasGroup")
	group.Size = UDim2.fromScale(1, 1)
	group.BackgroundTransparency = 1
	group.GroupTransparency = 1
	group.Parent = screen

	-- cinematic edge gradients so HUD text reads over the 3D scene
	local topShade = Instance.new("Frame")
	topShade.Size = UDim2.fromScale(1, 0.22)
	topShade.BackgroundColor3 = Color3.new(0, 0, 0)
	topShade.BorderSizePixel = 0
	topShade.Parent = group
	local tg = Instance.new("UIGradient")
	tg.Rotation = 90
	tg.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.35),
		NumberSequenceKeypoint.new(1, 1),
	})
	tg.Parent = topShade
	local botShade = topShade:Clone()
	botShade.AnchorPoint = Vector2.new(0, 1)
	botShade.Position = UDim2.fromScale(0, 1)
	botShade.Size = UDim2.fromScale(1, 0.4)
	botShade.UIGradient.Rotation = 270
	botShade.Parent = group

	-- cinematic letterbox bars (slide in via animateIn)
	letterTop = Instance.new("Frame")
	letterTop.Size = UDim2.fromScale(1, 0.07)
	letterTop.Position = UDim2.fromScale(0, -0.07)
	letterTop.BackgroundColor3 = Color3.new(0, 0, 0)
	letterTop.BorderSizePixel = 0
	letterTop.Active = false -- don't intercept clicks meant for the card/buttons
	letterTop.Parent = group
	letterBot = letterTop:Clone()
	letterBot.AnchorPoint = Vector2.new(0, 1)
	letterBot.Position = UDim2.fromScale(0, 1.07)
	letterBot.Parent = group

	-- header
	local title = label(group, "GARAGE", UDim2.fromScale(0.22, 0.05), UDim2.fromScale(0.5, 0.05), Enum.Font.GothamBlack, TEXT)
	title.AnchorPoint = Vector2.new(0.5, 0)
	label(group, "SELECT YOUR LOADOUT", UDim2.fromScale(0.3, 0.022), UDim2.fromScale(0.5, 0.115), Enum.Font.GothamMedium, SUBTLE).AnchorPoint =
		Vector2.new(0.5, 0)

	-- KARTS / ABILITIES tabs
	local function tabButton(text: string, xScale: number, m: string): TextButton
		local b = Instance.new("TextButton")
		b.AnchorPoint = Vector2.new(0.5, 0)
		b.Size = UDim2.fromOffset(124, 30)
		b.Position = UDim2.fromScale(xScale, 0.15)
		b.BackgroundColor3 = INK
		b.Text = text
		b.TextScaled = true
		b.Font = Enum.Font.GothamBlack
		b.TextColor3 = SUBTLE
		b.AutoButtonColor = false
		corner(b, 10)
		local pd = Instance.new("UIPadding")
		pd.PaddingTop = UDim.new(0, 7)
		pd.PaddingBottom = UDim.new(0, 7)
		pd.Parent = b
		b.Parent = group
		UIAnim.bindButton(b)
		b.Activated:Connect(function()
			setMode(m)
		end)
		return b
	end
	tabKarts = tabButton("KARTS", 0.45, "karts")
	tabAbilities = tabButton("ABILITIES", 0.55, "abilities")

	-- coins pill
	local coinPill = glass(group, UDim2.fromOffset(124, 38), UDim2.fromScale(0.02, 0.04), Vector2.new(0, 0))
	label(coinPill, "⚡", UDim2.fromScale(0.22, 0.6), UDim2.fromScale(0.06, 0.2), Enum.Font.GothamBlack, GOLD)
	coinsLabel = label(coinPill, "0", UDim2.fromScale(0.6, 0.6), UDim2.fromScale(0.32, 0.2), Enum.Font.GothamBold, GOLD)
	coinsLabel.TextXAlignment = Enum.TextXAlignment.Left

	-- close
	iconButton(group, "✕", UDim2.fromOffset(38, 38), UDim2.fromScale(0.98, 0.04), Vector2.new(1, 0), function()
		KartShowcaseController.Close()
	end)

	-- nav arrows
	iconButton(group, "‹", UDim2.fromOffset(50, 50), UDim2.fromScale(0.05, 0.45), Vector2.new(0.5, 0.5), function()
		show(index - 1)
	end)
	iconButton(group, "›", UDim2.fromOffset(50, 50), UDim2.fromScale(0.95, 0.45), Vector2.new(0.5, 0.5), function()
		show(index + 1)
	end)

	-- pagination dots
	local dotRow = Instance.new("Frame")
	dotRow.AnchorPoint = Vector2.new(0.5, 1)
	dotRow.Size = UDim2.fromScale(0.4, 0.02)
	dotRow.Position = UDim2.fromScale(0.5, 0.7)
	dotRow.BackgroundTransparency = 1
	dotRow.Parent = group
	local dotLayout = Instance.new("UIListLayout")
	dotLayout.FillDirection = Enum.FillDirection.Horizontal
	dotLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	dotLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	dotLayout.Padding = UDim.new(0, 7)
	dotLayout.Parent = dotRow
	for i = 1, #roster do
		local d = Instance.new("Frame")
		d.Size = UDim2.fromOffset(8, 8)
		d.BackgroundColor3 = Color3.fromRGB(80, 88, 110)
		d.LayoutOrder = i
		corner(d, 4)
		d.Parent = dotRow
		dots[i] = d
	end

	-- bottom card
	card = glass(group, UDim2.fromScale(0.46, 0.22), UDim2.fromScale(0.5, 0.975), Vector2.new(0.5, 1))
	card.BackgroundTransparency = 0.08
	cardGlow = stroke(card, RarityConfig.color("Common"), 2.5, 0.1)
	pad(card, 18)

	-- left column: name / rarity / index
	nameLabel = label(card, "", UDim2.fromScale(0.46, 0.2), UDim2.fromScale(0, 0), Enum.Font.GothamBlack, TEXT)
	nameLabel.TextXAlignment = Enum.TextXAlignment.Left

	rarityBadge = Instance.new("Frame")
	rarityBadge.Size = UDim2.fromOffset(96, 22)
	rarityBadge.Position = UDim2.fromScale(0, 0.24)
	rarityBadge.BackgroundColor3 = RarityConfig.color("Common")
	corner(rarityBadge, 13)
	rarityBadge.Parent = card
	rarityText = label(rarityBadge, "", UDim2.fromScale(0.86, 0.6), UDim2.fromScale(0.07, 0.2), Enum.Font.GothamBold, INK)

	indexLabel = label(card, "", UDim2.fromScale(0.16, 0.07), UDim2.fromScale(0.3, 0.255), Enum.Font.GothamBold, SUBTLE)
	indexLabel.TextXAlignment = Enum.TextXAlignment.Left

	-- left column: stat bars
	local statDisplay = { { "Speed", "TOP SPEED" }, { "Accel", "ACCEL" }, { "Brake", "BRAKING" } }
	for i, pair in statDisplay do
		local key, disp = pair[1], pair[2]
		local row = Instance.new("Frame")
		row.Size = UDim2.fromScale(0.46, 0.13)
		row.Position = UDim2.fromScale(0, 0.46 + (i - 1) * 0.17)
		row.BackgroundTransparency = 1
		row.Parent = card
		label(row, disp, UDim2.fromScale(0.32, 1), UDim2.fromScale(0, 0), Enum.Font.GothamBold, SUBTLE).TextXAlignment = Enum.TextXAlignment.Left
		local track = Instance.new("Frame")
		track.Size = UDim2.fromScale(0.55, 0.42)
		track.Position = UDim2.fromScale(0.32, 0.29)
		track.BackgroundColor3 = INK2
		corner(track, 8)
		track.Parent = row
		local fill = Instance.new("Frame")
		fill.Name = "Fill"
		fill.Size = UDim2.fromScale(0.05, 1)
		fill.BackgroundColor3 = BLUE
		corner(fill, 8)
		gradient(fill, CYAN, BLUE, 0)
		fill.Parent = track
		local val = label(row, "0", UDim2.fromScale(0.1, 1), UDim2.fromScale(0.89, 0), Enum.Font.GothamBold, TEXT)
		val.Name = "Val"
		statBars[key] = row
	end

	-- right column: action button
	actionBtn = Instance.new("TextButton")
	actionBtn.AnchorPoint = Vector2.new(1, 0)
	actionBtn.Size = UDim2.fromScale(0.48, 0.32)
	actionBtn.Position = UDim2.fromScale(1, 0)
	actionBtn.BackgroundColor3 = Color3.new(1, 1, 1)
	actionBtn.Text = "EQUIP"
	actionBtn.TextScaled = true
	actionBtn.Font = Enum.Font.GothamBlack
	actionBtn.TextColor3 = INK
	actionBtn.AutoButtonColor = false
	corner(actionBtn, 14)
	actionGrad = gradient(actionBtn, CYAN, BLUE, 90)
	actionBtn.Parent = card
	local btnPad = Instance.new("UIPadding")
	btnPad.PaddingTop = UDim.new(0, 10)
	btnPad.PaddingBottom = UDim.new(0, 10)
	btnPad.Parent = actionBtn
	UIAnim.bindButton(actionBtn)
	actionBtn.Activated:Connect(onAction)

	-- right column: skin strip
	label(card, "SKINS", UDim2.fromScale(0.2, 0.07), UDim2.fromScale(0.52, 0.44), Enum.Font.GothamBold, SUBTLE).TextXAlignment =
		Enum.TextXAlignment.Left
	skinStrip = Instance.new("ScrollingFrame")
	skinStrip.AnchorPoint = Vector2.new(1, 1)
	skinStrip.Size = UDim2.fromScale(0.48, 0.42)
	skinStrip.Position = UDim2.fromScale(1, 1)
	skinStrip.BackgroundTransparency = 1
	skinStrip.BorderSizePixel = 0
	skinStrip.ScrollingDirection = Enum.ScrollingDirection.X
	skinStrip.ScrollBarThickness = 4
	skinStrip.ScrollBarImageColor3 = LINE
	skinStrip.CanvasSize = UDim2.new()
	skinStrip.Parent = card
	local stripLayout = Instance.new("UIListLayout")
	stripLayout.FillDirection = Enum.FillDirection.Horizontal
	stripLayout.Padding = UDim.new(0, 8)
	stripLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	stripLayout.SortOrder = Enum.SortOrder.LayoutOrder
	stripLayout.Parent = skinStrip
end

-- OPEN/CLOSE ANIMATION ------------------------------------------------------

local function animateIn()
	group.GroupTransparency = 1
	card.Position = UDim2.fromScale(0.5, 1.08)
	letterTop.Position = UDim2.fromScale(0, -0.07)
	letterBot.Position = UDim2.fromScale(0, 1.07)
	TweenService:Create(group, UI_TWEEN, { GroupTransparency = 0 }):Play()
	TweenService:Create(card, UI_TWEEN, { Position = UDim2.fromScale(0.5, 0.975) }):Play()
	TweenService:Create(letterTop, UI_TWEEN, { Position = UDim2.fromScale(0, 0) }):Play()
	TweenService:Create(letterBot, UI_TWEEN, { Position = UDim2.fromScale(0, 1) }):Play()
end

local function animateOut(onDone: () -> ())
	local t = TweenService:Create(group, UI_TWEEN, { GroupTransparency = 1 })
	TweenService:Create(card, UI_TWEEN, { Position = UDim2.fromScale(0.5, 1.08) }):Play()
	TweenService:Create(letterTop, UI_TWEEN, { Position = UDim2.fromScale(0, -0.07) }):Play()
	TweenService:Create(letterBot, UI_TWEEN, { Position = UDim2.fromScale(0, 1.07) }):Play()
	t.Completed:Once(onDone)
	t:Play()
end

-- LIFECYCLE -----------------------------------------------------------------

function KartShowcaseController.Open()
	if open then
		return
	end
	open = true
	-- Force the showroom to stream in before we read its stands (it's far from spawn).
	pcall(function()
		player:RequestStreamAroundAsync(ROOM_FOCUS, 6)
	end)
	if not ensureResolved() then
		open = false
		warn("[KartShowcase] Open: ShopRoom didn't stream in (stands unresolved)")
		return
	end
	index = wrap(index)
	buildShowroom() -- place every kart on its stand + colour the LEDs by rarity
	applyFocusVisibility() -- reveal only the focused kart
	enterRoom()
	show(index)
	screen.Enabled = true
	animateIn()
	UI.setContext("showcase", true)
	AbilityLoadoutPanel.show(focusedKart, function(cf)
		previewOffset = cf or CFrame.identity
	end, holdFacing, setCam)
	setMode("karts") -- default to the kart tab each open
end

function KartShowcaseController.Close()
	if not open then
		return
	end
	open = false
	previewOffset = CFrame.identity
	holdTimer = 0
	setCam(nil, nil) -- snap the lens back so a reopen starts on the clean hero shot
	AbilityLoadoutPanel.hide()
	UI.setContext("showcase", false)
	InteractionController.notifyClosed()
	exitRoom()
	animateOut(function()
		if open then
			return -- re-opened during the fade
		end
		screen.Enabled = false
		clearShowroom()
	end)
end

function KartShowcaseController.IsOpen(): boolean
	return open
end

function KartShowcaseController:Init()
	for _, desc in KartConfigs.allDescriptors() do
		if desc.Id:match("^Kart%d+$") then
			table.insert(roster, desc)
			statMax.Speed = math.max(statMax.Speed, desc.BaseTopSpeed)
			statMax.Accel = math.max(statMax.Accel, desc.BaseAccel)
			statMax.Brake = math.max(statMax.Brake, desc.BrakeAccel)
		end
	end
	-- Order by rarity ascending (Common -> Mythic), then by Id, so the aisle reads low-to-high.
	table.sort(roster, function(a, b)
		local ra, rb = RarityConfig.rank(a.Rarity), RarityConfig.rank(b.Rarity)
		if ra ~= rb then
			return ra < rb
		end
		return a.Id < b.Id
	end)
	templatesFolder = ReplicatedStorage:WaitForChild("KartTemplates", 10) :: Folder?

	holder = Instance.new("Folder")
	holder.Name = "KartShowcaseLive"
	holder.Parent = Workspace

	-- resolvePads() is deferred to Open() via ensureResolved(): the room is far from spawn and
	-- StreamingEnabled means it isn't replicated to the client at Init time.
	buildHUD()
end

function KartShowcaseController:Start()
	RunService.RenderStepped:Connect(function(dt)
		if not open then
			return
		end
		rainbowT += dt
		local pad = focusedPad()
		if pad and pad.kart then
			if dragging then
				-- spin is driven by the cursor; nothing to add here
			elseif holdTimer > 0 then
				holdTimer -= dt
				spinAngle += (holdTarget - spinAngle) * math.min(dt * 8, 1) -- ease to face the camera, hold
			else
				spinAngle += dt * SPIN_SPEED + dragVel -- carry any drag momentum
				dragVel *= 0.9
			end
			-- re-ground as it scales (Giant grows below the stand / Mini floats above it otherwise)
			local groundedY = pad.center.Y + pad.baseHalfHeight * (pad.kart:GetScale() - 1)
			local base = CFrame.new(pad.center.X, groundedY, pad.center.Z)
			pad.kart:PivotTo(base * CFrame.Angles(0, pad.faceYaw + spinAngle, 0) * previewOffset)
		end
		-- Mythic stands cycle a rainbow; other pads stay on their flat rarity colour.
		for _, p in pads do
			if p.rainbow then
				tintNeon(p.neon, RarityConfig.rainbowColor(rainbowT))
			end
		end
		-- Gentle idle drift around the hero shot (only after the dolly-in lands, and never during
		-- the exit tween — gated on `open`/`entryDone` so CameraKit's pop isn't fought).
		if entryDone and pad then
			driftT += dt
			local c = Workspace.CurrentCamera
			if c then
				c.CFrame = pad.camCF
					* CFrame.new(math.sin(driftT * 0.5) * DRIFT_POS, math.sin(driftT * 0.37) * DRIFT_POS * 0.6, 0)
					* CFrame.Angles(math.sin(driftT * 0.37) * DRIFT_ROT, math.sin(driftT * 0.5) * DRIFT_ROT, 0)
						* camOffset
					c.FieldOfView = CINEMATIC_FOV + camFovDelta
			end
		end
	end)

	-- Drag-to-rotate: click/touch the 3D view and drag to spin the focused kart. `gameProcessed`
	-- is true when the input landed on the HUD, so buttons/arrows aren't hijacked.
	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if not open or gameProcessed then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			dragLastX = input.Position.X
			dragVel = 0
		end
	end)
	UserInputService.InputChanged:Connect(function(input)
		if not open or not dragging then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
			local d = input.Position.X - dragLastX
			dragLastX = input.Position.X
			local turn = -d * DRAG_TURN_PER_PX
			spinAngle += turn
			dragVel = turn -- momentum carried after release
			holdTimer = 0 -- the user has taken control; drop any face-hold
		end
	end)
	UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = false
		end
	end)

	local function refreshIfOpen()
		if open then
			refresh()
		end
	end
	DataController:OnReady(function()
		DataController:OnChange("Coins", refreshIfOpen)
		DataController:OnChange("OwnedKarts", refreshIfOpen)
		DataController:OnChange("EquippedKart", refreshIfOpen)
		DataController:OnChange("OwnedKartSkins", refreshIfOpen)
		DataController:OnChange("EquippedKartSkins", function()
			if open then
				selectedSkin = equippedSkinOf(currentKart().Id)
				replaceFocusedSkin(selectedSkin)
				applyFocusVisibility()
				refresh()
			end
		end)
	end)
end

return KartShowcaseController
