--!nonstrict
--@title: WheelReveal
--[[@description:
	The prize-wheel payoff: a kart wheel rolls up into frame, spins itself down like a reel, and then
	waits for you to TAP it open — each tap prises the two halves further apart with the light inside
	spilling through the seam, and the last one blows them off and leaves the reward's card hanging in
	front of you.

	Both wheel models are built as mirrored halves along their axle (two tyre rings, two inner discs,
	a hub between them), which is the whole reason the reveal opens like a locket rather than simply
	bursting: `sideOf` reads that split off each part's local Z and everything after is a push along
	the axle.

	The rig lives under the CAMERA rather than in Workspace, so it is this client's alone, replicates
	nowhere, and needs no camera control — the reveal simply follows wherever you look. The price is
	that a camera child is still posed in WORLD space, which is why every part is rewritten from
	`camera.CFrame` each frame instead of being welded to anything.

	`play(reward)` takes the { kind, id, qty } triple a crate rolls (CatalogKinds.Reward), so an admin
	/wheel, a crate open and a drop are all one call.
]]

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Network = Import("Scripts/Network")
local SoundKit = Import("Scripts/SoundKit")
local VFX = Import("Scripts/Abilities/Util/VFX")
local CatalogKinds = Import("Config/CatalogKinds")
local RarityConfig = Import("Config/RarityConfig")
local KartConfigs = Import("Scripts/Kart/Config/KartConfigs")
local KartShopConfig = Import("Config/KartShopConfig")
local KartSkinConfig = Import("Config/KartSkinConfig")
local AbilitySkinConfig = Import("Config/AbilitySkinConfig")
local AbilityCard = Import("AbilityCard")
local AbilityIcon = Import("AbilityIcon")
local IconBadge = Import("IconBadge")
local RarityVfx = Import("RarityVfx")
local Transitions = Import("Transitions")
local UI = Import("UI")
local UIAnim = Import("UIAnim")

local WheelReveal = {}

local ASSET_FOLDER = "WheelBox" -- ReplicatedStorage.Assets.WheelBox.{Standard,Golden}

-- Distances in front of the camera. Everything is deliberately CLOSE: the lobby keeps a third-person
-- camera, and a rig further out than the player's own character would be drawn inside it.
local WHEEL_DIST = 6
local CARD_DIST = 4.6
-- Just clear of where the back half travels while the lid is being prised off, and no further: a
-- curtain only hides what is BEHIND it, so every stud of extra depth is more near ground showing
-- under it at the bottom of the screen.
local CURTAIN_DIST = 8
local FLASH_DIST = 0.6

local FILL = 0.5 -- wheel diameter as a share of the view height where it hangs
local CARD_FILL = 0.68 -- and the card's height, as a share of the view height where IT hangs
local CARD_RATIO = 0.76 -- card width as a share of its own height
-- How far the curtain closes behind the reveal. The lobby's shared Blur is deliberately NOT used:
-- it is a post-process pass, so it blurs the card too — and the card is the one thing here that has
-- to be read.
local DIM = 0.65
local SPIN = 3.5 -- turns/second the wheel arrives at
-- The wheel is held at an angle rather than square to the camera. Face-on it is a flat disc lit
-- head-on — no form, and the seam opens straight at you, so the halves parting reads as the lid
-- merely getting bigger. Turned a little, the sun rakes across the tread and you can see INTO it.
local TILT_Y = math.rad(18)
local TILT_X = math.rad(-10)
-- The shell is knocked well back on the clone. A camera child is lit by the sun but takes no shadow
-- from the world, so it renders at full daylight wherever the player is standing — and at Brightness 3
-- the Metal gold saturates into a flat sheet with no tread on it. This is presentation only; the model
-- in Workspace keeps its colours. THE knob for how bright the wheel reads: raise toward 1 to lighten.
local SHELL_TINT = 0.4

local RISE = 0.5
local SETTLE = 0.34
local CARD_IN = 0.5
local HOLD = 3.2
local OUT = 0.4
local SKIP_AFTER = 0.8 -- how long the card is on screen before a press may cut it short

local TAP_GAP = 0.12 -- one press, however many devices reported it
local TAP_WAIT = 9 -- opens itself for a player who never taps, so nothing can park on screen
-- The two parts the artist named on the Golden shell, and what they mean: `Seal` is the front cap a
-- tap is aimed at, `BackSeal` is the wall behind the cavity that stays put so the card comes out of
-- something rather than out of nowhere. A shell with neither name falls back to geometry (frontmost
-- disc, and anything straddling the middle), which is how the unlabelled Standard wheel still opens.
local LID_NAME = "Seal"
local FLOOR_NAME = "BackSeal"
local LID_LEAD = 1.9 -- how much further than the rest of its half the lid travels
local SIDE_DEADZONE = 0.25 -- studs of local Z within which a part is the floor, not a half

-- Per tier: how long the wheel takes to run down (which is also how many turns it gets, since the
-- spin decays off one rate), how many TAPS it takes to prise open, how many shockwaves it throws,
-- and whether the GOLDEN shell comes up. The tap count is deliberately a tell — a lid that fights
-- back is the first thing you learn about what is inside it.
local TIER = {
	Common = { charge = 0.9, taps = 2, rings = 1, gold = false },
	Rare = { charge = 1.2, taps = 2, rings = 2, gold = false },
	Epic = { charge = 1.6, taps = 3, rings = 2, gold = false },
	Legendary = { charge = 2.1, taps = 3, rings = 3, gold = true },
	Mythic = { charge = 2.6, taps = 4, rings = 4, gold = true },
	Admin = { charge = 2.6, taps = 4, rings = 4, gold = true },
}

local function tierOf(rarity: string?)
	return TIER[rarity or "Common"] or TIER.Common
end

local function clamp01(x: number): number
	return math.clamp(x, 0, 1)
end

local function easeOutQuad(u: number): number
	return 1 - (1 - u) ^ 2
end

local function easeOutBack(u: number): number
	local c = 1.70158
	return 1 + (c + 1) * (u - 1) ^ 3 + c * (u - 1) ^ 2
end

local function make(class: string, parent: Instance, props: { [string]: any }): any
	local inst = Instance.new(class)
	for key, value in props do
		inst[key] = value
	end
	inst.Parent = parent
	return inst
end

local function cue(name: string, volume: number, speed: number?): Sound?
	local sound = SoundKit.get(name)
	if not sound then
		return nil
	end
	sound.Volume = volume
	sound.PlaybackSpeed = speed or 1
	sound.Parent = SoundService
	sound:Play()
	Debris:AddItem(sound, 8)
	return sound
end

-- Roblox's FOV is vertical, so height is the honest unit and width follows the viewport.
local function viewHeight(camera: Camera, dist: number): number
	return 2 * dist * math.tan(math.rad(camera.FieldOfView) / 2)
end

-- ── what was won ────────────────────────────────────────────────────────────
-- CatalogKinds.look answers name + tier for every kind, but its icon is one emoji per KIND — fine for
-- a toast, far too vague for the thing a whole reveal is built around. Real art where the config has
-- it; the emoji stays as the fallback IconBadge falls through to.

local function imageFor(reward): string?
	if reward.kind == "Karts" then
		local desc = KartConfigs.descriptorOf(reward.id)
		return desc and desc.Image
	elseif reward.kind == "Abilities" then
		return AbilityIcon.image(reward.id)
	elseif reward.kind == "ModelSkins" then
		local skin = KartSkinConfig.findSkin(reward.id)
		return skin and skin.Icon
	elseif reward.kind == "AbilitySkins" then
		local skin, abilityId = AbilitySkinConfig.findSkin(reward.id)
		return (skin and skin.Icon) or AbilityIcon.image(abilityId)
	end
	return nil
end

-- A paint has no tier — it IS a colour, so the card wears the swatch where a tiered item wears its
-- ramp (same rule as the garage's unlock card).
local function accentFor(reward, rarity: string): Color3
	if reward.kind == "Paints" then
		local paint = KartShopConfig.skinById(reward.id)
		if paint and paint.Color then
			return paint.Color
		end
	end
	return RarityConfig.color(rarity)
end

-- ── the card ────────────────────────────────────────────────────────────────
-- Built in code rather than authored because it lives on a PART's face, not in a ScreenGui. The node
-- names are the shared card's (Glow, Main and its UIStroke) so AbilityCard paints this the same tier
-- art — and runs the same shine — as every other card in the game.

local function buildFace(part: BasePart, face: Enum.NormalId, look, image: string?, accent: Color3): Frame
	local gui = make("SurfaceGui", part, {
		Name = "Face" .. face.Name,
		Face = face,
		LightInfluence = 0,
		PixelsPerStud = 140,
		SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud,
	})
	local root = make("Frame", gui, {
		Name = "Root",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
	})

	local glow = make("Frame", root, {
		Name = "Glow",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(1.07, 1.05),
		BackgroundColor3 = Color3.new(1, 1, 1),
		BackgroundTransparency = 0.4,
	})
	make("UICorner", glow, { CornerRadius = UDim.new(0.1, 0) })
	make("UIGradient", glow, {})

	local main = make("Frame", root, {
		Name = "Main",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.new(1, 1, 1),
	})
	make("UICorner", main, { CornerRadius = UDim.new(0.08, 0) })
	make("UIGradient", main, {})
	local stroke = make("UIStroke", main, {
		Thickness = 5,
		Color = Color3.new(1, 1, 1),
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	})
	make("UIGradient", stroke, {})

	local slot = make("Frame", main, {
		Name = "Slot",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.fromScale(0.5, 0.05),
		Size = UDim2.fromScale(0.78, 0.55),
	})
	-- Roblox renders an emoji from a fallback font that stops growing at about 100px, whatever the
	-- label or a UITextSizeConstraint asks for — so a kind with no art of its own cannot fill a slot
	-- this big and reads as a speck lost on a poster. It gets a tier-coloured coin to sit in instead,
	-- sized in PIXELS because the glyph it frames is a fixed pixel size too. Real art needs none of
	-- this and takes the whole slot.
	local badge = make("Frame", slot, {
		Name = "Badge",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(190, 190),
		BackgroundColor3 = accent,
		BackgroundTransparency = 0.74,
		Visible = image == nil,
	})
	make("UICorner", badge, { CornerRadius = UDim.new(0.5, 0) })
	make("UIStroke", badge, { Thickness = 3, Color = accent, Transparency = 0.35 })

	local icon = make("TextLabel", slot, {
		Name = "Icon",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Font = Enum.Font.GothamBold,
		Text = "",
		TextScaled = true,
		TextColor3 = Color3.new(1, 1, 1),
	})
	make("UITextSizeConstraint", icon, { MaxTextSize = 700 })
	IconBadge.apply(icon, image, look.icon)

	make("TextLabel", main, {
		Name = "Title",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.fromScale(0.5, 0.85),
		Size = UDim2.fromScale(0.9, 0.24),
		Font = Enum.Font.GothamBlack,
		Text = string.upper(look.name),
		TextScaled = true,
		TextColor3 = Color3.new(1, 1, 1),
	})
	make("TextLabel", main, {
		Name = "Kind",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.fromScale(0.5, 0.96),
		Size = UDim2.fromScale(0.82, 0.1),
		Font = Enum.Font.GothamBold,
		Text = string.upper(look.rarity),
		TextScaled = true,
		TextColor3 = accent,
	})
	return root
end

-- ── state ───────────────────────────────────────────────────────────────────
-- Latest-wins, exactly like the garage's unlock: a second reveal supersedes the first rather than
-- stacking two rigs on one camera.

local CONTEXT = "wheelReveal" -- UI.EXCLUSIVE entry: blanks the lobby down to the press target

local token = 0
local rig: Model? = nil
local holdingScreen = false
local loop: RBXScriptConnection? = nil
local skipConn: RBXScriptConnection? = nil
local shine: (() -> ())? = nil
local spinner: Sound? = nil
-- The only screen-space part of the reveal: a full-bleed press target (the rig is parented to the
-- camera, and nothing there can be clicked — a mouse only ever hits Workspace) plus the prompt that
-- says so. It also stands between the player and the lobby's own buttons for the few seconds it is
-- up, which is the point: nothing should be pressable mid-open except the wheel.
--
-- Built once and switched on, rather than per reveal: one Activated connection for the session, and
-- the running sequence hands it what a press means through `pressHook`.
local tapGui: ScreenGui? = nil
local tapPrompt: TextLabel? = nil
local pressHook: (() -> ())? = nil
local promptPulse: (() -> ())? = nil

local function tapLayer(): ScreenGui?
	if tapGui and tapGui.Parent then
		return tapGui
	end
	local player = Players.LocalPlayer
	local parent = player and player:FindFirstChildOfClass("PlayerGui")
	if not parent then
		return nil
	end
	local screen = make("ScreenGui", parent, {
		Name = "WheelRevealTap",
		DisplayOrder = 100,
		IgnoreGuiInset = true,
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Enabled = false,
	})
	local button = make("ImageButton", screen, {
		Name = "Tap",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		ImageTransparency = 1,
		AutoButtonColor = false,
	})
	local prompt = make("TextLabel", button, {
		Name = "Prompt",
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.fromScale(0.5, 0.9),
		Size = UDim2.fromScale(0.5, 0.07),
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamBlack,
		Text = "TAP TO OPEN",
		TextScaled = true,
		TextColor3 = Color3.new(1, 1, 1),
		Visible = false,
	})
	make("UIStroke", prompt, { Thickness = 3, Color = Color3.new(0, 0, 0), Transparency = 0.35 })
	button.Activated:Connect(WheelReveal.press)
	tapGui, tapPrompt = screen, prompt
	return screen
end

function WheelReveal.stop()
	token += 1
	if loop then
		loop:Disconnect()
		loop = nil
	end
	if skipConn then
		skipConn:Disconnect()
		skipConn = nil
	end
	-- A playing tween holds its gradients alive, and these are about to be destroyed.
	if shine then
		shine()
		shine = nil
	end
	if spinner then
		spinner:Destroy()
		spinner = nil
	end
	pressHook = nil
	if holdingScreen then
		holdingScreen = false
		UI.setContext(CONTEXT, false, "WheelReveal")
	end
	if promptPulse then
		promptPulse()
		promptPulse = nil
	end
	if tapGui then
		tapGui.Enabled = false
	end
	if tapPrompt then
		tapPrompt.Visible = false
	end
	if rig then
		rig:Destroy()
		rig = nil
	end
end

function WheelReveal.isPlaying(): boolean
	return rig ~= nil
end

-- One press of the wheel, from whatever raised it — the on-screen target, a key, a pad button. The
-- running sequence decides what a press means at the moment it arrives; there is nothing to press
-- when nothing is open.
function WheelReveal.press()
	if pressHook then
		pressHook()
	end
end

-- ── the sequence ────────────────────────────────────────────────────────────

function WheelReveal.play(reward): boolean
	local camera = Workspace.CurrentCamera
	if not (camera and type(reward) == "table" and type(reward.kind) == "string") then
		return false
	end
	local look = CatalogKinds.look(reward)
	local tier = tierOf(look.rarity)
	local accent = accentFor(reward, look.rarity)
	local rainbow = RarityConfig.isRainbow(look.rarity)

	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local box = assets and assets:FindFirstChild(ASSET_FOLDER)
	local template = box and box:FindFirstChild(if tier.gold then "Golden" else "Standard")
	if not (template and template:IsA("Model")) then
		warn(`[WheelReveal] ReplicatedStorage.Assets.{ASSET_FOLDER} has no wheel to open`)
		return false
	end

	WheelReveal.stop()
	local my = token

	local model = Instance.new("Model")
	model.Name = "WheelReveal"

	local shell = template:Clone()
	local _, raw = shell:GetBoundingBox()
	-- ScaleTo is ABSOLUTE against the model's authored size, and a template comes out of Studio wearing
	-- whatever scale the artist left on it (the wheels ship at 3.775). Multiply its own.
	local factor = viewHeight(camera, WHEEL_DIST) * FILL / math.max(raw.X, raw.Y)
	shell:ScaleTo(shell:GetScale() * factor)
	shell.Parent = model
	local radius = math.max(raw.X, raw.Y) * factor * 0.5

	local origin = shell:GetPivot()
	local pieces = {}
	for _, part in shell:GetDescendants() do
		if part:IsA("BasePart") then
			local c = part.Color
			part.Color = Color3.new(c.R * SHELL_TINT, c.G * SHELL_TINT, c.B * SHELL_TINT)
			local offset = origin:ToObjectSpace(part.CFrame)
			-- The shell is mirrored pairs about the axle, so the sign of a part's local Z is the half it
			-- belongs to and the thing in the middle is the floor.
			local z = offset.Position.Z
			local floor = part.Name == FLOOR_NAME or math.abs(z) < SIDE_DEADZONE
			table.insert(pieces, {
				part = part,
				offset = offset,
				z = z,
				side = if floor then 0 else math.sign(z),
				lead = if floor then 0 else 1,
			})
		end
	end
	local lid = nil
	for _, piece in pieces do
		if piece.part.Name == LID_NAME then
			lid = piece
			break
		end
		if piece.side > 0 and (lid == nil or piece.z > lid.z) then
			lid = piece
		end
	end
	if lid then
		lid.lead = LID_LEAD
	end
	-- Only the fan-out is arbitrary. Spread by INDEX rather than radially from the centre: the shell is
	-- a stack of concentric discs, so a radial push would barely move any of them.
	for i, piece in pieces do
		local a = (i / #pieces) * math.pi * 2
		piece.dir = Vector3.new(math.cos(a) * 0.4, math.sin(a) * 0.4, if piece.side == 0 then -0.5 else piece.side * 1.6)
		piece.tumble = Vector3.new(math.cos(a * 3), math.sin(a * 2), math.cos(a)) * 6
	end

	local aspect = camera.ViewportSize.X / math.max(camera.ViewportSize.Y, 1)
	local function plate(name: string, dist: number, color: Color3, material: Enum.Material): BasePart
		local h = viewHeight(camera, dist) * 1.6
		return make("Part", model, {
			Name = name,
			Size = Vector3.new(h * aspect, h, 0.05),
			Color = color,
			Material = material,
			Transparency = 1,
			Anchored = true,
			CanCollide = false,
			CanQuery = false,
			CanTouch = false,
			CastShadow = false,
		})
	end
	-- Neon, not plastic: a black plate that takes the lobby's light comes out mid-grey and washes the
	-- scene OUT instead of darkening it. Neon renders its own colour and ignores lighting.
	local curtain = plate("Curtain", CURTAIN_DIST, Color3.new(0, 0, 0), Enum.Material.Neon)
	local flash = plate("Flash", FLASH_DIST, Color3.new(1, 1, 1), Enum.Material.Neon)

	-- Sits INSIDE the shell, so it is invisible until the halves part and then reads as the light that
	-- was shut in there all along.
	local core = make("Part", model, {
		Name = "Core",
		Shape = Enum.PartType.Ball,
		Size = Vector3.new(0.3, 0.3, 0.3),
		Color = accent,
		Material = Enum.Material.Neon,
		Transparency = 1,
		Anchored = true,
		CanCollide = false,
		CanQuery = false,
		CanTouch = false,
		CastShadow = false,
	})
	local light = make("PointLight", core, {
		Color = accent,
		Range = 30,
		Brightness = 0,
		Shadows = false,
	})

	local cardH = viewHeight(camera, CARD_DIST) * CARD_FILL
	local card = make("Part", model, {
		Name = "Card",
		Size = Vector3.new(cardH * CARD_RATIO, cardH, 0.06),
		Transparency = 1,
		Anchored = true,
		CanCollide = false,
		CanQuery = false,
		CanTouch = false,
		CastShadow = false,
	})
	-- Both faces, so the card can flip in and read right from either side. Back first: a part's Front
	-- is its -Z, and the card hangs with its +Z toward the camera.
	local image = imageFor(reward)
	local faces = {
		buildFace(card, Enum.NormalId.Back, look, image, accent),
		buildFace(card, Enum.NormalId.Front, look, image, accent),
	}
	for _, face in faces do
		-- Pinned at the authored values BEFORE anything hides it: captured later, from a card already
		-- transparent, the base would read 1 and it could never fade back in.
		UIAnim.fadeTree(face, 1, 0)
	end

	local screen = tapLayer()
	local prompt = tapPrompt
	if screen then
		screen.Enabled = true
	end

	rig = model
	model.Parent = camera
	-- Raised only once there is definitely something to look at: every way `play` can bail out is above
	-- this line, and a context raised by a reveal that then returned would blank the lobby for good.
	holdingScreen = true
	UI.setContext(CONTEXT, true, "WheelReveal")

	local reduced = UIAnim.isReduced()
	local chargeAt = RISE + SETTLE
	-- When the wheel has finished running down and the taps start being listened for. `burstAt` is not
	-- a time any more — the player decides it — so it stays out of reach until `fire` names it, and
	-- every "has it blown yet" test below is a comparison against that.
	local openAt = chargeAt + (if reduced then 0.2 else tier.charge)
	local burstAt = math.huge
	local tau = math.max(tier.charge, 0.3) / 3
	local landY = -(viewHeight(camera, WHEEL_DIST) * 0.5 + radius)
	local turnsAtCharge = SPIN * chargeAt
	local endAt = math.huge
	local exiting = false
	local notch = math.huge
	local taps, crack, crackShown, lastTap, joltAt = 0, 0, 0, -1, -1
	local follow: { { inst: Instance, cf: CFrame, model: boolean } } = {}
	local t0 = os.clock()

	cue("Turbo 1", 0.45, 1.1)
	spinner = SoundKit.get("Wheel Spin")
	if spinner then
		spinner.Looped = true
		spinner.Volume = 0.45
		spinner.Parent = SoundService
		spinner:Play()
	end

	local function follows(inst: Instance, cf: CFrame, isModel: boolean)
		inst.Parent = model
		table.insert(follow, { inst = inst, cf = cf, model = isModel })
	end

	task.delay(RISE, function()
		if token == my then
			cue("Wheel Hit", 0.55, 0.9)
		end
	end)

	local function fire()
		if token ~= my or burstAt < math.huge then
			return
		end
		burstAt = os.clock() - t0
		endAt = burstAt + CARD_IN + HOLD
		if promptPulse then
			promptPulse()
			promptPulse = nil
		end
		if prompt then
			prompt.Visible = false
		end
		if spinner then
			spinner:Destroy()
			spinner = nil
		end
		cue("Wall Slam", 0.45)
		cue(if tier.gold then "Victory Sting" else "Logo Sting", 0.6)
		light.Brightness = 10
		-- The shared ability bursts, adopted into camera space: they animate size and transparency
		-- only, so re-parenting them and driving the pose from the loop is all the move costs.
		local ball = VFX.burstSphere(Vector3.zero, Color3.new(1, 1, 1), radius * 0.3, radius * 2.6, 0.35)
		follows(ball, CFrame.new(0, 0, -WHEEL_DIST), false)
		for i = 1, tier.rings do
			task.delay((i - 1) * 0.1, function()
				if token ~= my then
					return
				end
				local ring = VFX.burstRing(Vector3.zero, accent, radius * 0.5, radius * (2 + i), 0.55)
				-- burstRing lies flat; a shockwave coming AT the camera has to stand up to face it.
				follows(ring, CFrame.new(0, 0, -WHEEL_DIST) * CFrame.Angles(0, math.rad(90), 0), false)
			end)
		end
		-- The tier's own authored stand rig, brought down to a couple of wheel-widths. It was drawn
		-- around a garage podium — 22 to 31 studs across — and at arm's length that is a wall of
		-- particles with the card somewhere inside it.
		local tierRig = RarityVfx.play(CFrame.new(), look.rarity, HOLD, model)
		if tierRig then
			local _, rigSize = tierRig:GetBoundingBox()
			tierRig:ScaleTo(tierRig:GetScale() * (radius * 3 / math.max(rigSize.X, rigSize.Z)))
			follows(tierRig, CFrame.new(0, -radius * 0.6, -WHEEL_DIST - 1), true)
		end

		task.delay(0.06, function()
			if token ~= my then
				return
			end
			cue("Coin", 0.5)
			local stops = {}
			for _, face in faces do
				UIAnim.fadeTree(face, 0, 0.18)
				table.insert(stops, AbilityCard.dress(face, look.rarity))
			end
			shine = function()
				for _, stop in stops do
					stop()
				end
			end
		end)
	end

	-- One press, wherever it came from. Before the wheel has run down it does nothing (the arrival is
	-- not skippable — it is what tells you there is something to open); during the tap phase it prises
	-- the lid; once the card has settled it closes the whole thing.
	local function press()
		local t = os.clock() - t0
		if t - lastTap < TAP_GAP then
			return
		end
		lastTap = t
		if burstAt < math.huge then
			if t >= burstAt + CARD_IN + SKIP_AFTER then
				endAt = t
			end
			return
		end
		if t < openAt then
			return
		end
		taps += 1
		joltAt = t
		crack = clamp01(taps / tier.taps)
		if taps >= tier.taps then
			return fire()
		end
		-- Pitched up per tap, so the lid audibly gives.
		cue("Crate Hit", 0.5, 0.9 + taps * 0.18)
		cue("Lap", 0.2, 1.6)
	end

	pressHook = press
	skipConn = UserInputService.InputBegan:Connect(function(input, processed)
		if processed or token ~= my then
			return
		end
		if input.KeyCode == Enum.KeyCode.ButtonA or input.KeyCode == Enum.KeyCode.Return
			or input.KeyCode == Enum.KeyCode.Space
		then
			press()
		end
	end)

	task.delay(openAt, function()
		if token ~= my or burstAt < math.huge then
			return
		end
		if prompt then
			prompt.Visible = true
			UIAnim.punch(prompt, 1.25)
			promptPulse = UIAnim.pulse(prompt, 1.08, 0.9)
		end
		cue("Timer Tick", 0.3, 0.8)
	end)

	task.delay(openAt + TAP_WAIT, function()
		if token == my then
			fire()
		end
	end)

	loop = RunService.RenderStepped:Connect(function(dt)
		if token ~= my then
			return
		end
		local cam = Workspace.CurrentCamera
		if not cam then
			return
		end
		-- The camera can be swapped out from under a reveal (a match starting, a preview taking over).
		if model.Parent ~= cam then
			model.Parent = cam
		end
		local camCF = cam.CFrame
		local t = os.clock() - t0

		if rainbow then
			local hue = RarityConfig.rainbowColor(t)
			light.Color = hue
			for _, face in faces do
				local kind = face:FindFirstChild("Kind", true)
				if kind then
					kind.TextColor3 = hue
				end
			end
		end

		local turns, omega
		if t < chargeAt then
			turns, omega = SPIN * t, SPIN
		else
			-- One exponential run-down: the entry rate is the rate the wheel arrived at, so the spin
			-- never jumps, and the tier's charge is the only knob for how many turns that buys. It is
			-- never cut off — by the time it is waiting for taps it is drifting, not spinning.
			local since = t - chargeAt
			omega = SPIN * math.exp(-since / tau)
			turns = turnsAtCharge + SPIN * tau * (1 - math.exp(-since / tau))
		end
		if reduced then
			turns, omega = 0, 0
		end
		if spinner then
			spinner.PlaybackSpeed = 0.55 + omega / SPIN * 0.7
		end
		-- Notches only once the wheel is slow enough to read as individual clicks; the decay does the
		-- rest, so the clatter thins out on its own.
		if t < openAt and omega < 1.2 then
			local at = math.floor(turns * 4)
			if at ~= notch then
				if notch ~= math.huge then
					cue("Lap", 0.16, 2.1)
				end
				notch = at
			end
		end

		local y = 0
		if t < RISE then
			y = landY * (1 - easeOutQuad(clamp01(t / RISE)))
		elseif t < chargeAt then
			-- Lands hard and rebounds: one decaying half-bounce, not a settle.
			local u = (t - RISE) / SETTLE
			y = -radius * 0.22 * math.sin(math.pi * u) * math.exp(-2.5 * u)
		elseif t >= openAt and burstAt == math.huge then
			-- Breathing while it waits to be tapped. A wheel sitting dead still reads as a broken
			-- animation, not as something asking to be pressed.
			y = radius * 0.05 * math.sin((t - openAt) * 2.2)
		end

		local shake = 0
		if t >= chargeAt and t < openAt then
			shake = radius * 0.035 * (clamp01((t - chargeAt) / math.max(openAt - chargeAt, 0.01)) ^ 2)
		end
		local jitter = Vector3.new(
			(math.random() - 0.5) * shake,
			(math.random() - 0.5) * shake,
			0
		)
		-- The recoil from a tap: the wheel takes the hit toward the camera and rocks back out of it.
		local jolt = math.max(0, 1 - (t - joltAt) / 0.22) ^ 2
		local wheelCF = camCF
			* CFrame.new(Vector3.new(0, y, -WHEEL_DIST + jolt * radius * 0.4) + jitter)
			-- Tilt first, spin second: the spin has to run about the wheel's own axle, not the camera's.
			* CFrame.Angles(TILT_X + jolt * 0.1, TILT_Y + jolt * 0.16, 0)
			* CFrame.Angles(0, 0, turns * math.pi * 2)

		crackShown += (crack - crackShown) * math.min(1, dt * 9)
		local gap = crackShown * radius * 0.5
		local twist = crackShown * 0.5

		local blown = clamp01((t - burstAt) / 0.6)
		for _, piece in pieces do
			local part = piece.part
			if blown <= 0 then
				-- Prised apart along the axle and counter-twisted, like a screw top coming off.
				part.CFrame = wheelCF
					* CFrame.new(0, 0, piece.side * gap * piece.lead)
					* CFrame.Angles(0, 0, piece.side * twist * piece.lead)
					* piece.offset
			else
				local push = easeOutQuad(blown) * radius * 3.5 * piece.lead
				part.CFrame = wheelCF
					* CFrame.new(piece.dir * push)
					* CFrame.Angles(piece.tumble.X * blown, piece.tumble.Y * blown, piece.tumble.Z * blown)
					* piece.offset
				-- The floor is the only piece that does not leave: it hangs on as the wall the card comes
				-- out of, and clears on its own once the card is up.
				part.Transparency = if piece.lead == 0
					then clamp01((t - burstAt) / 1.4)
					else math.min(1, blown * 1.5)
			end
		end

		core.CFrame = camCF * CFrame.new(0, 0, -WHEEL_DIST)
		if blown <= 0 then
			core.Size = Vector3.one * radius * (0.2 + crackShown * 0.9)
			core.Transparency = 1 - crackShown * 0.8
			-- DARK until the burst. The core is Neon, which is emissive without being a light source —
			-- so the seam still glows on its own, and the shell keeps the shading that makes its tread
			-- and spokes read. A real light in here washes the whole wheel out from the inside.
			light.Brightness = 0
		else
			core.Transparency = 1
			light.Brightness = 10 * math.exp(-(t - burstAt) * 3.5)
		end
		for _, entry in follow do
			local at = camCF * entry.cf
			if entry.model then
				(entry.inst :: Model):PivotTo(at)
			else
				(entry.inst :: BasePart).CFrame = at
			end
		end

		local shut = clamp01(t / RISE)
		if exiting then
			shut *= 1 - clamp01((t - endAt) / OUT)
		end
		curtain.CFrame = camCF * CFrame.new(0, 0, -CURTAIN_DIST)
		curtain.Transparency = 1 - DIM * shut
		flash.CFrame = camCF * CFrame.new(0, 0, -FLASH_DIST)
		flash.Transparency = if t < burstAt then 1 else math.min(1, (t - burstAt) / 0.3)

		if t >= burstAt then
			local u = clamp01((t - burstAt - 0.06) / CARD_IN)
			local e = easeOutBack(u)
			local settled = t - (burstAt + 0.06 + CARD_IN)
			local bob, tilt = 0, 0
			if settled > 0 then
				bob = radius * 0.05 * math.sin(settled * 1.7)
				tilt = 0.05 * math.sin(settled * 1.1)
			end
			card.CFrame = camCF
				* CFrame.new(0, radius * 0.3 * (1 - e) + bob, -WHEEL_DIST + (WHEEL_DIST - CARD_DIST) * e)
				* CFrame.Angles(tilt * 0.4, math.rad(900) * (1 - u) ^ 2 + tilt, 0)
		else
			card.CFrame = camCF * CFrame.new(0, 0, -WHEEL_DIST)
		end

		if t >= endAt and not exiting then
			exiting = true
			for _, face in faces do
				UIAnim.fadeTree(face, 1, OUT)
			end
			task.delay(OUT + 0.05, function()
				if token == my then
					WheelReveal.stop()
				end
			end)
		end
	end)

	return true
end

function WheelReveal:Start()
	-- The rig is parked on the camera, so nothing else tears it down: a zone change while one is up
	-- would otherwise carry a spinning wheel into a race.
	Transitions.register("WheelReveal", {
		zones = { Transitions.Zone.Lobby, Transitions.Zone.Queue, Transitions.Zone.Garage },
		exit = WheelReveal.stop,
		audit = function()
			if rig then
				return "a wheel reveal is still on the camera"
			end
			return if holdingScreen then `still holds the {CONTEXT} context` else nil
		end,
	})

	Network.OnClientEvent("WheelReveal"):Connect(function(reward)
		if type(reward) == "table" then
			WheelReveal.play(reward)
		end
	end)
end

return WheelReveal
