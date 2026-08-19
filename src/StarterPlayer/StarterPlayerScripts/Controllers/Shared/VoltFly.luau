--!strict
--@title: VoltFly
--[[@description:
	The "you just earned Volts" cue: bolt icons burst out of wherever the reward happened, hang, then
	snap into the Volts pill, which punches as they land — and only then does the balance roll. Driven
	by the balance itself (CurrencyHudController), so every source is covered by one animation: a pickup
	swept off the track, a lap banked, an ability landing, a race payout, a quest.

	`hint()` is how a source says where in the world it came from; without a fresh one the burst starts
	from the middle of the screen.

	SELF-CONTAINED ON PURPOSE. The bolts are BUILT here, on an overlay of this module's own, and sized
	off the viewport — nothing about the burst waits on the authored HUD being resolved, visible or
	measurable. The pill is read for exactly two things, both optional: the live Image (so re-arting the
	wallet carries into the cue) and where to fly to when it is on screen. Cloning the pill's icon was
	the original design and the cue simply never played, because it could only take that clone while the
	pill was up — which it is not for the whole race.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local UI = require(script.Parent:WaitForChild("UI"))
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local VoltFly = {}

local player = Players.LocalPlayer

local DISPLAY_ORDER = 145 -- over the HUD, under Notice's toasts (150)
local HINT_LIFE = 0.6
local MAX_LIVE = 28
local FLIGHT = 0.62
local STAGGER = 0.05
local LAND_TIMEOUT = 2.4 -- the balance must roll even if the overlay is torn down mid-flight
local CHIP_HOLD = 1
local FALLBACK_DOCK = Vector2.new(0.94, 0.28) -- clear of the leaderboard corner

-- The authored pill's art, as a constant. Only reached for if the pill can't be read at all.
local BOLT_IMAGE = "rbxassetid://105792403924122"

-- Sized off the SHORTER screen edge: a bolt crossing the whole screen has to read at a glance, and a
-- fraction of the viewport is the only measure that holds on a phone and on an ultrawide alike.
local BOLT_FRACTION = 0.15
local BOLT_MIN, BOLT_MAX = 56, 220

-- The wallet's own reaction. It SWELLS as soon as a burst sets off — reading as "something is coming"
-- rather than only reacting once it arrives — holds while bolts are inbound, and takes a hard kick per
-- landing before settling back.
local PILL_SWELL = 1.13
local PILL_HIT = 1.32

-- The path: a burst OUT of the source, a beat hanging there, then a hard suck into the wallet.
local KICK = 0.4 -- how far out the burst throws, as a fraction of the distance to the wallet
local SPREAD = 70 -- pixels the bolts scatter over as they appear
local HANG = 0.32 -- fraction of the flight spent drifting before the pull takes over

local overlay: ScreenGui? = nil
local hintAt = 0
local hintWorld = Vector3.zero
local warned = false

local function viewport(): Vector2
	local camera = Workspace.CurrentCamera
	return if camera then camera.ViewportSize else Vector2.new(1280, 720)
end

local function screenSize(): Vector2
	return if overlay and overlay.AbsoluteSize.X > 1 then overlay.AbsoluteSize else viewport()
end

local function boltSize(): number
	local size = screenSize()
	return math.clamp(math.min(size.X, size.Y) * BOLT_FRACTION, BOLT_MIN, BOLT_MAX)
end

-- The pill the balance is CURRENTLY drawn on, set by CurrencyHudController. The garage ships a wallet
-- of its own and the lobby one is hidden behind the showroom, so without this a burst fired in the
-- garage measured the hidden pill, failed `pillOnScreen`, and paid out as a chip in the corner.
-- `.Parent` guarded: the garage's pill dies with a rebuilt garage, and the lobby one is the fallback.
local boundPill: Frame? = nil

local function pillFrame(): Frame?
	if boundPill and boundPill.Parent then
		return boundPill
	end
	local hud = UI.get("CurrencyHUD")
	local frame = hud and hud:FindFirstChild("VoltPill")
	return if frame and frame:IsA("Frame") then frame else nil
end

-- The whole ancestor chain, not just the pill: CurrencyHUD is a FRAME inside the LobbyUI container and
-- a context hides it by clearing ITS Visible — the pill underneath stays Visible and keeps reporting a
-- perfectly good AbsolutePosition nobody can see.
local function pillOnScreen(frame: Frame?): boolean
	if not frame or frame.AbsoluteSize.X <= 1 then
		return false
	end
	local node: Instance? = frame
	while node do
		if node:IsA("ScreenGui") then
			return node.Enabled
		end
		if node:IsA("GuiObject") and not node.Visible then
			return false
		end
		node = node.Parent
	end
	return false
end

-- Read every time rather than cached: the Image property is readable whether or not the pill is on
-- screen, so there is nothing here that can get stuck holding an empty value.
local function boltImage(): string
	local frame = pillFrame()
	local source = frame and frame:FindFirstChild("IconImage")
	if source and source:IsA("ImageLabel") and source.Image ~= "" then
		return source.Image
	end
	return BOLT_IMAGE
end

local function makeBolt(px: number): ImageLabel
	local bolt = Instance.new("ImageLabel")
	bolt.Name = "Bolt"
	bolt.BackgroundTransparency = 1
	bolt.AnchorPoint = Vector2.new(0.5, 0.5)
	bolt.Size = UDim2.fromOffset(px, px)
	bolt.ScaleType = Enum.ScaleType.Fit
	bolt.Image = boltImage()
	bolt.ZIndex = 2
	return bolt
end

-- The overlay deliberately does NOT ignore the topbar inset, and the source point comes from
-- WorldToScreenPoint (which accounts for it) rather than WorldToViewportPoint. That puts the pill's raw
-- AbsolutePosition, the world projection and this overlay's own Offsets in ONE coordinate space, so
-- nothing here does inset arithmetic — the class of bug where every bolt lands 36px off the wallet.
local function ensureOverlay(): ScreenGui?
	if overlay and overlay.Parent then
		return overlay
	end
	local playerGui = player:FindFirstChildOfClass("PlayerGui")
	if not playerGui then
		return nil
	end
	local screen = Instance.new("ScreenGui")
	screen.Name = "VoltFly"
	screen.ResetOnSpawn = false
	screen.IgnoreGuiInset = false
	screen.DisplayOrder = DISPLAY_ORDER
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	screen.Parent = playerGui
	overlay = screen
	return screen
end

-- ── the +N chip, for when the pill isn't on screen ───────────────────────────
local chip: Frame? = nil
local chipLabel: TextLabel? = nil
local chipTotal = 0
local chipToken = 0

local function ensureChip(): Frame?
	if chip and chip.Parent then
		return chip
	end
	local screen = ensureOverlay()
	if not screen then
		return nil
	end
	-- A readout, not the burst: well under the in-flight size, or a "+40" ends up taller than the lap
	-- counter it sits beside.
	local badge = boltSize() * 0.45

	local frame = Instance.new("Frame")
	frame.Name = "VoltChip"
	frame.AnchorPoint = Vector2.new(0.5, 0.5)
	frame.BackgroundTransparency = 1
	frame.Size = UDim2.fromOffset(badge * 4, badge * 1.2)
	frame.Visible = false

	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Horizontal
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.VerticalAlignment = Enum.VerticalAlignment.Center
	layout.Padding = UDim.new(0, 4)
	layout.Parent = frame

	local icon = makeBolt(badge)
	icon.AnchorPoint = Vector2.zero
	icon.LayoutOrder = 1
	icon.Parent = frame

	local label = Instance.new("TextLabel")
	label.Name = "Amount"
	label.LayoutOrder = 2
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromOffset(badge * 2.6, badge)
	label.Font = Enum.Font.GothamBlack
	label.TextScaled = true
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextColor3 = Color3.fromRGB(255, 226, 96)
	label.Text = ""
	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 2
	stroke.Color = Color3.fromRGB(20, 18, 6)
	stroke.Parent = label
	label.Parent = frame

	frame.Parent = screen
	chip, chipLabel = frame, label
	return frame
end

local function bumpChip(dock: Vector2, amount: number)
	local frame = ensureChip()
	if not (frame and chipLabel) then
		return
	end
	chipTotal += amount
	chipLabel.Text = `+{chipTotal}`
	frame.Position = UDim2.fromOffset(dock.X, dock.Y)
	-- Reset before showing: a bump landing inside the previous chip's fade would otherwise re-show a
	-- node that is still on its way to fully transparent.
	UIAnim.fadeTree(frame, 0, 0)
	frame.Visible = true
	UIAnim.punch(frame, 1.14)

	chipToken += 1
	local token = chipToken
	task.delay(CHIP_HOLD, function()
		if token ~= chipToken or not frame.Parent then
			return
		end
		chipTotal = 0
		UIAnim.fadeTree(frame, 1, 0.25, function()
			if token == chipToken then
				frame.Visible = false
				UIAnim.fadeTree(frame, 0, 0)
			end
		end)
	end)
end

-- ── flight ───────────────────────────────────────────────────────────────────
type Fly = {
	icon: ImageLabel,
	from: Vector2,
	kick: Vector2, -- where the burst throws it before the wallet starts pulling
	wait: number,
	t: number,
	spin: number,
	size: number, -- per-bolt jitter, so a burst doesn't read as one sprite stamped eight times
}

local flying: { Fly } = {}
local stepConn: RBXScriptConnection? = nil
local onLanded: (() -> ())? = nil
local swelled = false

-- Recomputed every frame: the pill slides between its lobby, garage and race docks, and a burst
-- launched during the slide must still arrive on it.
local function dockPoint(): (Vector2, boolean)
	local frame = pillFrame()
	if pillOnScreen(frame) then
		local f = frame :: Frame
		return f.AbsolutePosition + f.AbsoluteSize * 0.5, true
	end
	local size = screenSize()
	return Vector2.new(size.X * FALLBACK_DOCK.X, size.Y * FALLBACK_DOCK.Y), false
end

function VoltFly.setPill(frame: Frame?)
	if frame == boundPill then
		return
	end
	-- Swapped mid-flight, the pill being left behind keeps the swell it was holding.
	if swelled then
		local was = pillFrame()
		if was then
			UIAnim.scaleTo(was, 1)
		end
		swelled = false
	end
	boundPill = frame
end

-- Bumped whenever a callback is armed, so a burst's failsafe timeout can only ever fire ITS OWN
-- callback and never the one a later burst has since armed.
local landToken = 0

local function fireLanded(token: number?)
	if token and token ~= landToken then
		return
	end
	local fn = onLanded
	onLanded = nil
	if fn then
		task.spawn(fn)
	end
end

local function step(dt: number)
	local dock, onPill = dockPoint()
	local landed = 0

	-- Swelled from HERE rather than from burst(): in a race the wallet is revealed on the same frame the
	-- burst starts, so at launch it has no layout yet and always measures as absent. This catches the
	-- first frame it is genuinely up, which is well before anything lands.
	if onPill and not swelled and #flying > 0 then
		local frame = pillFrame()
		if frame then
			swelled = true
			UIAnim.scaleTo(frame, PILL_SWELL)
		end
	end

	for i = #flying, 1, -1 do
		local fly = flying[i]
		if not fly.icon.Parent then
			table.remove(flying, i)
			continue
		end
		if fly.wait > 0 then
			fly.wait -= dt
			continue
		end
		local t = math.min(fly.t + dt / FLIGHT, 1)
		fly.t = t

		local a
		if t < HANG then
			a = (t / HANG) * 0.22 -- drift: barely any ground covered while the burst plays
		else
			local k = (t - HANG) / (1 - HANG)
			a = 0.22 + k * k * 0.78 -- pull: accelerating all the way in
		end
		-- Cubic bezier: p1 throws the bolt OUT of where it was earned, p2 sits back along the approach so
		-- the last stretch comes in straight and fast.
		local p1 = fly.from + fly.kick
		local p2 = dock + (fly.from - dock) * 0.18
		local inv = 1 - a
		local at = fly.from * (inv * inv * inv)
			+ p1 * (3 * inv * inv * a)
			+ p2 * (3 * inv * a * a)
			+ dock * (a * a * a)
		fly.icon.Position = UDim2.fromOffset(at.X, at.Y)
		fly.icon.Rotation += fly.spin * dt

		-- Springs open past full size, holds, then is swallowed by the pill.
		local scale
		if t < 0.16 then
			local k = t / 0.16
			scale = (0.3 + 1.05 * k) * (1 + 0.25 * math.sin(k * math.pi))
		elseif t < 0.78 then
			scale = 1.35
		else
			scale = 1.35 - (t - 0.78) / 0.22 * 0.85
		end
		local px = fly.size * scale
		fly.icon.Size = UDim2.fromOffset(px, px)

		if t >= 1 then
			fly.icon:Destroy()
			table.remove(flying, i)
			landed += 1
		end
	end

	if landed > 0 then
		if onPill then
			local frame = pillFrame()
			if frame then
				-- punch() snaps the scale up and always springs back to 1, so the hold is re-targeted right
				-- after it — otherwise every landing flattens the wallet while bolts are still inbound.
				UIAnim.punch(frame, PILL_HIT)
				UIAnim.scaleTo(frame, if #flying > 0 then PILL_SWELL else 1)
			end
		end
		fireLanded()
	end

	if #flying == 0 and stepConn then
		stepConn:Disconnect()
		stepConn = nil
		if swelled then
			swelled = false
			local frame = pillFrame()
			if frame then
				UIAnim.scaleTo(frame, 1) -- the pill can be hidden mid-flight; never leave it parked swollen
			end
		end
	end
end

-- Where on screen the reward happened. Fresh hints only — a stale one would launch a quest payout from
-- the last pickup swept off the track.
function VoltFly.hint(world: Vector3)
	hintWorld, hintAt = world, os.clock()
end

local function origin(): Vector2
	local size = screenSize()
	local camera = Workspace.CurrentCamera
	if camera and os.clock() - hintAt <= HINT_LIFE then
		-- ToScreenPoint, not ToViewportPoint: the overlay respects the topbar inset and this is the one
		-- projection that does too.
		local point, visible = camera:WorldToScreenPoint(hintWorld)
		if visible and point.Z > 0 then
			return Vector2.new(point.X, point.Y)
		end
	end
	return Vector2.new(size.X * 0.5, size.Y * 0.55)
end

-- Fly `amount` Volts into the wallet. Returns false when it could not play at all, so the caller can
-- fall back to updating the balance immediately; otherwise `onLand` fires as the first bolt arrives.
function VoltFly.burst(amount: number, onLand: (() -> ())?): boolean
	if amount <= 0 or UIAnim.isReduced() then
		return false
	end
	local screen = ensureOverlay()
	if not screen then
		if not warned then
			warned = true
			warn("[VoltFly] no PlayerGui — the Volts cue is off for this session")
		end
		return false
	end

	local dock = dockPoint()
	local start = origin()
	local count = math.min(math.clamp(2 + math.floor(amount / 25), 3, 10), MAX_LIVE - #flying)
	if count <= 0 then
		return false
	end

	-- Chained rather than replaced: a second payout landing mid-flight must not cancel the roll the
	-- first one owes the balance.
	local previous = onLanded
	landToken += 1
	local token = landToken
	onLanded = function()
		if previous then
			previous()
		end
		if onLand then
			onLand()
		end
		-- Asked again HERE, not reused from launch: the wallet is revealed on the same frame the burst
		-- starts and has not been laid out yet, so at launch it always measures as absent. By the time
		-- the bolts arrive it is up, and the chip is only correct if it really never appeared.
		local landDock, landOnPill = dockPoint()
		if not landOnPill then
			bumpChip(landDock, amount)
		end
	end

	-- The burst is thrown around a full circle but biased AWAY from the wallet, so the bolts visibly
	-- break outward first instead of setting off down the path they are about to take.
	local px = boltSize()
	local travel = (dock - start).Magnitude
	local away = if travel > 1 then (start - dock).Unit else Vector2.new(0, -1)
	local reach = math.clamp(travel * KICK, px * 1.5, 420)

	for i = 1, count do
		local angle = (i - 1) / count * math.pi * 2 + math.random() * 0.6
		local fan = Vector2.new(math.cos(angle), math.sin(angle))
		local from = start + fan * SPREAD * (0.4 + math.random() * 0.6)
		local size = px * (0.82 + math.random() * 0.36)

		local icon = makeBolt(size * 0.3)
		icon.Position = UDim2.fromOffset(from.X, from.Y)
		icon.Rotation = math.random(-40, 40)
		icon.Parent = screen

		table.insert(flying, {
			icon = icon,
			from = from,
			kick = (fan * 0.55 + away).Unit * reach * (0.7 + math.random() * 0.6),
			wait = (i - 1) * STAGGER,
			t = 0,
			spin = math.random(-220, 220),
			size = size,
		})
	end

	if not stepConn then
		stepConn = RunService.RenderStepped:Connect(step)
	end
	task.delay(LAND_TIMEOUT, fireLanded, token)
	return true
end

return VoltFly
