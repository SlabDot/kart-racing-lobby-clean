--!nonstrict
--@title: Celebrate
--[[@description:
	The full-screen payoff, for a moment too big for the panel that raised it: a word that slams onto
	the screen, a wash of colour behind it, rays thrown out from the middle and confetti falling over
	everything. Its own overlay above the HUD, swept when it finishes.

	Pure helper, no Init/Start. `play()` returns stop(); calling play again supersedes the last one.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Log = require(game:GetService("ReplicatedStorage").Scripts.Log)
local RarityConfig = require(game:GetService("ReplicatedStorage").Config.RarityConfig)
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))
local UiSound = require(script.Parent:WaitForChild("UiSound"))
local Haptics = require(script.Parent:WaitForChild("Haptics"))

local Celebrate = {}

local player = Players.LocalPlayer

-- Over the win screen and the HUD, under VoltFly's bolts (145) and Notice's toasts (150) -- a level-up
-- must not cover the wallet answering the Volts it just paid.
local DISPLAY_ORDER = 144

-- THE PRIZE IS THE MIDDLE OF THE SCREEN. It is drawn here, at screen scale, rather than inside the
-- small authored card the win panel ships -- that card is a strip 0.36 wide built to sit under a stat
-- panel, and no amount of scaling makes a strip read as a centrepiece.
local PRIZE_SIZE = 0.3 -- of screen HEIGHT; square, so it reads the same on a phone and a monitor
local PRIZE_Y = 0.47
local NAME_Y = 0.68
local SOCKET_PULSE = 1.09
local PRIZE_SLAM = 2.4
local PRIZE_ROCK = 9
local PRIZE_ROCK_TIME = 0.42
local RING_GROW = 3.2
local RING_TIME = 0.5

local WASH_ALPHA = 0.55
local WORD_SLAM = 3.2
local WORD_ROCK = 6 -- degrees it lands tilted at, rocked out as it settles
local WORD_ROCK_TIME = 0.55
local RAYS = 14
local RAY_WIDTH = 0.035 -- screen fractions: these are BUILT at screen scale, never copied from a
local RAY_LENGTH = 1.9 -- card-relative node, whose numbers would mean something else here
local PIECES = 80
-- Tuned by simulating the launch: at the first numbers (spread 1.5, gravity 1.15) only 8 of 64 pieces
-- were still on screen when the burst ended -- they left sideways in the first third of a second and
-- the celebration was over before anyone saw it. These keep ~55 of 80 in frame the whole way, rising
-- to about the top of the screen and falling off the bottom, which is what confetti is meant to do.
local GRAVITY = 0.85 -- screen heights per second squared
local SPREAD = 0.45 -- launch speed, screen heights per second

-- Festive rather than tiered: the confetti says "something good happened", and a level-up is the same
-- good thing whatever the prize under it happens to be.
local CONFETTI = {
	Color3.fromRGB(255, 80, 80),
	Color3.fromRGB(255, 214, 110),
	Color3.fromRGB(80, 220, 120),
	Color3.fromRGB(90, 170, 255),
	Color3.fromRGB(220, 120, 255),
}

local overlay: ScreenGui? = nil
local stage: Frame? = nil -- everything is built in HERE, not in the ScreenGui: see Interactable below
local token = 0

local STAGE = "CelebrateStage"

-- Configure a stage frame. It is a plain full-bleed frame, and the ONE thing that matters is
-- Interactable: it covers everything, and left hit-testable it turns every button under it into a
-- dead zone -- the rematch bar sits right there. `Interactable` takes the frame AND its subtree out
-- of the hit test, which `Active` alone does not, and it is a GuiObject property, NOT a ScreenGui one
-- (setting it on the layer throws).
local function dressStage(frame: Frame)
	frame.Name = STAGE
	frame.BackgroundTransparency = 1
	frame.Size = UDim2.fromScale(1, 1)
	frame.Position = UDim2.fromScale(0, 0)
	frame.AnchorPoint = Vector2.zero
	frame.Interactable = false
end

-- The stage. Given a `host`, the celebration is drawn INSIDE it rather than in an overlay of its own
-- -- which is not a preference, it is the only thing that works while an exclusive context is up. An
-- EXCLUSIVE context blanks every ScreenGui it has not been told about, and PlayerGui.ChildAdded
-- re-runs that pass, so a brand new ScreenGui created during one is blanked the instant it is
-- parented (see UI.luau, and the same trap written up in VoltFly). The win screen raises `results`.
-- Hosting inside a frame the owning screen already claims sidesteps the whole question.
local function ensureStage(host: GuiObject?): Frame?
	if host then
		if stage and stage.Parent == host then
			return stage
		end
		local found = host:FindFirstChild(STAGE)
		local frame = (found and found:IsA("Frame") and found) or Instance.new("Frame")
		dressStage(frame)
		frame.ZIndex = 50 -- over the host's own art, under nothing it owns
		frame.Parent = host
		stage = frame
		return frame
	end
	if stage and stage.Parent and overlay and overlay.Parent then
		return stage
	end
	local playerGui = player and player:FindFirstChildOfClass("PlayerGui")
	if not playerGui then
		warn("[Celebrate] no PlayerGui — nothing can be drawn")
		return nil
	end
	local screen = Instance.new("ScreenGui")
	screen.Name = "Celebrate"
	screen.ResetOnSpawn = false
	screen.IgnoreGuiInset = true
	screen.DisplayOrder = DISPLAY_ORDER
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	screen.Parent = playerGui

	local frame = Instance.new("Frame")
	dressStage(frame)
	frame.Parent = screen

	overlay, stage = screen, frame
	Log.printf("[Celebrate] overlay built at DisplayOrder %d under %s", DISPLAY_ORDER, playerGui:GetFullName())
	return frame
end

local function wash(root: GuiObject, color: Color3)
	local frame = Instance.new("Frame")
	frame.BackgroundColor3 = color
	frame.BackgroundTransparency = 1 - WASH_ALPHA
	frame.BorderSizePixel = 0
	frame.Size = UDim2.fromScale(1, 1)
	frame.ZIndex = 1
	frame.Parent = root
	UIAnim.springTo(frame, { BackgroundTransparency = 1 }, { 0.6, 4.5 })
end

-- A fan of light out of the middle. Built at SCREEN scale on purpose: the card's own Shine is 2.8x the
-- height of the CARD, and reusing that number here would draw a streak three screens tall.
local function rays(root: GuiObject, image: string?, color: Color3)
	if image == nil or image == "" then
		return
	end
	for i = 1, RAYS do
		local ray = Instance.new("ImageLabel")
		ray.BackgroundTransparency = 1
		ray.Image = image
		ray.ImageColor3 = color
		ray.ImageTransparency = 0.35
		ray.AnchorPoint = Vector2.new(0.5, 0.5)
		ray.Position = UDim2.fromScale(0.5, 0.5)
		ray.Rotation = (i - 1) * (360 / RAYS)
		ray.Size = UDim2.fromScale(RAY_WIDTH * 0.3, RAY_LENGTH * 0.3)
		ray.ZIndex = 2
		ray.Parent = root
		UIAnim.springTo(ray, { Size = UDim2.fromScale(RAY_WIDTH, RAY_LENGTH) }, { 0.9, 5 })
		UIAnim.springTo(ray, { ImageTransparency = 1 }, { 0.9, 4 })
	end
end

local function word(root: GuiObject, text: string, color: Color3)
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.AnchorPoint = Vector2.new(0.5, 0.5)
	label.Position = UDim2.fromScale(0.5, 0.32)
	label.Size = UDim2.fromScale(0.8, 0.16)
	label.Font = Enum.Font.GothamBlack
	label.Text = string.upper(text)
	label.TextColor3 = Color3.new(1, 1, 1)
	label.TextScaled = true
	label.ZIndex = 4
	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 4
	stroke.Color = color
	stroke.Parent = label
	label.Parent = root
	-- The word ARRIVES OVERSIZED and springs down, the way every other big moment in the game lands
	-- (the win word, the starting horn). A word that fades up is a subtitle.
	UIAnim.punch(label, WORD_SLAM)
	UIAnim.fadeTree(label, 1, 0)
	UIAnim.fadeTree(label, 0, 0.1)

	-- ...and then rocks itself still. Driven, not sprung: a spring travels to a target and dies there,
	-- so it can overshoot once but it cannot RING, and ringing is what reads as weight.
	local mine = token
	task.spawn(function()
		local t0 = os.clock()
		while true do
			RunService.RenderStepped:Wait()
			if token ~= mine or not label.Parent then
				return
			end
			local a = (os.clock() - t0) / WORD_ROCK_TIME
			if a >= 1 then
				break
			end
			label.Rotation = math.cos(a * math.pi * 5) * WORD_ROCK * (1 - a)
		end
		label.Rotation = 0
	end)
	return label
end

-- Confetti is DRIVEN, not tweened: each piece carries a velocity and gravity, so they arc and land
-- apart instead of every piece running the same curve at the same time. One loop for all of them, and
-- it ends itself -- no connection to leak and nothing to gate on visibility.
local function confetti(root: GuiObject, mine: number, seconds: number)
	local pieces = {}
	local aspect = 1
	local camera = workspace.CurrentCamera
	if camera then
		local size = camera.ViewportSize
		aspect = if size.Y > 0 then size.X / size.Y else 1
	end
	for i = 1, PIECES do
		local piece = Instance.new("Frame")
		piece.BackgroundColor3 = CONFETTI[(i - 1) % #CONFETTI + 1]
		piece.BorderSizePixel = 0
		piece.AnchorPoint = Vector2.new(0.5, 0.5)
		piece.Size = UDim2.fromScale(0.006, 0.016)
		piece.ZIndex = 3
		piece.Parent = root
		local angle = math.random() * math.pi * 2
		local speed = SPREAD * (0.45 + math.random() * 0.75)
		pieces[i] = {
			node = piece,
			x = 0.5,
			y = 0.42,
			vx = math.cos(angle) * speed / aspect,
			vy = math.sin(angle) * speed - 0.5, -- biased upward, so they rise before they fall
			spin = (math.random() - 0.5) * 900,
			angle = math.random() * 360,
		}
	end

	task.spawn(function()
		local t0 = os.clock()
		while true do
			local dt = RunService.RenderStepped:Wait()
			local elapsed = os.clock() - t0
			if token ~= mine or elapsed >= seconds then
				break
			end
			local fade = math.clamp((elapsed - seconds * 0.55) / (seconds * 0.45), 0, 1)
			for _, p in pieces do
				p.vy += GRAVITY * dt
				p.x += p.vx * dt
				p.y += p.vy * dt
				p.angle += p.spin * dt
				p.node.Position = UDim2.fromScale(p.x, p.y)
				p.node.Rotation = p.angle
				p.node.BackgroundTransparency = fade
			end
		end
		for _, p in pieces do
			p.node:Destroy()
		end
	end)
end

-- ── the prize, centre stage ─────────────────────────────────────────────────
-- Built from nothing rather than cloned from the win panel: this is its own look -- a square tile on
-- the tier's colour, a thick rim, a halo behind it, and the name in the big block face the rest of the
-- game shouts in. Nothing about it is borrowed from a card meant to sit in a corner.
local function socketFrame(root: GuiObject, color: Color3): Frame
	local tile = Instance.new("Frame")
	tile.Name = "Prize"
	tile.AnchorPoint = Vector2.new(0.5, 0.5)
	tile.Position = UDim2.fromScale(0.5, PRIZE_Y)
	tile.Size = UDim2.fromScale(PRIZE_SIZE, PRIZE_SIZE)
	-- White, with the gradient carrying every bit of the colour: a UIGradient MULTIPLIES over the
	-- background, so tinting both would square the tier and land somewhere black.
	tile.BackgroundColor3 = Color3.new(1, 1, 1)
	tile.BackgroundTransparency = 0
	tile.ZIndex = 5
	local ratio = Instance.new("UIAspectRatioConstraint")
	ratio.AspectRatio = 1
	ratio.DominantAxis = Enum.DominantAxis.Height -- square off the HEIGHT, or a wide screen inflates it
	ratio.Parent = tile
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.14, 0)
	corner.Parent = tile
	-- deepGradient, NOT cardGradient: this tile has an icon sitting on it, and the config is explicit
	-- that the saturated card fill drowns anything overlaid with content. It is the same ramp the
	-- in-race ability card wears, for the same reason.
	local ramp = Instance.new("UIGradient")
	ramp.Color = RarityConfig.deepGradient(color)
	ramp.Rotation = RarityConfig.CARD_ROTATION
	ramp.Parent = tile
	local rim = Instance.new("UIStroke")
	rim.Thickness = 5
	rim.Color = Color3.new(1, 1, 1)
	rim.Transparency = 0.25
	rim.Parent = tile

	local halo = Instance.new("Frame")
	halo.Name = "Halo"
	halo.AnchorPoint = Vector2.new(0.5, 0.5)
	halo.Position = UDim2.fromScale(0.5, 0.5)
	halo.Size = UDim2.fromScale(1.35, 1.35)
	halo.BackgroundColor3 = Color3.new(1, 1, 1)
	halo.BackgroundTransparency = 0.72
	halo.ZIndex = 4
	local haloCorner = Instance.new("UICorner")
	haloCorner.CornerRadius = UDim.new(0.5, 0)
	haloCorner.Parent = halo
	local haloRamp = Instance.new("UIGradient")
	haloRamp.Color = RarityConfig.glowGradient(color) -- pale core falling to the tier at the edge
	haloRamp.Rotation = RarityConfig.CARD_ROTATION
	haloRamp.Parent = halo
	halo.Parent = tile
	tile.Parent = root
	return tile
end

-- Open it EMPTY and let it breathe. This is the beat that makes what follows a reveal rather than a
-- label: something has to be visibly about to happen.
function Celebrate.socket(rarity: string?): () -> ()
	local root = ensureStage()
	if not root then
		warn("[Celebrate] socket() with no stage")
		return function() end
	end
	Log.printf("[Celebrate] socket opens (tier %s)", tostring(rarity))
	local old = root:FindFirstChild("Prize")
	if old then
		old:Destroy()
	end
	local tile = socketFrame(root, RarityConfig.color(rarity))
	UIAnim.popIn(tile)
	local stop = UIAnim.pulse(tile, SOCKET_PULSE, 0.3)
	return function()
		stop() -- pulse drives this UIScale every frame; it must let go before the slam springs it
	end
end

-- Fill it. The icon lands in the tile, the name arrives under it, and rings are thrown outward.
function Celebrate.prize(image: string, label: string, rarity: string?, rings: number?)
	local root = ensureStage()
	if not root then
		warn("[Celebrate] prize() with no stage")
		return
	end
	Log.printf("[Celebrate] prize: %s (tier %s, %d rings) image=%s", label, tostring(rarity),
		rings or 1, if image ~= "" then image else "(none)")
	local tile = root:FindFirstChild("Prize") :: Frame?
	if not tile then
		tile = socketFrame(root, RarityConfig.color(rarity))
	end
	local color = RarityConfig.color(rarity)

	local icon = tile:FindFirstChild("Icon") :: ImageLabel?
	if not icon then
		icon = Instance.new("ImageLabel")
		icon.Name = "Icon"
		icon.BackgroundTransparency = 1
		icon.AnchorPoint = Vector2.new(0.5, 0.5)
		icon.Position = UDim2.fromScale(0.5, 0.5)
		icon.Size = UDim2.fromScale(0.78, 0.78)
		icon.ZIndex = 6
		icon.Parent = tile
	end
	icon.Image = image

	local name = root:FindFirstChild("PrizeName") :: TextLabel?
	if not name then
		name = Instance.new("TextLabel")
		name.Name = "PrizeName"
		name.BackgroundTransparency = 1
		name.AnchorPoint = Vector2.new(0.5, 0.5)
		name.Position = UDim2.fromScale(0.5, NAME_Y)
		name.Size = UDim2.fromScale(0.7, 0.085)
		name.Font = Enum.Font.GothamBlack
		name.TextColor3 = Color3.new(1, 1, 1)
		name.TextScaled = true
		name.ZIndex = 6
		local stroke = Instance.new("UIStroke")
		stroke.Thickness = 3
		stroke.Parent = name
		name.Parent = root
	end
	name.Text = label
	local nameStroke = name:FindFirstChildOfClass("UIStroke")
	if nameStroke then
		nameStroke.Color = color
	end

	-- THE BURST. The tile slams from well past its resting size and rings itself still, the rim flashes
	-- and the halo is thrown outward once per tier step.
	UIAnim.punch(tile, PRIZE_SLAM)
	UIAnim.flash(tile, color)
	UIAnim.slideIn(name, Vector2.new(0, 22), { skipFade = true })
	local halo = tile:FindFirstChild("Halo")
	for r = 1, math.max(rings or 1, 1) do
		local wave = halo and halo:Clone()
		if wave then
			wave.Name = "Wave"
			wave.ZIndex = 3
			wave.Parent = tile
			UIAnim.springTo(wave, { Size = UDim2.fromScale(RING_GROW * (1 + (r - 1) * 0.22),
				RING_GROW * (1 + (r - 1) * 0.22)) }, { 0.9, 6 })
			UIAnim.springTo(wave, { BackgroundTransparency = 1 }, { 0.9, 5 })
			task.delay(RING_TIME, function()
				wave:Destroy()
			end)
		end
	end

	local mine = token
	task.spawn(function()
		local t0 = os.clock()
		while true do
			RunService.RenderStepped:Wait()
			if token ~= mine or not tile.Parent then
				return
			end
			local a = (os.clock() - t0) / PRIZE_ROCK_TIME
			if a >= 1 then
				break
			end
			tile.Rotation = math.cos(a * math.pi * 5) * PRIZE_ROCK * (1 - a)
		end
		tile.Rotation = 0
	end)
	UiSound.play(UiSound.REWARD, 0.6, 1)
	Haptics.impulse(0.6)

	-- MEASURED A FRAME LATER, not asserted: a node can be built, parented and logged and still draw
	-- nothing -- zero absolute size, parked off-screen, or sitting in a ScreenGui somebody disabled.
	-- Reading it back after a frame of layout is the only answer that is not a guess.
	task.defer(function()
		if not tile.Parent then
			warn("[Celebrate] the prize tile was destroyed before it drew")
			return
		end
		local size, pos = tile.AbsoluteSize, tile.AbsolutePosition
		local view = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize or Vector2.zero
		Log.printf("[Celebrate] prize DRAWN: %dx%d px at (%d,%d) of %dx%d | visible=%s bgT=%.2f "
			.. "scale=%.2f | overlay=%s enabled=%s order=%d | stage kids=%d",
			size.X, size.Y, pos.X, pos.Y, view.X, view.Y, tostring(tile.Visible),
			tile.BackgroundTransparency,
			(tile:FindFirstChildOfClass("UIScale") and tile:FindFirstChildOfClass("UIScale").Scale) or 1,
			tostring(overlay ~= nil), tostring(overlay and overlay.Enabled),
			(overlay and overlay.DisplayOrder) or -1, #root:GetChildren())
		if size.X < 2 or size.Y < 2 then
			warn("[Celebrate] the prize tile has NO SIZE — that is why nothing is on screen")
		elseif pos.X + size.X < 0 or pos.Y + size.Y < 0 or pos.X > view.X or pos.Y > view.Y then
			warn("[Celebrate] the prize tile is OFF SCREEN")
		elseif overlay and not overlay.Enabled then
			warn("[Celebrate] the overlay ScreenGui is DISABLED — the tile exists but cannot draw")
		end
	end)
	return name
end

export type Opts = {
	word: string?,
	color: Color3?,
	seconds: number?, -- the BURST: how long the confetti falls and the word is up
	-- How long the STAGE lives. A reveal drawn onto it (socket/prize) outlasts the burst -- two prizes
	-- run about six seconds -- and without this the stage was cleared at 2.4s, deleting the prize
	-- mid-reveal. Defaults to `seconds`, and can never be shorter than it.
	hold: number?,
	rayImage: string?, -- the streak to fan out; nothing is drawn without one
	silent: boolean?,
	-- Draw INSIDE this frame instead of in an overlay of this module's own. Required from any surface
	-- that runs under an exclusive context (the win screen does): a new ScreenGui raised during one is
	-- blanked on arrival. Pass a full-bleed frame the owning screen already claims.
	host: GuiObject?,
}

-- Everything at once, over whatever is on screen. Returns stop().
function Celebrate.play(opts: Opts?): () -> ()
	local o = opts or {}
	local root = ensureStage(o.host)
	if not root then
		return function() end
	end
	token += 1
	local mine = token
	root:ClearAllChildren() -- a second celebration replaces the first rather than stacking on it
	if overlay and not o.host then
		overlay.Enabled = true
	end

	local color = o.color or Color3.fromRGB(255, 214, 110)
	local seconds = o.seconds or 2.2
	local hold = math.max(o.hold or seconds, seconds)

	Log.printf("[Celebrate] play: word=%s burst %.2fs, stage %.2fs, reduced=%s, rayImage=%s",
		tostring(o.word), seconds, hold, tostring(UIAnim.isReduced()),
		if o.rayImage and o.rayImage ~= "" then o.rayImage else "(none)")
	wash(root, color)
	if not UIAnim.isReduced() then
		rays(root, o.rayImage, color)
		confetti(root, mine, seconds)
	else
		Log.print("[Celebrate] reduced motion is ON — no rays and no confetti (perf mode?)")
	end
	local label = if o.word then word(root, o.word, color) else nil
	-- The word says its piece and goes; the stage stays for whatever is still being revealed on it.
	if label then
		task.delay(seconds, function()
			if token == mine and label.Parent then
				UIAnim.fadeTree(label, 1, 0.35)
			end
		end)
	end
	if not o.silent then
		UiSound.play(UiSound.REWARD, 0.6, 0.9)
	end
	Haptics.impulse(0.8)

	local function stop()
		if token ~= mine then
			return -- a newer celebration owns the overlay now
		end
		token += 1
		root:ClearAllChildren()
		if overlay and overlay.Parent == root.Parent then
			overlay.Enabled = false -- only ours to switch off; a host's screen belongs to the host
		end
	end
	task.delay(hold, stop)
	return stop
end

return Celebrate
