--@title: KartShowcaseController
--[[@description:
	In-world kart showroom. Pressing Karts flies the camera into Workspace.Garage.Podium — a ring of
	podiums (Podium1..N) with the single top-rarity "legendary" kart on the centre piece
	(Podium Legendary). One kart sits per podium in rarity order; the camera orbits from the ring
	centre and looks OUTWARD at the focused podium, and the ‹ › arrows spin it podium-to-podium. Any
	neon on a podium is tinted to its kart's rarity — Mythic cycles a rainbow. Only the focused kart
	is shown (neighbours ghosted) so the hero podium reads cleanly, and the kart can be drag-rotated
	with the cursor / finger. The overlay is a glass HUD: kart name + rarity + animated stats, a
	Buy/Equip CTA, a colour-skin selector, and pagination dots. Everything is client-side (each
	player sees their own selection).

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
local KartSkinConfig = require(Config.KartSkinConfig)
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
-- Per-podium hero shot: the camera sits on the ring's INNER side (toward the centre), offset
-- sideways for a 3/4 angle, and looks across at the kart. Smaller BACK = closer; SIDE swings the
-- angle; the centre (legendary) piece pulls back a touch further.
local CAM_BACK = 25
local CAM_SIDE = 11
local CAM_UP = 6
local CAM_BACK_CENTER = 32
-- Reveal: on open each podium's Upper Part (+ its kart) starts RISE_DROP studs down and rises to
-- rest over RISE_TIME with a small overshoot + settling spin, staggered around the ring for a cascade.
local RISE_DROP = -12
local RISE_TIME = 0.55
local SWITCH_RISE_TIME = 1.5 -- pop when switching karts (the open cascade keeps RISE_TIME)
local RISE_STAGGER = 0.05 -- per-podium delay (ring order) for the cascade; 0 = all together
local REVEAL_SPIN = 40 -- degrees the platform+kart spin as they settle
-- Drag-to-rotate: studs of cursor travel -> one full turn.
local DRAG_TURN_PER_PX = math.rad(0.6)
-- Garage podium-ring centre — used to stream the garage in (it's far from spawn; with
-- StreamingEnabled the client doesn't replicate it until we ask) and as the orbit centre.
local ROOM_FOCUS = Vector3.new(731.5, 200, 2401)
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
	center: Vector3, -- world point the kart sits on (Kart Spawn X/Z, Upper Part top Y) at rest
	baseHalfHeight: number, -- S=1 half-height of the placed kart (re-ground on scale)
	centerOffXZ: Vector3?, -- pivot→bbox-centre offset in the pivot's frame; keeps the VISIBLE kart centred as it spins
	faceYaw: number, -- base yaw so the kart faces this pad's camera (spin is added on top)
	yawFix: number, -- per-template correction: the Body's forward yaw within the model's baked pivot frame

	camCF: CFrame, -- hero shot framing this pad
	neon: { BasePart }, -- LED parts tinted to the kart's rarity
	decals: { [Instance]: number }, -- platform car-image decals hidden while open
	kart: Model?,
	upper: Model?, -- the podium's "Upper Part" (the disc that rises on the reveal)
	upperOrigCF: CFrame?, -- Upper Part's resting pivot (restored after the reveal)
	riseOffset: number, -- current reveal Y offset (RISE_DROP..0), applied to kart + Upper Part
	riseYaw: number, -- current reveal yaw, eased to 0
	riseStart: number?, -- os.clock() this pad's rise began (nil = at rest); staggered on open, refired on switch
	riseDur: number?, -- seconds for this pad's current rise (open cascade uses RISE_TIME, a switch is faster)
}

local roster: { any } = {}
local statMax = { Speed = 1, Accel = 1, Brake = 1 }
local templatesFolder: Folder? = nil

local pads: { Pad } = {}
local lightGroups: { { z: number, neon: { BasePart } } } = {} -- wall/ambient lights, tinted by nearest pad
local holder: Folder

local index = 1
local mode = "karts" -- "karts" | "abilities"
local selectedSkin = "Default" -- focused kart's previewed PAINT
local selectedModelSkin = "Default" -- focused kart's previewed MODEL skin
local subMode = "karts" -- lower pane on the KARTS tab: "karts" (stats) | "paint" (colours) | "skins" (model swaps)
local open = false
local resolved = false

-- Ease-out with a small overshoot (the platform pops just past rest, then settles) — the "coming up" feel.
local function easeOutBack(t: number): number
	local c1 = 1.70158
	local c3 = c1 + 1
	local u = t - 1
	return 1 + c3 * u * u * u + c1 * u * u
end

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
local skinStrip: ScrollingFrame -- bottom bar: paint/skin picker (shown in PAINT/SKINS mode)
local kartScroll: ScrollingFrame -- bottom bar: kart chooser tiles (shown in KART mode)
local statsPane: Frame
local railFrame: Frame -- left-edge KART/PAINT/SKINS menu (hidden on the ABILITIES tab)
local railKart: TextButton
local railPaint: TextButton
local railSkins: TextButton
local kartTiles: { [number]: { btn: TextButton, stroke: UIStroke, rarity: Color3 } } = {} -- bottom chooser rail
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

-- MODEL skins (full model swap) — owned globally, equipped per kart. Mirrors the paint helpers above.
local function ownsModelSkin(skinId: string): boolean
	local owned = DataController:Get("OwnedKartModelSkins")
	if type(owned) == "table" then
		for _, k in owned do
			if k == skinId then
				return true
			end
		end
	end
	return false
end

local function equippedModelSkinOf(kartId: string): string
	local map = DataController:Get("EquippedKartModelSkins")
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

local function collectNeon(root: Instance): { BasePart }
	local out = {}
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") and d.Material == Enum.Material.Neon then
			table.insert(out, d)
		end
	end
	return out
end

-- Hero shot for a podium: the camera sits `back` studs on the ring's INNER side of the podium
-- (toward the centre) and `CAM_SIDE` studs along the tangent for a 3/4 angle, aimed at the kart.
-- `outward` is the flat unit direction from the ring centre to this podium (for the centre piece, a
-- chosen entrance-facing direction). The kart faces inward, so this looks across its front + flank.
local function podiumCamera(center: Vector3, outward: Vector3, back: number): CFrame
	local tangent = outward:Cross(Vector3.yAxis)
	tangent = if tangent.Magnitude > 1e-3 then tangent.Unit else Vector3.xAxis
	-- Aim at the kart body (it sits ~3 studs above the platform top), not the platform itself.
	local focus = center + Vector3.new(0, 3, 0)
	local camPos = focus - outward * back + tangent * CAM_SIDE + Vector3.new(0, CAM_UP, 0)
	return CFrame.lookAt(camPos, focus)
end

-- The "Kart Spawn" attachment the user placed to mark where the kart goes (usually under Upper Part,
-- sometimes Lower Part — search all descendants).
local function spawnAttachment(model: Model): Attachment?
	for _, d in model:GetDescendants() do
		if d:IsA("Attachment") and d.Name == "Kart Spawn" then
			return d :: Attachment
		end
	end
	return nil
end

local function upperOf(model: Model): Model?
	local u = model:FindFirstChild("Upper Part")
	return (u and u:IsA("Model")) and (u :: Model) or nil
end

-- Top face Y of a model's parts.
local function topY(model: Model): number
	local y = -math.huge
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			y = math.max(y, d.Position.Y + d.Size.Y / 2)
		end
	end
	return y
end

-- Rest point the kart sits on: X/Z from the Kart Spawn attachment (where the user wants it), Y = the
-- Upper Part's top so the kart sits ON the platform. nil if the podium lacks either.
local function restCenter(model: Model): Vector3?
	local att = spawnAttachment(model)
	local upper = upperOf(model)
	if not att or not upper then
		return nil
	end
	local p = att.WorldPosition
	return Vector3.new(p.X, topY(upper), p.Z)
end

local function resolvePads(): boolean
	table.clear(pads)
	table.clear(lightGroups)
	local garage = Workspace:FindFirstChild("Garage", true)
	local podiumFolder = garage and garage:FindFirstChild("Podium")
	if not podiumFolder then
		warn("[KartShowcase] Garage.Podium not found — needs the podium ring (Podium1..N + Podium Legendary)")
		return false
	end
	-- Ring podiums (Podium1..Podium10) ordered by number; the legendary sits at the ring centre.
	local ringModels: { Model } = {}
	local centerModel: Model? = nil
	for _, m in podiumFolder:GetChildren() do
		if m:IsA("Model") then
			if m.Name:match("[Ll]egendary") then
				centerModel = m
			elseif m.Name:match("%d") then
				table.insert(ringModels, m)
			end
		end
	end
	table.sort(ringModels, function(a, b)
		return (tonumber(a.Name:match("(%d+)")) or 0) < (tonumber(b.Name:match("(%d+)")) or 0)
	end)
	if #ringModels == 0 then
		warn("[KartShowcase] Garage.Podium has no numbered ring podiums")
		return false
	end
	-- Ring centre: the legendary piece if present, else the mean of the ring positions.
	local ringCenter: Vector3
	if centerModel and restCenter(centerModel) then
		ringCenter = restCenter(centerModel) :: Vector3
	else
		local sum, n = Vector3.zero, 0
		for _, m in ringModels do
			local c = restCenter(m)
			if c then
				sum += c
				n += 1
			end
		end
		ringCenter = if n > 0 then sum / n else Vector3.zero
	end

	-- The single highest-rarity kart is the "legendary" and gets the centre podium; the rest fill
	-- the ring in roster order. pads[i] pairs 1:1 with roster[i] (buildShowroom reads them together).
	local legendaryIdx: number? = nil
	local bestRank = -math.huge
	for i, desc in roster do
		local r = RarityConfig.rank(desc.Rarity)
		if r > bestRank then
			bestRank = r
			legendaryIdx = i
		end
	end

	local function makePad(model: Model, center: Vector3, outward: Vector3, back: number)
		local camCF = podiumCamera(center, outward, back)
		-- Kart faces inward (toward the ring centre / camera side) for a consistent 3/4 presentation.
		-- placeKart pairs this with the template's `yawFix` so the BODY's true forward hits `inward`.
		local inward = -outward
		local faceYaw = math.atan2(inward.X, inward.Z)
		local upper = upperOf(model)
		return {
			model = model,
			rarity = "Common",
			rainbow = false,
			center = center,
			baseHalfHeight = 0,
			faceYaw = faceYaw,
			yawFix = 0,
			camCF = camCF,
			neon = collectNeon(model),
			decals = {},
			kart = nil,
			upper = upper,
			upperOrigCF = upper and upper:GetPivot() or nil,
			riseOffset = 0,
			riseYaw = 0,
		}
	end

	local nextRing = 1
	for i, _ in roster do
		if i == legendaryIdx and centerModel then
			local center = restCenter(centerModel)
			-- No radial "outward" for the centre piece: frame it from the +Z (entrance) side.
			if center then
				pads[i] = makePad(centerModel, center, Vector3.new(0, 0, -1), CAM_BACK_CENTER)
			end
		else
			local model = ringModels[nextRing]
			nextRing += 1
			if not model then
				warn("[KartShowcase] more karts than ring podiums — some karts have no podium")
				break
			end
			local center = restCenter(model)
			if center then
				local flat = Vector3.new(center.X - ringCenter.X, 0, center.Z - ringCenter.Z)
				local outward = if flat.Magnitude > 0.01 then flat.Unit else Vector3.new(0, 0, 1)
				pads[i] = makePad(model, center, outward, CAM_BACK)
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

-- A live garage BasePart to pin the player's ReplicationFocus to while the showcase is open. The
-- garage is ~2000 studs from the character, so a one-shot RequestStreamAroundAsync streams back out
-- and drops the podium out from under the karts; ReplicationFocus holds it loaded until Close.
local function garageAnchor(): BasePart?
	local garage = Workspace:FindFirstChild("Garage", true)
	local podiumFolder = garage and garage:FindFirstChild("Podium")
	if not podiumFolder then
		return nil
	end
	local center = podiumFolder:FindFirstChild("Podium Legendary") or podiumFolder:FindFirstChildWhichIsA("Model")
	return center and center:FindFirstChildWhichIsA("BasePart", true) or nil
end

local function setDecalsHidden(pad: Pad, hidden: boolean)
	for d, original in pad.decals do
		(d :: any).Transparency = if hidden then 1 else original
	end
end

local function placeKart(kartId: string, pad: Pad, skinId: string?, modelSkinId: string?): (Model?, number)
	if not templatesFolder then
		return nil, 0
	end
	-- A MODEL skin swaps the displayed template (e.g. Kart5's premium skin = the Kart8 model); the
	-- kart's own template is the fallback. Stats/gameplay stay the kart's — this is cosmetic only.
	local modelName = KartSkinConfig.modelFor(kartId, modelSkinId)
	local tmpl = templatesFolder:FindFirstChild(modelName) or templatesFolder:FindFirstChild(kartId)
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
	KartShopConfig.applySkin(model, skinId)
	-- Orient by the Body — the kart's TRUE forward is -Body.RightVector (local -X), the same reference
	-- the game drives it by, so the showroom pose matches how you'll race it. Pivoting on the bounding
	-- box (PrimaryPart = nil) instead let each template's arbitrary box rotation leak in, which faced
	-- the karts every which way (only the ones whose box happened to align looked right).
	local body = model:FindFirstChild("Body", true)
	if body and body:IsA("BasePart") then
		model.PrimaryPart = body :: BasePart
	end
	model.Parent = holder
	-- PivotTo orients the model by its baked WorldPivot, which sits at an arbitrary yaw vs. the Body
	-- (the true forward = -Body.RightVector, the same reference the game drives by). Measure that offset
	-- once so the pose is driven by the BODY, not the pivot — otherwise a template whose pivot is turned
	-- the other way (Kart5, Heavy) renders 180° reversed. `faceYaw - yawFix` aims the Body's forward at
	-- `inward` for every template regardless of how its pivot was authored.
	if body then
		local fwd = -(model:GetPivot():ToObjectSpace(body.CFrame)).RightVector
		pad.yawFix = math.atan2(fwd.X, fwd.Z)
	else
		pad.yawFix = 0
	end
	-- Level + face inward at the podium, then measure how far the pivot sits above the kart's underside
	-- so we can ground it on the platform top (the render loop re-applies this as baseHalfHeight).
	model:PivotTo(CFrame.new(pad.center) * CFrame.Angles(0, pad.faceYaw - pad.yawFix, 0))
	local bcf, size = model:GetBoundingBox()
	local liftToGround = model:GetPivot().Position.Y - (bcf.Position.Y - size.Y / 2)
	local pos = Vector3.new(pad.center.X, pad.center.Y + liftToGround, pad.center.Z)
	model:PivotTo(CFrame.new(pos) * CFrame.Angles(0, pad.faceYaw - pad.yawFix, 0))
	-- The pivot isn't the kart's visual centre, so placing it on pad.center shoves the kart to one side.
	-- Record the bbox centre in the PIVOT's frame (what the render loop rotates by); the render loop
	-- offsets by it so the VISIBLE kart stays centred (and doesn't orbit) while the turntable spins.
	local off = model:GetPivot():PointToObjectSpace(model:GetBoundingBox().Position)
	pad.centerOffXZ = Vector3.new(off.X, 0, off.Z)
	return model, liftToGround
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
		pad.kart, pad.baseHalfHeight = placeKart(desc.Id, pad, equippedSkinOf(desc.Id), equippedModelSkinOf(desc.Id))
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
		-- Snap the Upper Part back to rest in case we closed mid-reveal.
		pad.riseStart = nil
		pad.riseOffset = 0
		pad.riseYaw = 0
		if pad.upper and pad.upperOrigCF then
			pad.upper:PivotTo(pad.upperOrigCF)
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
	pad.kart, pad.baseHalfHeight = placeKart(currentKart().Id, pad, skinId, equippedModelSkinOf(currentKart().Id))
end

-- Re-place the focused kart on a different MODEL skin (preview or equip); keeps the current paint.
local function replaceFocusedModelSkin(modelSkinId: string)
	local pad = focusedPad()
	if not pad then
		return
	end
	if pad.kart then
		pad.kart:Destroy()
	end
	pad.kart, pad.baseHalfHeight = placeKart(currentKart().Id, pad, selectedSkin, modelSkinId)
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
		t.Completed:Once(function(state)
			-- Only start the idle drift if the tween actually ARRIVED. A cycle interrupts (cancels)
			-- this tween; letting a cancel enable drift makes it fight the next move mid-flight.
			if open and state == Enum.PlaybackState.Completed then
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
	driftT = 0 -- resume the idle drift from its identity point so it lands exactly on pad.camCF (no snap/drop)
	local t = CameraKit.moveTo(pad.camCF, CAM_TWEEN, CINEMATIC_FOV)
	if t then
		t.Completed:Once(function(state)
			-- Ignore a cancelled tween (a rapid re-cycle interrupts this one); only the tween that
			-- actually lands hands control to the idle drift, so it never fights an in-flight move.
			if open and state == Enum.PlaybackState.Completed then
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

-- Drop `pad` (its Upper Part + the kart riding it) to RISE_DROP and start it easing back up over `dur`
-- with the settling spin. The render loop animates it via riseStart/riseDur; used for the open cascade
-- (staggered via `delay`) and re-fired fast on every kart switch.
local function triggerRise(pad: Pad, dur: number, delay: number?)
	pad.riseDur = dur
	pad.riseStart = os.clock() + (delay or 0)
	pad.riseOffset = RISE_DROP
	pad.riseYaw = math.rad(REVEAL_SPIN)
	if pad.upper and pad.upperOrigCF then
		pad.upper:PivotTo(CFrame.new(0, RISE_DROP, 0) * pad.upperOrigCF * CFrame.Angles(0, math.rad(REVEAL_SPIN), 0))
	end
end

-- Focus a pad: glide the camera to it, reveal only its kart, reset the turntable, refresh HUD. `rise`
-- re-plays the down→up pop for the newly-focused kart (every switch); the open cascade drives its own.
local function show(i: number, rise: boolean?)
	if #pads == 0 then
		return
	end
	index = wrap(i)
	local pad = focusedPad()
	if pad then
		selectedSkin = equippedSkinOf(currentKart().Id)
		selectedModelSkin = equippedModelSkinOf(currentKart().Id)
	end
	spinAngle = 0
	previewOffset = CFrame.identity
	dragVel = 0
	applyFocusVisibility()
	moveCameraToFocus()
	if rise and pad then
		triggerRise(pad, SWITCH_RISE_TIME)
	end
	KartShowcaseController._refresh()
	if mode == "abilities" then
		AbilityLoadoutPanel.onKartChanged() -- re-preview the picked ability on the newly-focused kart
	end
end

local function setMode(m: string)
	mode = m
	local abilities = m == "abilities"
	if not abilities then
		previewOffset = CFrame.identity -- clear any leftover ability-preview pose so the kart sits flat
	end
	if card then
		card.Visible = not abilities -- swap the kart panel+rail for the ability codex
	end
	if railFrame then
		railFrame.Visible = not abilities -- KART/PAINT/SKINS is a kart-tab concept
	end
	AbilityLoadoutPanel.setMode(abilities)
	if tabKarts and tabAbilities then
		tabKarts.BackgroundTransparency = if abilities then 1 else 0
		tabKarts.TextColor3 = if abilities then SUBTLE else INK
		tabAbilities.BackgroundTransparency = if abilities then 0 else 1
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
	cell.Size = UDim2.fromOffset(60, 60)
	cell.BackgroundColor3 = color
	cell.LayoutOrder = order
	corner(cell, 14)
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

-- A MODEL-skin cell (full model swap; wider than a paint swatch to fit the name). Owned → tap to
-- preview the swapped model + equip; locked → padlock (granted, not bought here). "Default" = own model.
local function makeSkinCell(order: number, kartId: string, skinId: string, skinName: string, rarity: string, ownedKart: boolean)
	local isDefault = skinId == "Default"
	local owned = isDefault or ownsModelSkin(skinId)
	local equipped = equippedModelSkinOf(kartId) == skinId
	local selected = skinId == selectedModelSkin
	local accent = if isDefault then Color3.fromRGB(150, 152, 162) else RarityConfig.color(rarity)

	local cell = Instance.new("Frame")
	cell.Size = UDim2.fromOffset(104, 60)
	cell.BackgroundColor3 = INK2
	cell.LayoutOrder = order
	corner(cell, 14)
	gradient(cell, accent:Lerp(INK, 0.5), INK, 90)
	stroke(cell, if selected then TEXT elseif equipped then GREEN else accent:Lerp(INK, 0.15), if selected or equipped then 3 else 1.5, 0)
	cell.Parent = skinStrip

	local nameL = label(cell, skinName, UDim2.fromScale(0.86, 0.4), UDim2.fromScale(0.5, 0.5), Enum.Font.GothamBold, if owned then TEXT else Color3.fromRGB(150, 154, 170))
	nameL.AnchorPoint = Vector2.new(0.5, 0.5)

	if not owned then
		local tag = label(cell, "🔒", UDim2.fromScale(0.3, 0.5), UDim2.fromScale(0.85, 0.5), Enum.Font.GothamBold, Color3.fromRGB(210, 214, 230))
		tag.AnchorPoint = Vector2.new(0.5, 0.5)
		tag.ZIndex = 2
	elseif equipped then
		local check = label(cell, "✓", UDim2.fromScale(0.22, 0.5), UDim2.fromScale(0.9, 0.5), Enum.Font.GothamBlack, GREEN)
		check.AnchorPoint = Vector2.new(0.5, 0.5)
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
			return -- locked model skins are granted (crate/premium), not bought here
		end
		selectedModelSkin = skinId
		replaceFocusedModelSkin(skinId) -- swap the model on the podium to preview it
		applyFocusVisibility()
		if ownedKart then
			Network:FireServer("KartModelSkinEquipRequest", kartId, skinId)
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
	local fill = bar:FindFirstChild("Fill", true) -- Fill lives inside the row's Track (grandchild)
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

	-- Left-rail highlight + lower-pane swap (KART = stats, PAINT = colours, SKINS = model swaps)
	local function styleRail(b: TextButton?, active: boolean)
		if not b then
			return
		end
		b.BackgroundColor3 = if active then BLUE else INK2
		b.BackgroundTransparency = if active then 0.1 else 1
		b.TextColor3 = if active then INK else SUBTLE
	end
	styleRail(railKart, subMode == "karts")
	styleRail(railPaint, subMode == "paint")
	styleRail(railSkins, subMode == "skins")
	-- panel stays stats-only; the bottom bar swaps between the kart chooser and the paint/skin picker
	if kartScroll then
		kartScroll.Visible = subMode == "karts"
	end
	if skinStrip then
		skinStrip.Visible = subMode ~= "karts"
	end

	clearStrip()
	if subMode == "skins" then
		local skins = KartSkinConfig.skinsFor(kartId)
		makeSkinCell(0, kartId, "Default", "Default", "Common", owned)
		for i, s in skins do
			makeSkinCell(i, kartId, s.Id, s.Name, s.Rarity, owned)
		end
	elseif subMode == "paint" then
		makeSwatch(0, kartId, "Default", "Default", Color3.fromRGB(150, 152, 162), owned)
		for i, skin in KartShopConfig.Skins do
			makeSwatch(i, kartId, skin.Id, skin.Name, skin.Color, owned)
		end
	end

	for i, dot in dots do
		local on = i == index
		TweenService:Create(dot, UI_TWEEN, {
			Size = if on then UDim2.fromOffset(22, 8) else UDim2.fromOffset(8, 8),
			BackgroundColor3 = if on then rarity else Color3.fromRGB(80, 88, 110),
		}):Play()
	end
	for i, t in kartTiles do
		local sel = i == index
		t.stroke.Color = if sel then TEXT else t.rarity
		t.stroke.Thickness = if sel then 3 else 1.5
		t.btn.BackgroundColor3 = if sel then t.rarity:Lerp(INK, 0.35) else INK2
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

	-- header: title + accent + subtitle
	local title = label(group, "GARAGE", UDim2.fromScale(0.4, 0.055), UDim2.fromScale(0.5, 0.028), Enum.Font.GothamBlack, TEXT)
	title.AnchorPoint = Vector2.new(0.5, 0)
	local accent = Instance.new("Frame")
	accent.AnchorPoint = Vector2.new(0.5, 0)
	accent.Size = UDim2.fromOffset(72, 3)
	accent.Position = UDim2.fromScale(0.5, 0.088)
	accent.BackgroundColor3 = CYAN
	corner(accent, 2)
	gradient(accent, CYAN, BLUE, 0)
	accent.Parent = group
	local sub = label(group, "SELECT YOUR LOADOUT", UDim2.fromScale(0.3, 0.02), UDim2.fromScale(0.5, 0.102), Enum.Font.GothamMedium, SUBTLE)
	sub.AnchorPoint = Vector2.new(0.5, 0)

	-- KARTS / ABILITIES: one segmented pill (active half filled, inactive transparent — styled by setMode)
	local tabsPill = Instance.new("Frame")
	tabsPill.AnchorPoint = Vector2.new(0.5, 0)
	tabsPill.Size = UDim2.fromOffset(268, 42)
	tabsPill.Position = UDim2.fromScale(0.5, 0.138)
	tabsPill.BackgroundColor3 = INK
	tabsPill.ClipsDescendants = true
	corner(tabsPill, 13)
	stroke(tabsPill, LINE, 1.5, 0.2)
	tabsPill.Parent = group
	local function tabButton(text: string, xScale: number, m: string): TextButton
		local b = Instance.new("TextButton")
		b.Size = UDim2.fromScale(0.5, 1)
		b.Position = UDim2.fromScale(xScale, 0)
		b.BackgroundColor3 = BLUE
		b.Text = text
		b.TextScaled = true
		b.Font = Enum.Font.GothamBlack
		b.TextColor3 = SUBTLE
		b.AutoButtonColor = false
		local pd = Instance.new("UIPadding")
		pd.PaddingTop = UDim.new(0, 10)
		pd.PaddingBottom = UDim.new(0, 10)
		pd.Parent = b
		b.Parent = tabsPill
		UIAnim.bindButton(b)
		b.Activated:Connect(function()
			setMode(m)
		end)
		return b
	end
	tabKarts = tabButton("KARTS", 0, "karts")
	tabAbilities = tabButton("ABILITIES", 0.5, "abilities")

	-- coins pill
	local coinPill = glass(group, UDim2.fromOffset(124, 38), UDim2.fromScale(0.02, 0.04), Vector2.new(0, 0))
	label(coinPill, "⚡", UDim2.fromScale(0.22, 0.6), UDim2.fromScale(0.06, 0.2), Enum.Font.GothamBlack, GOLD)
	coinsLabel = label(coinPill, "0", UDim2.fromScale(0.6, 0.6), UDim2.fromScale(0.32, 0.2), Enum.Font.GothamBold, GOLD)
	coinsLabel.TextXAlignment = Enum.TextXAlignment.Left

	-- close
	iconButton(group, "✕", UDim2.fromOffset(38, 38), UDim2.fromScale(0.98, 0.04), Vector2.new(1, 0), function()
		KartShowcaseController.Close()
	end)

	-- kart-cycle arrows — right of the left mode rail; work on both tabs (bottom rail also picks karts)
	iconButton(group, "‹", UDim2.fromOffset(52, 52), UDim2.fromScale(0.17, 0.5), Vector2.new(0.5, 0.5), function()
		show(index - 1, true)
	end)
	iconButton(group, "›", UDim2.fromOffset(52, 52), UDim2.fromScale(0.64, 0.5), Vector2.new(0.5, 0.5), function()
		show(index + 1, true)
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

	-- KARTS tab (mirrors the abilities layout): 3D kart centre, a detail panel on the right, a kart
	-- chooser rail along the bottom. `card` is a transparent container so setMode toggles the whole set.
	card = Instance.new("Frame")
	card.Size = UDim2.fromScale(1, 1)
	card.BackgroundTransparency = 1
	card.Parent = group

	-- RIGHT: kart detail panel
	local detail = Instance.new("Frame")
	detail.AnchorPoint = Vector2.new(1, 0.5)
	detail.Size = UDim2.fromScale(0.27, 0.66)
	detail.Position = UDim2.fromScale(0.985, 0.44)
	detail.BackgroundColor3 = INK
	detail.BackgroundTransparency = 0.06
	corner(detail, 18)
	cardGlow = stroke(detail, RarityConfig.color("Common"), 1.5, 0.12)
	detail.Parent = card
	local dpad = Instance.new("UIPadding")
	dpad.PaddingLeft = UDim.new(0, 20)
	dpad.PaddingRight = UDim.new(0, 20)
	dpad.PaddingTop = UDim.new(0, 18)
	dpad.PaddingBottom = UDim.new(0, 18)
	dpad.Parent = detail

	-- header: icon chip + name
	local iconChip = Instance.new("Frame")
	iconChip.AnchorPoint = Vector2.new(0.5, 0)
	iconChip.Position = UDim2.fromScale(0.5, 0)
	iconChip.Size = UDim2.fromOffset(78, 78)
	iconChip.BackgroundColor3 = INK2
	corner(iconChip, 16)
	stroke(iconChip, LINE, 1)
	iconChip.Parent = detail
	label(iconChip, "🏎", UDim2.fromScale(0.78, 0.78), UDim2.fromScale(0.11, 0.11), Enum.Font.GothamBlack, TEXT)

	nameLabel = label(detail, "", UDim2.fromScale(1, 0.1), UDim2.fromScale(0, 0.2), Enum.Font.GothamBlack, TEXT)
	nameLabel.TextXAlignment = Enum.TextXAlignment.Center
	nameLabel.TextScaled = false
	nameLabel.TextSize = 24
	nameLabel.TextWrapped = true

	-- badges: rarity pill + index pill, centred
	local badges = Instance.new("Frame")
	badges.Size = UDim2.fromScale(1, 0.07)
	badges.Position = UDim2.fromScale(0, 0.31)
	badges.BackgroundTransparency = 1
	badges.Parent = detail
	local bl = Instance.new("UIListLayout")
	bl.FillDirection = Enum.FillDirection.Horizontal
	bl.HorizontalAlignment = Enum.HorizontalAlignment.Center
	bl.VerticalAlignment = Enum.VerticalAlignment.Center
	bl.Padding = UDim.new(0, 8)
	bl.Parent = badges

	rarityBadge = Instance.new("Frame")
	rarityBadge.Size = UDim2.fromOffset(104, 26)
	rarityBadge.BackgroundColor3 = RarityConfig.color("Common")
	rarityBadge.LayoutOrder = 1
	corner(rarityBadge, 13)
	rarityBadge.Parent = badges
	rarityText = label(rarityBadge, "", UDim2.fromScale(1, 0.6), UDim2.fromScale(0, 0.2), Enum.Font.GothamBold, INK)
	rarityText.TextXAlignment = Enum.TextXAlignment.Center

	indexLabel = Instance.new("TextLabel")
	indexLabel.Size = UDim2.fromOffset(64, 26)
	indexLabel.BackgroundColor3 = INK2
	indexLabel.LayoutOrder = 2
	indexLabel.Text = ""
	indexLabel.TextColor3 = SUBTLE
	indexLabel.TextSize = 13
	indexLabel.Font = Enum.Font.GothamBold
	corner(indexLabel, 13)
	indexLabel.Parent = badges

	-- body: kart stats ONLY (KART/PAINT/SKINS switching lives on the left rail; the picker is the bottom bar)
	statsPane = Instance.new("Frame")
	statsPane.Size = UDim2.fromScale(1, 0.44)
	statsPane.Position = UDim2.fromScale(0, 0.42)
	statsPane.BackgroundTransparency = 1
	statsPane.Parent = detail
	local statDisplay = { { "Speed", "TOP SPEED" }, { "Accel", "ACCEL" }, { "Brake", "BRAKING" } }
	for i, pair in statDisplay do
		local key, disp = pair[1], pair[2]
		local row = Instance.new("Frame")
		row.Size = UDim2.fromScale(1, 0.24)
		row.Position = UDim2.fromScale(0, (i - 1) * 0.34)
		row.BackgroundTransparency = 1
		row.Parent = statsPane
		label(row, disp, UDim2.fromScale(0.36, 1), UDim2.fromScale(0, 0), Enum.Font.GothamBold, SUBTLE).TextXAlignment = Enum.TextXAlignment.Left
		local track = Instance.new("Frame")
		track.Size = UDim2.fromScale(0.5, 0.34)
		track.Position = UDim2.fromScale(0.36, 0.33)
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
		local val = label(row, "0", UDim2.fromScale(0.12, 1), UDim2.fromScale(0.88, 0), Enum.Font.GothamBold, TEXT)
		val.Name = "Val"
		statBars[key] = row
	end

	-- EQUIP (equips the shown kart; paint/skin tiles equip themselves on tap)
	actionBtn = Instance.new("TextButton")
	actionBtn.Size = UDim2.fromScale(1, 0.12)
	actionBtn.Position = UDim2.fromScale(0, 0.88)
	actionBtn.BackgroundColor3 = Color3.new(1, 1, 1)
	actionBtn.Text = "EQUIP"
	actionBtn.TextScaled = true
	actionBtn.Font = Enum.Font.GothamBlack
	actionBtn.TextColor3 = INK
	actionBtn.AutoButtonColor = false
	corner(actionBtn, 14)
	actionGrad = gradient(actionBtn, CYAN, BLUE, 90)
	actionBtn.Parent = detail
	local btnPad = Instance.new("UIPadding")
	btnPad.PaddingTop = UDim.new(0, 8)
	btnPad.PaddingBottom = UDim.new(0, 8)
	btnPad.Parent = actionBtn
	UIAnim.bindButton(actionBtn)
	actionBtn.Activated:Connect(onAction)

	-- BOTTOM: kart chooser rail  [ ‹  tile tile …  › ]
	local kartRail = Instance.new("Frame")
	kartRail.AnchorPoint = Vector2.new(0.5, 1)
	kartRail.Size = UDim2.fromScale(0.58, 0.14)
	kartRail.Position = UDim2.fromScale(0.36, 0.985)
	kartRail.BackgroundColor3 = INK
	kartRail.BackgroundTransparency = 0.1
	corner(kartRail, 16)
	stroke(kartRail, LINE, 1.5, 0.15)
	kartRail.Parent = card
	local krpad = Instance.new("UIPadding")
	krpad.PaddingTop = UDim.new(0, 10)
	krpad.PaddingBottom = UDim.new(0, 10)
	krpad.Parent = kartRail
	kartScroll = Instance.new("ScrollingFrame")
	kartScroll.AnchorPoint = Vector2.new(0.5, 0.5)
	kartScroll.Size = UDim2.new(1, -104, 1, 0)
	kartScroll.Position = UDim2.fromScale(0.5, 0.5)
	kartScroll.BackgroundTransparency = 1
	kartScroll.BorderSizePixel = 0
	kartScroll.ScrollBarThickness = 0
	kartScroll.ScrollingDirection = Enum.ScrollingDirection.X
	kartScroll.CanvasSize = UDim2.new()
	kartScroll.AutomaticCanvasSize = Enum.AutomaticSize.X
	kartScroll.Parent = kartRail
	local ksl = Instance.new("UIListLayout")
	ksl.FillDirection = Enum.FillDirection.Horizontal
	ksl.HorizontalAlignment = Enum.HorizontalAlignment.Center
	ksl.VerticalAlignment = Enum.VerticalAlignment.Center
	ksl.Padding = UDim.new(0, 8)
	ksl.SortOrder = Enum.SortOrder.LayoutOrder
	ksl.Parent = kartScroll
	for i, desc in roster do
		local tile = Instance.new("TextButton")
		tile.AutoButtonColor = false
		tile.Text = ""
		tile.LayoutOrder = i
		tile.Size = UDim2.fromOffset(64, 64)
		tile.BackgroundColor3 = INK2
		corner(tile, 14)
		local st = stroke(tile, RarityConfig.color(desc.Rarity), 1.5, 0)
		tile.Parent = kartScroll
		UIAnim.bindButton(tile)
		local n = label(tile, tostring(i), UDim2.fromScale(1, 0.5), UDim2.fromScale(0, 0.12), Enum.Font.GothamBlack, TEXT)
		n.TextXAlignment = Enum.TextXAlignment.Center
		label(tile, "KART", UDim2.fromScale(1, 0.2), UDim2.fromScale(0, 0.66), Enum.Font.GothamBold, SUBTLE).TextXAlignment = Enum.TextXAlignment.Center
		kartTiles[i] = { btn = tile, stroke = st, rarity = RarityConfig.color(desc.Rarity) }
		tile.Activated:Connect(function()
			show(i, true)
		end)
	end

	-- same bar, PAINT/SKINS mode: the paint/skin picker (refresh fills it + toggles it vs kartScroll)
	skinStrip = Instance.new("ScrollingFrame")
	skinStrip.AnchorPoint = Vector2.new(0.5, 0.5)
	skinStrip.Size = UDim2.new(1, -104, 1, 0)
	skinStrip.Position = UDim2.fromScale(0.5, 0.5)
	skinStrip.BackgroundTransparency = 1
	skinStrip.BorderSizePixel = 0
	skinStrip.ScrollBarThickness = 0
	skinStrip.ScrollingDirection = Enum.ScrollingDirection.X
	skinStrip.CanvasSize = UDim2.new()
	skinStrip.AutomaticCanvasSize = Enum.AutomaticSize.X
	skinStrip.Visible = false
	skinStrip.Parent = kartRail
	local stripLayout = Instance.new("UIListLayout")
	stripLayout.FillDirection = Enum.FillDirection.Horizontal
	stripLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	stripLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	stripLayout.Padding = UDim.new(0, 10)
	stripLayout.SortOrder = Enum.SortOrder.LayoutOrder
	stripLayout.Parent = skinStrip

	local function scrollBar(dir: number)
		local sf = if subMode == "karts" then kartScroll else skinStrip
		local window = sf.AbsoluteWindowSize.X
		local maxX = math.max(0, sf.AbsoluteCanvasSize.X - window)
		local target = math.clamp(sf.CanvasPosition.X + dir * window * 0.7, 0, maxX)
		TweenService:Create(sf, UI_TWEEN, { CanvasPosition = Vector2.new(target, 0) }):Play()
	end
	local function railArrow(symbol: string, ax: number, px: number, dir: number)
		local a = Instance.new("TextButton")
		a.AnchorPoint = Vector2.new(ax, 0.5)
		a.Position = UDim2.fromScale(px, 0.5)
		a.Size = UDim2.fromOffset(44, 44)
		a.BackgroundColor3 = INK2
		a.Text = symbol
		a.TextScaled = true
		a.Font = Enum.Font.GothamBlack
		a.TextColor3 = TEXT
		a.AutoButtonColor = false
		corner(a, 22)
		stroke(a, LINE, 1)
		UIAnim.bindButton(a)
		a.Activated:Connect(function()
			scrollBar(dir)
		end)
		a.Parent = kartRail
		local p = Instance.new("UIPadding")
		p.PaddingBottom = UDim.new(0, 6)
		p.Parent = a
	end
	railArrow("‹", 0, 0.012, -1)
	railArrow("›", 1, 0.988, 1)

	-- LEFT EDGE: KART / PAINT / SKINS mode menu — switches the bottom bar (panel stays stats-only)
	railFrame = Instance.new("Frame")
	railFrame.AnchorPoint = Vector2.new(0, 0.5)
	railFrame.Size = UDim2.fromOffset(140, 200)
	railFrame.Position = UDim2.fromScale(0.03, 0.5)
	railFrame.BackgroundColor3 = INK
	railFrame.BackgroundTransparency = 0.15
	corner(railFrame, 16)
	stroke(railFrame, LINE, 1.5, 0.3)
	railFrame.Parent = group
	local mrpad = Instance.new("UIPadding")
	mrpad.PaddingTop = UDim.new(0, 11)
	mrpad.PaddingBottom = UDim.new(0, 11)
	mrpad.PaddingLeft = UDim.new(0, 11)
	mrpad.PaddingRight = UDim.new(0, 11)
	mrpad.Parent = railFrame
	local mrLayout = Instance.new("UIListLayout")
	mrLayout.FillDirection = Enum.FillDirection.Vertical
	mrLayout.Padding = UDim.new(0, 8)
	mrLayout.SortOrder = Enum.SortOrder.LayoutOrder
	mrLayout.Parent = railFrame
	local function modeBtn(text: string, order: number, m: string): TextButton
		local b = Instance.new("TextButton")
		b.Size = UDim2.new(1, 0, 0, 52)
		b.LayoutOrder = order
		b.BackgroundColor3 = INK2
		b.BackgroundTransparency = 1
		b.Text = text
		b.TextScaled = true
		b.Font = Enum.Font.GothamBold
		b.TextColor3 = SUBTLE
		b.AutoButtonColor = false
		corner(b, 12)
		local bp = Instance.new("UIPadding")
		bp.PaddingTop = UDim.new(0, 12)
		bp.PaddingBottom = UDim.new(0, 12)
		bp.Parent = b
		b.Parent = railFrame
		UIAnim.bindButton(b)
		b.Activated:Connect(function()
			if subMode ~= m then
				subMode = m
				refresh()
			end
		end)
		return b
	end
	railKart = modeBtn("🏎  KART", 1, "karts")
	railPaint = modeBtn("🎨  PAINT", 2, "paint")
	railSkins = modeBtn("✨  SKINS", 3, "skins")
end

-- OPEN/CLOSE ANIMATION ------------------------------------------------------

local function animateIn()
	group.GroupTransparency = 1
	letterTop.Position = UDim2.fromScale(0, -0.07)
	letterBot.Position = UDim2.fromScale(0, 1.07)
	TweenService:Create(group, UI_TWEEN, { GroupTransparency = 0 }):Play()
	TweenService:Create(letterTop, UI_TWEEN, { Position = UDim2.fromScale(0, 0) }):Play()
	TweenService:Create(letterBot, UI_TWEEN, { Position = UDim2.fromScale(0, 1) }):Play()
end

local function animateOut(onDone: () -> ())
	local t = TweenService:Create(group, UI_TWEEN, { GroupTransparency = 1 })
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
	-- Force the garage to stream in before we read its podiums (it's far from spawn).
	pcall(function()
		player:RequestStreamAroundAsync(ROOM_FOCUS, 6)
	end)
	if not ensureResolved() then
		open = false
		warn("[KartShowcase] Open: Garage didn't stream in (podiums unresolved)")
		return
	end
	-- Keep the garage streamed in while open (character is far away; a one-shot request streams back
	-- out from under the karts). Released to nil in Close so streaming follows the character again.
	local anchor = garageAnchor()
	if anchor then
		player.ReplicationFocus = anchor
	end
	index = wrap(index)
	buildShowroom() -- place every kart on its podium + colour any LEDs by rarity
	applyFocusVisibility() -- reveal only the focused kart
	-- Kick off the rise reveal: drop every Upper Part and cascade them (+ their karts) up around the ring.
	for i, p in pads do
		triggerRise(p, RISE_TIME, (i - 1) * RISE_STAGGER)
	end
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
	player.ReplicationFocus = nil -- release the garage; streaming follows the character again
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
		-- Skip karts that only exist as a skin's swap model (Kart8 = Kart5's Titan skin), not their own kart.
		if desc.Id:match("^Kart%d+$") and not KartSkinConfig.isSkinModel(desc.Id) then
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
		-- Rise: each podium's Upper Part (+ its kart) eases up from RISE_DROP to rest with a settling spin.
		-- Per pad so the open cascade and every kart switch drive it independently; runs until each settles.
		local now = os.clock()
		for _, p in pads do
			if p.riseStart and p.upper and p.upperOrigCF then
				local t = math.clamp((now - p.riseStart) / (p.riseDur or RISE_TIME), 0, 1)
				local e = easeOutBack(t)
				p.riseOffset = RISE_DROP * (1 - e)
				p.riseYaw = math.rad(REVEAL_SPIN) * (1 - e)
				p.upper:PivotTo(CFrame.new(0, p.riseOffset, 0) * p.upperOrigCF * CFrame.Angles(0, p.riseYaw, 0))
				if t >= 1 then
					p.riseStart = nil
					p.riseOffset = 0
					p.riseYaw = 0
					p.upper:PivotTo(p.upperOrigCF)
				end
			end
		end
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
			-- Sit the kart ON the podium top (pad.center.Y): centre = top + half-height, tracking scale
			-- (Giant grows below / Mini floats above otherwise). riseOffset/riseYaw carry the open reveal.
			local groundedY = pad.center.Y + pad.baseHalfHeight * pad.kart:GetScale() + pad.riseOffset
			local rot = CFrame.Angles(0, pad.faceYaw + spinAngle + pad.riseYaw - pad.yawFix, 0)
			-- Offset the Body so the kart's VISUAL centre (not the off-centre Body pivot) sits on pad.center,
			-- recomputed each frame from the current spin so the kart rotates in place instead of orbiting.
			local worldOff = rot:VectorToWorldSpace(pad.centerOffXZ or Vector3.zero)
			local base = CFrame.new(pad.center.X - worldOff.X, groundedY, pad.center.Z - worldOff.Z)
			pad.kart:PivotTo(base * rot * previewOffset)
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
		DataController:OnChange("OwnedKartModelSkins", refreshIfOpen)
		DataController:OnChange("EquippedKartSkins", function()
			if open then
				selectedSkin = equippedSkinOf(currentKart().Id)
				replaceFocusedSkin(selectedSkin)
				applyFocusVisibility()
				refresh()
			end
		end)
		DataController:OnChange("EquippedKartModelSkins", function()
			if open then
				selectedModelSkin = equippedModelSkinOf(currentKart().Id)
				replaceFocusedModelSkin(selectedModelSkin)
				applyFocusVisibility()
				refresh()
			end
		end)
	end)
end

return KartShowcaseController
