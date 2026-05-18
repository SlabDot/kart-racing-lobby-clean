--[[
	Global responsive UIScale.

	Every ScreenGui mounted through Component:Mount gets a UIScale auto-
	attached to each of its top-level GuiObject children. All those scales
	share a single value driven by the camera viewport size, so the entire
	HUD shrinks proportionally on small (mobile) viewports without each
	screen having to opt in.

	Why per-child instead of one global UIScale on the ScreenGui:
	UIScale only takes effect under a GuiObject — parenting it to a
	LayerCollector is silently ignored. Attaching one per top-level child
	is the simplest reliable equivalent.

	Why this stacks with existing animation UIScales (Shop card hover,
	Traits pulse, RoundIntro entrance, PhaseFlash, etc.) without breaking
	them: those scales live on nested GuiObjects deeper than the top-level
	children, so they multiply with this one instead of fighting it.

	Tuning: BASELINE is the viewport size at which every panel renders at
	its authored (offset) size. Smaller viewports scale down toward
	MIN_SCALE; larger viewports cap at MAX_SCALE so desktop never grows.
--]]

local Platform = require(script.Parent:WaitForChild("Platform"))
local Tokens   = require(script.Parent:WaitForChild("Tokens"))

local MARKER = "__ResponsiveScale"

-- Screens can set the LayerCollector attribute "SkipResponsiveScale" to
-- opt out — used by screens that have a hand-tuned mobile layout where a
-- global multiplier would double-shrink.

local ResponsiveScale = {}

-- Weak set of live UIScale instances. Weak keys let Lua collect entries
-- once the underlying instance is destroyed with its parent screen.
local _scales: { [UIScale]: true } = setmetatable({}, { __mode = "k" }) :: any
local _current = 1
local _started = false

local function computeScale(viewport: Vector2): number
	if viewport.X <= 0 or viewport.Y <= 0 then return 1 end
	local cfg = Tokens.ResponsiveScale
	local baseline = Platform.IsTouch() and cfg.BaselineTouch or cfg.BaselineDesktop
	local s = math.min(viewport.X / baseline.X, viewport.Y / baseline.Y)
	return math.clamp(s, cfg.Min, cfg.Max)
end

local function applyAll()
	for scale in pairs(_scales) do
		if scale.Parent then
			scale.Scale = _current
		end
	end
end

local function bindCamera()
	local cam = workspace.CurrentCamera
	if not cam then return end
	_current = computeScale(cam.ViewportSize)
	applyAll()
	cam:GetPropertyChangedSignal("ViewportSize"):Connect(function()
		_current = computeScale(cam.ViewportSize)
		applyAll()
	end)
end

local function ensureStarted()
	if _started then return end
	_started = true
	bindCamera()
	workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(bindCamera)
end

local function attachToChild(obj: Instance)
	if not obj:IsA("GuiObject") then return end
	if obj:FindFirstChild(MARKER) then return end
	local s = Instance.new("UIScale")
	s.Name = MARKER
	s.Scale = _current
	s.Parent = obj
	_scales[s] = true
end

function ResponsiveScale.Attach(screenGui: Instance)
	if not screenGui:IsA("LayerCollector") then return end
	if screenGui:GetAttribute("SkipResponsiveScale") then return end
	ensureStarted()
	for _, child in ipairs(screenGui:GetChildren()) do
		attachToChild(child)
	end
	screenGui.ChildAdded:Connect(attachToChild)
end

-- Re-bind whenever the platform bucket changes so toggling between
-- desktop/touch (e.g., plugging in a bluetooth keyboard mid-session)
-- picks up the new baseline.
Platform.OnBucketChanged(function()
	local cam = workspace.CurrentCamera
	if not cam then return end
	_current = computeScale(cam.ViewportSize)
	applyAll()
end)

return ResponsiveScale
