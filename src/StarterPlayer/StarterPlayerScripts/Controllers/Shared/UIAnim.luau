--!nonstrict
--@title: UIAnim
--@description:
--	Lifecycle-free GUI motion helpers on top of spr (physics springs, no fixed durations, clean
--	interrupts). Same API as before — bindButton / popIn / popOut / fillBar / flash keep working —
--	but everything now springs and overshoots instead of easing on a timer. New enter/exit/slide
--	helpers drive menu open/close. Require on demand.

local TweenService = game:GetService("TweenService")

local spr = require(script.Parent:WaitForChild("spr"))

local UIAnim = {}

-- Settings "Reduced Motion": when on, every helper jumps straight to its end state (still runs
-- onDone / hides), so no springs animate.
local reduced = false
function UIAnim.setReduced(on: boolean)
	reduced = on == true
end

local HOVER_SCALE = 1.06
local PRESS_SCALE = 0.92
local POP_SCALE = 0.85

-- Spring presets: {dampingRatio, frequencyHz}. Lower damping = more overshoot; higher freq = snappier.
local SNAP = { 0.82, 9 } -- button hover/press: quick, barely overshoots
local POP = { 0.5, 4.4 } -- pop-in: lively overshoot then settle
local SETTLE = { 0.75, 6 } -- pop-out / retract: fast, no fussy bounce
local SOFT = { 1, 5 } -- fades: critically damped, no overshoot
local FILL = { 1, 4.5 } -- progress bars

local FLASH = TweenInfo.new(0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local FLASH_COLOR = Color3.fromRGB(255, 209, 92)

local function ensureScale(gui: GuiObject): UIScale
	local s = gui:FindFirstChildOfClass("UIScale")
	if not s then
		s = Instance.new("UIScale")
		s.Parent = gui
	end
	return s
end

local function springScale(uiScale: UIScale, target: number, preset: { number })
	if reduced then
		spr.stop(uiScale, "Scale")
		uiScale.Scale = target
		return
	end
	spr.target(uiScale, preset[1], preset[2], { Scale = target })
end

-- popIn/popOut can race (a panel re-opened mid-close). Each call bumps a generation stamp; a
-- pending popOut only hides if its generation is still current, so a newer popIn can cancel it.
local function bumpGen(gui: GuiObject): number
	local g = (gui:GetAttribute("_uiAnimGen") or 0) + 1
	gui:SetAttribute("_uiAnimGen", g)
	return g
end

function UIAnim.bindButton(button: GuiButton, opts: { hover: number?, press: number? }?): () -> ()
	opts = opts or {}
	-- Authored buttons sometimes ship with Active=false, which silently blocks Activated (the press
	-- feedback still fires via InputBegan, so it looks responsive but does nothing). Anything we bind
	-- feedback to is meant to be clicked, so force it interactive.
	button.Active = true
	local hover = opts.hover or HOVER_SCALE
	local press = opts.press or PRESS_SCALE
	local scale = ensureScale(button)
	local held = false

	local conns: { RBXScriptConnection } = {}
	table.insert(conns, button.MouseEnter:Connect(function()
		if not held then springScale(scale, hover, SNAP) end
	end))
	table.insert(conns, button.MouseLeave:Connect(function()
		held = false
		springScale(scale, 1, SNAP)
	end))
	table.insert(conns, button.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			held = true
			springScale(scale, press, SNAP)
		end
	end))
	table.insert(conns, button.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			if held then
				held = false
				springScale(scale, hover, POP) -- release with a little pop
			end
		end
	end))

	return function()
		for _, c in conns do c:Disconnect() end
		table.clear(conns)
		spr.stop(scale, "Scale")
	end
end

function UIAnim.popIn(gui: GuiObject)
	bumpGen(gui)
	local scale = ensureScale(gui)
	spr.stop(scale, "Scale")
	scale.Scale = POP_SCALE
	gui.Visible = true
	springScale(scale, 1, POP)
end

function UIAnim.popOut(gui: GuiObject, onDone: (() -> ())?)
	local scale = ensureScale(gui)
	local gen = bumpGen(gui)
	if reduced then
		scale.Scale = POP_SCALE
		gui.Visible = false
		if onDone then onDone() end
		return
	end
	springScale(scale, POP_SCALE, SETTLE)
	spr.completed(scale, function()
		-- Stale if a popIn (or another popOut) superseded this one; leave the newer state alone.
		if gui:GetAttribute("_uiAnimGen") ~= gen then
			return
		end
		gui.Visible = false
		if onDone then onDone() end
	end)
end

-- Slide + fade a CanvasGroup in from `dir` ("up"/"down"/"left"/"right", default "up"). offset in px.
local DIR_OFFSET: { [string]: Vector2 } = {
	up = Vector2.new(0, 1),
	down = Vector2.new(0, -1),
	left = Vector2.new(1, 0),
	right = Vector2.new(-1, 0),
}

function UIAnim.enter(group: CanvasGroup, dir: string?, offset: number?)
	local d = DIR_OFFSET[dir or "up"] or DIR_OFFSET.up
	local px = offset or 28
	local rest = group:GetAttribute("_uiAnimHome")
	local home = if typeof(rest) == "UDim2" then rest :: UDim2 else group.Position
	group:SetAttribute("_uiAnimHome", home)
	if reduced then
		spr.stop(group)
		group.Position = home
		group.GroupTransparency = 0
		group.Visible = true
		return
	end
	spr.stop(group)
	group.Position = home + UDim2.fromOffset(math.round(d.X * px), math.round(d.Y * px))
	group.GroupTransparency = 1
	group.Visible = true
	spr.target(group, POP[1], POP[2], { Position = home })
	spr.target(group, SOFT[1], SOFT[2], { GroupTransparency = 0 })
end

function UIAnim.exit(group: CanvasGroup, dir: string?, offset: number?, onDone: (() -> ())?)
	local d = DIR_OFFSET[dir or "up"] or DIR_OFFSET.up
	local px = offset or 28
	local rest = group:GetAttribute("_uiAnimHome")
	local home = if typeof(rest) == "UDim2" then rest :: UDim2 else group.Position
	local away = home + UDim2.fromOffset(math.round(d.X * px), math.round(d.Y * px))
	if reduced then
		group.Visible = false
		group.Position = home
		if onDone then onDone() end
		return
	end
	spr.target(group, SETTLE[1], SETTLE[2], { Position = away })
	spr.target(group, SOFT[1], SOFT[2], { GroupTransparency = 1 })
	spr.completed(group, function()
		group.Visible = false
		group.Position = home
		if onDone then onDone() end
	end)
end

-- Spring a CanvasGroup's GroupTransparency (open/close fades, cinematic dim). onDone (if given)
-- fires when the fade settles — but only if it wasn't re-targeted meanwhile (a close cancelled by
-- a re-open), so an interrupted fade-out can't run its hide.
function UIAnim.fade(group: CanvasGroup, alpha: number, snappy: boolean?, onDone: (() -> ())?)
	local target = math.clamp(alpha, 0, 1)
	if reduced then
		group.GroupTransparency = target
		if onDone then onDone() end
		return
	end
	spr.target(group, SOFT[1], if snappy then 8 else SOFT[2], { GroupTransparency = target })
	if onDone then
		spr.completed(group, function()
			if math.abs(group.GroupTransparency - target) < 0.02 then
				onDone()
			end
		end)
	end
end

-- A quick scale "punch": kick to `to` then spring back to 1 (juice on open / confirm).
function UIAnim.punch(gui: GuiObject, to: number?)
	local scale = ensureScale(gui)
	spr.stop(scale, "Scale")
	scale.Scale = to or 1.08
	springScale(scale, 1, POP)
end

-- The authored resting Position, captured once (before we ever offset it) so drift animations
-- always spring back to the right spot even after an interrupted close.
local function homeOf(frame: GuiObject): UDim2
	local h = frame:GetAttribute("_uiAnimHome")
	if typeof(h) == "UDim2" then
		return h :: UDim2
	end
	frame:SetAttribute("_uiAnimHome", frame.Position)
	return frame.Position
end

-- Rich modal entrance for a CENTER-anchored frame: rises up from `drop` px below + scales in with
-- a spring overshoot. Reads as "the panel assembles and settles" instead of a flat appear.
function UIAnim.riseIn(frame: GuiObject, drop: number?)
	bumpGen(frame)
	local home = homeOf(frame)
	local scale = ensureScale(frame)
	if reduced then
		spr.stop(scale, "Scale")
		spr.stop(frame, "Position")
		scale.Scale = 1
		frame.Position = home
		frame.Visible = true
		return
	end
	spr.stop(scale, "Scale")
	spr.stop(frame, "Position")
	scale.Scale = 0.9
	frame.Position = home + UDim2.fromOffset(0, drop or 26)
	frame.Visible = true
	springScale(scale, 1, POP)
	spr.target(frame, POP[1], POP[2], { Position = home })
end

-- Retract a riseIn'd frame: sink + shrink, then hide (unless a re-open superseded it).
function UIAnim.sinkOut(frame: GuiObject, drop: number?, onDone: (() -> ())?)
	local home = homeOf(frame)
	local gen = bumpGen(frame)
	local scale = ensureScale(frame)
	if reduced then
		scale.Scale = 1
		frame.Visible = false
		frame.Position = home
		if onDone then onDone() end
		return
	end
	springScale(scale, 0.92, SETTLE)
	spr.target(frame, SETTLE[1], SETTLE[2], { Position = home + UDim2.fromOffset(0, drop or 22) })
	spr.completed(frame, function()
		if frame:GetAttribute("_uiAnimGen") ~= gen then
			return -- a newer riseIn took over; leave it
		end
		frame.Visible = false
		frame.Position = home
		if onDone then onDone() end
	end)
end

function UIAnim.fillBar(fill: GuiObject, alpha: number)
	alpha = math.clamp(alpha, 0, 1)
	if reduced then
		fill.Size = UDim2.new(alpha, 0, 1, 0)
		fill.Position = UDim2.new(alpha / 2, 0, 0.5, 0)
		return
	end
	spr.target(fill, FILL[1], FILL[2], {
		Size = UDim2.new(alpha, 0, 1, 0),
		Position = UDim2.new(alpha / 2, 0, 0.5, 0),
	})
end

function UIAnim.flash(gui: GuiObject, color: Color3?)
	local stroke = gui:FindFirstChild("UIAnimFlash") :: UIStroke?
	local owned = false
	if not stroke then
		stroke = Instance.new("UIStroke")
		stroke.Name = "UIAnimFlash"
		stroke.Thickness = 3
		stroke.Parent = gui
		owned = true
	end
	stroke.Color = color or FLASH_COLOR
	stroke.Transparency = 0

	local out = TweenService:Create(stroke, FLASH, { Transparency = 1 })
	out.Completed:Connect(function()
		if owned and stroke then stroke:Destroy() end
	end)
	out:Play()
end

return UIAnim
