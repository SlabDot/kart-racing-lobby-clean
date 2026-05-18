--[[
	Platform — single source of truth for input/viewport buckets.

	Every screen that wants to render differently on mobile imports this
	instead of re-implementing `isTouchOnly()` and inspecting the camera.
	Consolidates the duplicated helpers that used to live in HUD, Shop,
	ItemBench, SettingsButton, StatueTooltip.

	Buckets:
	  "phone"   — touch-only AND smallest viewport dimension < 600
	  "tablet"  — touch-only AND smallest viewport dimension >= 600
	  "desktop" — has keyboard

	Use `Platform.IsTouch()` for "should I use tap interactions" (covers
	both phone + tablet). Use `Platform.IsMobile()` (phone-only) to gate
	the most aggressive layout collapses — tablets have room for the
	desktop layout, they just need bigger tap targets.

	Safe area accounts for Roblox's mobile chrome:
	  Top:     36px (system TopBar — IgnoreGuiInset already skips this,
	           but transient overlays should still respect it)
	  Bottom-left:  ~190x190 thumbstick safe zone
	  Bottom-right: ~120x120 jump-button safe zone
--]]

local UserInputService = game:GetService("UserInputService")

local TAP_TARGET_MIN = 44
local PHONE_MAX_DIM  = 600

local Platform = {}

Platform.TapTargetMin = TAP_TARGET_MIN

local _listeners: { (string) -> () } = {}
local _currentBucket: string? = nil

local function viewport(): Vector2
	local cam = workspace.CurrentCamera
	return cam and cam.ViewportSize or Vector2.new(1920, 1080)
end

function Platform.GetViewport(): Vector2
	return viewport()
end

function Platform.IsTouch(): boolean
	return UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled
end

function Platform.IsMobile(): boolean
	if not Platform.IsTouch() then return false end
	local vp = viewport()
	return math.min(vp.X, vp.Y) < PHONE_MAX_DIM
end

function Platform.IsTablet(): boolean
	return Platform.IsTouch() and not Platform.IsMobile()
end

function Platform.IsDesktop(): boolean
	return not Platform.IsTouch()
end

function Platform.GetBucket(): string
	if Platform.IsDesktop() then return "desktop" end
	if Platform.IsMobile()  then return "phone"   end
	return "tablet"
end

-- Inset values to subtract from the corresponding edge when placing
-- something against it on touch devices. Desktop returns all zeros.
function Platform.SafeArea(): { top: number, bottom: number, left: number, right: number }
	if Platform.IsDesktop() then
		return { top = 0, bottom = 0, left = 0, right = 0 }
	end
	return {
		top    = 36,
		-- Bottom is the worst zone: thumbstick on the left, jump on the right.
		-- Any centered panel pinned to the bottom needs to clear both.
		bottom = 200,
		left   = 200,
		right  = 130,
	}
end

local function recomputeBucket()
	local bucket = Platform.GetBucket()
	if bucket == _currentBucket then return end
	_currentBucket = bucket
	for _, fn in ipairs(_listeners) do
		task.spawn(fn, bucket)
	end
end

-- Fires when the bucket changes (e.g., user rotates device or attaches a
-- bluetooth keyboard). Returns a disconnect function.
function Platform.OnBucketChanged(fn: (string) -> ()): () -> ()
	table.insert(_listeners, fn)
	return function()
		for i, l in ipairs(_listeners) do
			if l == fn then table.remove(_listeners, i) break end
		end
	end
end

local function bindCamera()
	local cam = workspace.CurrentCamera
	if not cam then return end
	cam:GetPropertyChangedSignal("ViewportSize"):Connect(recomputeBucket)
end

_currentBucket = Platform.GetBucket()
bindCamera()
workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(bindCamera)
UserInputService:GetPropertyChangedSignal("KeyboardEnabled"):Connect(recomputeBucket)
UserInputService:GetPropertyChangedSignal("TouchEnabled"):Connect(recomputeBucket)

return Platform
