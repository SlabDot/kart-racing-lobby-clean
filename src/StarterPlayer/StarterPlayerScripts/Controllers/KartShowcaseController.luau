--@title: KartShowcaseController
--[[@description:
	In-world kart showroom. Pressing Karts flies the camera into Workspace.ShopRoom, where the
	selected kart sits on the CENTER display stand and the previous/next karts sit on the side
	stands — a 3-up carousel that ‹ › rotates through the whole roster (wrapping in a circle). The
	overlay is a polished glass HUD (not a panel): garage header, kart name + rarity + animated
	stats, a Buy/Equip CTA, a colour-skin selector, and pagination dots. Everything is client-side
	(each player sees their own selection): real KartTemplate models are cloned onto the stands and
	the room's static display cars are hidden locally while open.

	Reads the replicated profile via DataController; talks to KartShopService (KartBuyRequest /
	KartSkin*Request) and KartService (KartEquipRequest). Opened by LobbyUIController's Karts
	button; closed by its own ✕.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local KartConfigs = require(Shared.Kart.Config.KartConfigs)
local KartShopConfig = require(Config.KartShopConfig)
local DataController = require(script.Parent.DataController)
local InteractionController = require(script.Parent.InteractionController)
local UIAnim = require(script.Parent:WaitForChild("Scripts"):WaitForChild("UIAnim"))
local UI = require(script.Parent:WaitForChild("Scripts"):WaitForChild("UI"))
local CameraKit = require(script.Parent:WaitForChild("Scripts"):WaitForChild("CameraKit"))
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
local RARITY_COLOR = {
	Common = Color3.fromRGB(150, 160, 178),
	Rare = Color3.fromRGB(90, 150, 245),
	Epic = Color3.fromRGB(180, 95, 245),
	Legendary = Color3.fromRGB(245, 190, 70),
}

local CAM_TWEEN = TweenInfo.new(0.75, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
local UI_TWEEN = TweenInfo.new(0.32, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
local STAT_TWEEN = TweenInfo.new(0.4, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
local SPIN_SPEED = 0.5
-- Showroom camera framing (tweak to taste): smaller BACK = closer; SIDE adds the 3/4 angle.
local CAM_BACK = 27
local CAM_UP = 5
local CAM_SIDE = 17
-- ShopRoom centre — used to stream the room in (it's far from spawn; with StreamingEnabled the
-- client doesn't replicate it until we ask).
local ROOM_FOCUS = Vector3.new(1755, -51, 223)
-- Cinematic feel: a tighter lens than the default 70, a dolly-in from behind, and a gentle idle
-- drift so the hero shot never feels static.
local CINEMATIC_FOV = 48
local DOLLY_BACK = CFrame.new(0, 2.5, 13) -- entry pose offset (camera space): up + behind the hero
local DRIFT_POS = 0.7 -- studs of idle sway
local DRIFT_ROT = math.rad(0.8) -- idle look sway

local roster: { any } = {}
local statMax = { Speed = 1, Accel = 1, Brake = 1 }
local templatesFolder: Folder? = nil

local stands: { left: any?, center: any?, right: any? } = {}
local camCF: CFrame? = nil
local holder: Folder

local index = 1
local mode = "karts" -- "karts" | "abilities"
local selectedSkin = "Default"
local open = false
local resolved = false
local live: { [string]: Model? } = {}
local centerBasePos: Vector3? = nil
local centerHalfHeight = 0 -- the center kart's S=1 half-height, so the spin can re-ground it when it scales
local centerRings: { BasePart } = {} -- the center stand's accent rings (pulsed in the spin loop)
local spinAngle = 0
local previewOffset = CFrame.identity -- set by AbilityLoadoutPanel so an ability preview can hop/move the kart despite the turntable spin
-- Some ability previews freeze the turntable + face the kart at the camera so a directional effect
-- (nitro/rockets/wall) reads head-on. holdTimer counts down; holdTarget is the camera-facing yaw.
local holdTimer = 0
local holdTarget = 0
local KART_FACE_OFFSET = 180 -- flip to 0 if the kart faces AWAY when a preview freezes it
-- A preview can dolly/shake the camera + flex the lens (camera-local) on top of the hero shot.
local camOffset = CFrame.identity
local camFovDelta = 0
local entryDone = false
local driftT = 0
local hiddenDecals: { [Instance]: number } = {}

local function wrapAngle(a: number): number
	return (a + math.pi) % (2 * math.pi) - math.pi
end

-- Freeze the turntable for `dur` seconds, easing the kart around to face the camera (so a preview
-- can be shown head-on). `yawOffsetDeg` rotates off head-on for a 3/4 view (e.g. BEWARE, so the wall
-- behind the kart swings into sight). Passed to AbilityLoadoutPanel as ctx.hold.
local function holdFacing(dur: number, yawOffsetDeg: number?)
	if not centerBasePos then
		return
	end
	local cam = workspace.CurrentCamera
	if not cam then
		return
	end
	local toCam = cam.CFrame.Position - centerBasePos
	local flat = Vector3.new(toCam.X, 0, toCam.Z)
	if flat.Magnitude < 0.1 then
		return
	end
	flat = flat.Unit
	local faceYaw = math.atan2(flat.Z, -flat.X) + math.rad(KART_FACE_OFFSET + (yawOffsetDeg or 0))
	holdTarget = spinAngle + wrapAngle(faceYaw - spinAngle)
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

local function ownsSkin(kartId: string, skinId: string): boolean
	local key = kartId .. ":" .. skinId
	local owned = DataController:Get("OwnedKartSkins")
	if type(owned) == "table" then
		for _, k in owned do
			if k == key then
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
	return ((i - 1) % #roster) + 1
end

local function currentKart()
	return roster[index]
end

-- SHOWROOM ------------------------------------------------------------------

local function resolveStands(): boolean
	local room = Workspace:FindFirstChild("ShopRoom")
	local holders = room and room:FindFirstChild("Kart Holders")
	if not holders then
		warn("[KartShowcase] Workspace.ShopRoom.'Kart Holders' not found")
		return false
	end
	local function resolve(folderName: string)
		local f = holders:FindFirstChild(folderName)
		local stand = f and f:FindFirstChild("Stand")
		if not stand then
			return nil
		end
		local car
		for _, c in f:GetChildren() do
			if c:IsA("Model") and c.Name ~= "Stand" then
				car = c
				break
			end
		end
		local scf, ssize = stand:GetBoundingBox()
		-- the accent rings authored on the stand (names vary: "ColorRing", "ColorRIng", "ColorRing Top")
		local rings = {}
		for _, d in f:GetDescendants() do
			if d:IsA("BasePart") then
				local n = d.Name:lower()
				if n:find("color") and n:find("ring") then
					table.insert(rings, d)
				end
			end
		end
		return {
			topY = scf.Y + ssize.Y / 2,
			anchorCF = if car then car:GetPivot() else scf,
			staticCar = car,
			rings = rings,
		}
	end
	stands.center = resolve("GreenKart")
	stands.left = resolve("GolfKart")
	stands.right = resolve("YellowKart")
	return stands.center ~= nil and stands.left ~= nil and stands.right ~= nil
end

local function computeCamera()
	local c = stands.center
	if not c then
		return
	end
	local focus = Vector3.new(c.anchorCF.X, c.topY + 3, c.anchorCF.Z)
	local camPos = focus + Vector3.new(-CAM_BACK, CAM_UP, -CAM_SIDE)
	camCF = CFrame.lookAt(camPos, focus + Vector3.new(0, -1, 0))
end

-- Lazily resolve once the room is actually streamed in (can't do it at Init — the room is far from
-- spawn and StreamingEnabled means it isn't replicated to the client yet).
local function ensureResolved(): boolean
	if resolved then
		return true
	end
	if resolveStands() then
		computeCamera()
		resolved = true
	end
	return resolved
end

local function setCarHidden(stand: any, hidden: boolean)
	if not (stand and stand.staticCar) then
		return
	end
	for _, d in stand.staticCar:GetDescendants() do
		if d:IsA("BasePart") then
			d.LocalTransparencyModifier = hidden and 1 or 0
		elseif d:IsA("Decal") or d:IsA("Texture") then
			if hidden then
				if hiddenDecals[d] == nil then
					hiddenDecals[d] = d.Transparency
				end
				d.Transparency = 1
			elseif hiddenDecals[d] ~= nil then
				d.Transparency = hiddenDecals[d]
				hiddenDecals[d] = nil
			end
		end
	end
end

local function placeKart(kartId: string, stand: any, skinId: string?): (Model?, Vector3?)
	if not (templatesFolder and stand) then
		return nil, nil
	end
	local tmpl = templatesFolder:FindFirstChild(kartId)
	if not (tmpl and tmpl:IsA("Model")) then
		return nil, nil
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
	local pos = Vector3.new(stand.anchorCF.X, stand.topY + size.Y / 2, stand.anchorCF.Z)
	model.WorldPivot = model:GetBoundingBox()
	-- +180° so the kart faces the viewer (the stands' authored orientation points away).
	model:PivotTo(CFrame.new(pos) * stand.anchorCF.Rotation * CFrame.Angles(0, math.rad(180), 0))
	return model, pos, size.Y / 2
end

local function clearLive()
	for k, m in live do
		if m then
			m:Destroy()
		end
		live[k] = nil
	end
	centerBasePos = nil
end

local function rarityColorFor(desc): Color3
	return (desc and (RARITY_COLOR[desc.Rarity] or RARITY_COLOR.Common)) or RARITY_COLOR.Common
end

-- Light the stand's accent rings in the kart's rarity colour.
local function tintRings(stand: any, color: Color3)
	if not (stand and stand.rings) then
		return
	end
	for _, r in stand.rings do
		r.Material = Enum.Material.Neon
		r.Color = color
		r.Transparency = 0
	end
end

local function renderAt(i: number)
	clearLive()
	index = wrap(i)
	local prev, cur, nxt = roster[wrap(index - 1)], currentKart(), roster[wrap(index + 1)]
	selectedSkin = equippedSkinOf(cur.Id)
	live.left = placeKart(prev.Id, stands.left, equippedSkinOf(prev.Id))
	live.right = placeKart(nxt.Id, stands.right, equippedSkinOf(nxt.Id))
	live.center, centerBasePos, centerHalfHeight = placeKart(cur.Id, stands.center, selectedSkin)
	tintRings(stands.left, rarityColorFor(prev))
	tintRings(stands.right, rarityColorFor(nxt))
	tintRings(stands.center, rarityColorFor(cur))
	centerRings = (stands.center and stands.center.rings) or {}
	spinAngle = 0
	previewOffset = CFrame.identity -- clear any leftover hop when cycling
end

local function replaceCenterSkin(skinId: string)
	if live.center then
		live.center:Destroy()
	end
	live.center, centerBasePos = placeKart(currentKart().Id, stands.center, skinId)
end

local function enterRoom()
	CameraKit.push() -- remember the lobby camera + lens for exitRoom
	entryDone = false
	driftT = 0
	if not camCF then
		return
	end
	-- Hard-cut to a pulled-back entry pose (no cross-map blur), then dolly into the hero shot with
	-- a tighter cinematic lens. The idle drift takes over once this lands.
	CameraKit.snapTo(camCF * DOLLY_BACK)
	local t = CameraKit.moveTo(camCF, CAM_TWEEN, CINEMATIC_FOV)
	if t then
		t.Completed:Once(function()
			if open then
				entryDone = true
			end
		end)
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

local function show(i: number)
	if #roster == 0 then
		return
	end
	renderAt(i)
	KartShowcaseController._refresh()
	if mode == "abilities" then
		AbilityLoadoutPanel.onKartChanged() -- re-preview the picked ability on the newly-cycled kart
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

local function makeSwatch(order: number, kartId: string, skinId: string, skinName: string, color: Color3, ownedKart: boolean)
	local isDefault = skinId == "Default"
	local owned = isDefault or ownsSkin(kartId, skinId)
	local equipped = equippedSkinOf(kartId) == skinId
	local selected = skinId == selectedSkin
	local price = if isDefault then 0 else (KartShopConfig.skinById(skinId) :: any).Price

	local cell = Instance.new("Frame")
	cell.Size = UDim2.fromOffset(44, 44)
	cell.BackgroundColor3 = color
	cell.LayoutOrder = order
	corner(cell, 12)
	gradient(cell, color:Lerp(Color3.new(1, 1, 1), 0.18), color:Lerp(Color3.new(0, 0, 0), 0.25), 90)
	local cs = stroke(cell, if selected then TEXT elseif equipped then GREEN else Color3.fromRGB(60, 66, 90), if selected or equipped then 3 else 1.5, 0)
	cell.Parent = skinStrip

	if not owned then
		local lockShade = Instance.new("Frame")
		lockShade.Size = UDim2.fromScale(1, 1)
		lockShade.BackgroundColor3 = INK
		lockShade.BackgroundTransparency = 0.45
		corner(lockShade, 12)
		lockShade.Parent = cell
		local tag = label(cell, `{price}`, UDim2.fromScale(1, 0.4), UDim2.fromScale(0, 0.58), Enum.Font.GothamBold, if coins() >= price then GOLD else RED)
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
		selectedSkin = skinId
		replaceCenterSkin(skinId)
		if ownedKart then
			if owned then
				Network:FireServer("KartSkinEquipRequest", kartId, skinId)
			elseif coins() >= price then
				Network:FireServer("KartSkinBuyRequest", kartId, skinId)
			end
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
	local rarity = RARITY_COLOR[desc.Rarity] or RARITY_COLOR.Common

	nameLabel.Text = desc.Name
	indexLabel.Text = `{index} / {#roster}`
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
	cardGlow = stroke(card, RARITY_COLOR.Common, 2.5, 0.1)
	pad(card, 18)

	-- left column: name / rarity / index
	nameLabel = label(card, "", UDim2.fromScale(0.46, 0.2), UDim2.fromScale(0, 0), Enum.Font.GothamBlack, TEXT)
	nameLabel.TextXAlignment = Enum.TextXAlignment.Left

	rarityBadge = Instance.new("Frame")
	rarityBadge.Size = UDim2.fromOffset(96, 22)
	rarityBadge.Position = UDim2.fromScale(0, 0.24)
	rarityBadge.BackgroundColor3 = RARITY_COLOR.Common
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
	enterRoom()
	for _, s in { stands.left, stands.center, stands.right } do
		setCarHidden(s, true)
	end
	show(index)
	screen.Enabled = true
	animateIn()
	UI.setHidden("showcase", true)
	AbilityLoadoutPanel.show(function()
		return live.center
	end, function(cf)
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
	UI.setHidden("showcase", false)
	InteractionController.notifyClosed()
	exitRoom()
	animateOut(function()
		if open then
			return -- re-opened during the fade
		end
		screen.Enabled = false
		clearLive()
		for _, s in { stands.left, stands.center, stands.right } do
			setCarHidden(s, false)
		end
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
	templatesFolder = ReplicatedStorage:WaitForChild("KartTemplates", 10) :: Folder?

	holder = Instance.new("Folder")
	holder.Name = "KartShowcaseLive"
	holder.Parent = Workspace

	-- resolveStands()/computeCamera() are deferred to Open() via ensureResolved(): the room is far
	-- from spawn and StreamingEnabled means it isn't replicated to the client at Init time.
	buildHUD()
end

function KartShowcaseController:Start()
	RunService.RenderStepped:Connect(function(dt)
		if not open then
			return
		end
		if live.center and centerBasePos then
			if holdTimer > 0 then
				holdTimer -= dt
				spinAngle += (holdTarget - spinAngle) * math.min(dt * 8, 1) -- ease to face the camera, hold
			else
				spinAngle += dt * SPIN_SPEED
			end
			-- re-ground as it scales (Giant grows below the stand / Mini floats above it otherwise)
			local groundedY = centerBasePos.Y + centerHalfHeight * (live.center:GetScale() - 1)
			local base = CFrame.new(centerBasePos.X, groundedY, centerBasePos.Z)
			live.center:PivotTo(base * CFrame.Angles(0, spinAngle, 0) * previewOffset)
		end
		-- breathing glow on the center stand's accent rings
		if #centerRings > 0 then
			local t = 0.12 + 0.16 * (0.5 + 0.5 * math.sin(spinAngle * 6))
			for _, r in centerRings do
				r.Transparency = t
			end
		end
		-- Gentle idle drift around the hero shot (only after the dolly-in lands, and never during
		-- the exit tween — gated on `open`/`entryDone` so CameraKit's pop isn't fought).
		if entryDone and camCF then
			driftT += dt
			local c = Workspace.CurrentCamera
			if c then
				c.CFrame = camCF
					* CFrame.new(math.sin(driftT * 0.5) * DRIFT_POS, math.sin(driftT * 0.37) * DRIFT_POS * 0.6, 0)
					* CFrame.Angles(math.sin(driftT * 0.37) * DRIFT_ROT, math.sin(driftT * 0.5) * DRIFT_ROT, 0)
						* camOffset
					c.FieldOfView = CINEMATIC_FOV + camFovDelta
			end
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
				replaceCenterSkin(selectedSkin)
				refresh()
			end
		end)
	end)
end

return KartShowcaseController
