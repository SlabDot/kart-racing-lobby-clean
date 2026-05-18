--[[
	Anim — centralized UI transitions, staggered reveals, and button feedback.

	The previous pattern was "every screen Mount slaps a finished tree onto
	the player's gui": panels popped in instantly with no entrance, button
	clicks had no tactile feedback, and the visual feel was inconsistent
	from screen to screen. This module collects all of that in one place
	so the entire UI shares a coherent motion language driven by Tokens.

	Three responsibilities:

	1. Transition presets (Fade, Scale, FadeScale, SlideUp, SlideDown, None)
	   that drive a root GuiObject in or out. Each preset cleans up after
	   itself: enter ends at the resting visual state, exit ends with the
	   element ready to be hidden / destroyed.

	2. Stagger — open a panel and let its top-level children appear in
	   sequence (a "steps" entrance) rather than all at once. Keeps complex
	   panels (Shop, RightPanel) from feeling visually overwhelming.

	3. ButtonFX — one consistent press/hover/release feel for every
	   Primitives.Button. Buttons authored before this still work; the
	   feedback is additive and opt-out via `Feedback = false`.

	Integration:
	  • Component.lua reads self.Transitions = { enter, exit, duration,
	    stagger } and runs them automatically on Mount / SetEnabled /
	    Destroy. Default is "None" so legacy screens are unchanged.
	  • Primitives.Button auto-binds ButtonFX unless opted out.

	Performance notes (Roblox):
	  • Each preset uses a single TweenService tween per affected property,
	    not per-frame heartbeat updates.
	  • Stagger uses task.delay rather than nested tweens to avoid tween
	    object churn.
	  • UIScale instances are reused (added once on first enter, kept on
	    the element afterward) so we don't thrash Instance.new on rapid
	    SetEnabled toggles (e.g. mobile shell tab rapid-tap).
--]]

local TweenService = game:GetService("TweenService")
local Tokens   = require(script.Parent:WaitForChild("Tokens"))
local Platform = require(script.Parent:WaitForChild("Platform"))

local Anim = {}

-- ── Internal: find or create the per-root UIScale used by scale-based presets.
local ANIM_SCALE_NAME = "__AnimScale"
local function ensureScale(root: GuiObject): UIScale
	local s = root:FindFirstChild(ANIM_SCALE_NAME)
	if s and s:IsA("UIScale") then return s end
	s = Instance.new("UIScale")
	s.Name  = ANIM_SCALE_NAME
	s.Scale = 1
	s.Parent = root
	return s
end

local function tween(inst, dur, props, style, dir)
	local info = TweenInfo.new(
		dur,
		style or Enum.EasingStyle.Quad,
		dir   or Enum.EasingDirection.Out
	)
	local tw = TweenService:Create(inst, info, props)
	tw:Play()
	return tw
end

-- ── Helpers to capture/restore a root's "rest" properties ─────────────
-- Some presets temporarily mutate Transparency or Position; we snapshot
-- the authored values once per element so an exit-then-enter cycle lands
-- back at the original state instead of drifting.
local function getRest(root)
	local cache = root:FindFirstChild("__AnimRest")
	if cache and cache:IsA("Configuration") then return cache end
	cache = Instance.new("Configuration")
	cache.Name = "__AnimRest"
	cache.Parent = root
	-- Save once, on first capture only.
	if root:IsA("GuiObject") then
		cache:SetAttribute("BackgroundTransparency", root.BackgroundTransparency)
		cache:SetAttribute("Position", root.Position)
	end
	return cache
end

local function readRest(root, key, fallback)
	local cache = getRest(root)
	local v = cache:GetAttribute(key)
	return v ~= nil and v or fallback
end

-- ── Presets ───────────────────────────────────────────────────────────
-- Each preset signature: (root: GuiObject, dur: number) -> Tween|nil
-- The returned tween's .Completed is what callers chain off. Returning
-- nil means "no animation needed, treat as instant".

local Presets = {}

Presets.None = {
	enter = function(_root, _dur) return nil end,
	exit  = function(_root, _dur) return nil end,
}

Presets.Fade = {
	enter = function(root, dur)
		local rest = readRest(root, "BackgroundTransparency", 0)
		root.BackgroundTransparency = 1
		return tween(root, dur, { BackgroundTransparency = rest })
	end,
	exit = function(root, dur)
		return tween(root, dur, { BackgroundTransparency = 1 })
	end,
}

Presets.Scale = {
	enter = function(root, dur)
		local s = ensureScale(root)
		s.Scale = Tokens.Anim.ScaleStart
		-- Two-stage: quick overshoot then settle. The settle is a follow-up
		-- tween chained on Completed so we honor the caller's onComplete.
		local up = tween(s, dur * 0.55, { Scale = Tokens.Anim.ScalePeak },
			Enum.EasingStyle.Back, Enum.EasingDirection.Out)
		up.Completed:Connect(function(st)
			if st ~= Enum.PlaybackState.Completed then return end
			tween(s, dur * 0.45, { Scale = Tokens.Anim.ScaleRest },
				Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
		end)
		return up
	end,
	exit = function(root, dur)
		local s = ensureScale(root)
		return tween(s, dur, { Scale = Tokens.Anim.ScaleStart },
			Enum.EasingStyle.Quad, Enum.EasingDirection.In)
	end,
}

Presets.FadeScale = {
	enter = function(root, dur)
		local s = ensureScale(root)
		s.Scale = Tokens.Anim.ScaleStart
		local restAlpha = readRest(root, "BackgroundTransparency", 0)
		root.BackgroundTransparency = 1
		tween(s, dur, { Scale = Tokens.Anim.ScaleRest },
			Enum.EasingStyle.Back, Enum.EasingDirection.Out)
		return tween(root, dur, { BackgroundTransparency = restAlpha })
	end,
	exit = function(root, dur)
		local s = ensureScale(root)
		tween(s, dur, { Scale = Tokens.Anim.ScaleStart })
		return tween(root, dur, { BackgroundTransparency = 1 })
	end,
}

local function slidePreset(dy: number)
	return {
		enter = function(root, dur)
			local restPos = readRest(root, "Position", root.Position)
			root.Position = restPos + UDim2.fromOffset(0, dy)
			return tween(root, dur, { Position = restPos },
				Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
		end,
		exit = function(root, dur)
			local restPos = readRest(root, "Position", root.Position)
			return tween(root, dur, { Position = restPos + UDim2.fromOffset(0, dy) },
				Enum.EasingStyle.Quad, Enum.EasingDirection.In)
		end,
	}
end

Presets.SlideUp   = slidePreset( Tokens.Anim.SlideOffset.default or 40)
Presets.SlideDown = slidePreset(-(Tokens.Anim.SlideOffset.default or 40))

function Anim.Run(root: GuiObject, presetName: string, direction: string, dur: number?)
	local preset = Presets[presetName] or Presets.None
	local fn = preset[direction]
	if not fn then return nil end
	local d = dur or Tokens.Pick(direction == "enter" and Tokens.Anim.EnterDur or Tokens.Anim.ExitDur)
	return fn(root, d)
end

-- ── Stagger ───────────────────────────────────────────────────────────
-- Run `presetName` (enter only — staggered exit doesn't read well in
-- practice) on each top-level GuiObject child of `parent`, offset by
-- `gap` seconds. Returns a function that cancels pending staggers if
-- the panel is closed mid-reveal.
function Anim.Stagger(parent: Instance, presetName: string, dur: number?, gap: number?)
	gap = gap or Tokens.Pick(Tokens.Anim.StaggerGap)
	dur = dur or Tokens.Pick(Tokens.Anim.EnterDur)
	local cancelled = false
	local i = 0
	for _, child in ipairs(parent:GetChildren()) do
		if child:IsA("GuiObject") then
			local order = i
			task.delay(order * gap, function()
				if cancelled or not child.Parent then return end
				Anim.Run(child, presetName, "enter", dur)
			end)
			i += 1
		end
	end
	return function() cancelled = true end
end

-- ── ButtonFX ──────────────────────────────────────────────────────────
-- Attach press/hover/release feedback to a GuiButton. Idempotent — safe
-- to call multiple times; subsequent calls return the existing binding.
-- On touch, hover is omitted (no MouseEnter on touch); the press feedback
-- still fires from InputBegan touch.
local BOUND_MARKER = "__AnimButtonBound"

function Anim.BindButton(button: GuiButton, opts: { hover: boolean?, press: boolean? }?)
	if not button:IsA("GuiButton") then return end
	if button:GetAttribute(BOUND_MARKER) then return end
	button:SetAttribute(BOUND_MARKER, true)
	opts = opts or {}
	local doHover = opts.hover ~= false
	local doPress = opts.press ~= false

	local s = ensureScale(button)
	-- "Rest" tracks where the button should settle: 1 normally, HoverScale
	-- while a desktop cursor is over it. Press dips below rest briefly.
	local rest = 1

	local function tweenTo(target, dur, style, dir)
		tween(s, dur, { Scale = target }, style, dir)
	end

	if doHover and not Platform.IsTouch() then
		button.MouseEnter:Connect(function()
			rest = Tokens.Anim.BtnHoverScale
			tweenTo(rest, Tokens.Anim.BtnPressDur * 1.5)
		end)
		button.MouseLeave:Connect(function()
			rest = 1
			tweenTo(rest, Tokens.Anim.BtnReleaseDur)
		end)
	end

	if doPress then
		button.MouseButton1Down:Connect(function()
			tweenTo(Tokens.Anim.BtnPressScale, Tokens.Anim.BtnPressDur,
				Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
		end)
		button.MouseButton1Up:Connect(function()
			tweenTo(rest, Tokens.Anim.BtnReleaseDur,
				Enum.EasingStyle.Back, Enum.EasingDirection.Out)
		end)
		-- Touch path: MouseButton1Down doesn't fire reliably on all
		-- platforms — InputBegan/Ended cover it.
		button.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.Touch then
				tweenTo(Tokens.Anim.BtnPressScale, Tokens.Anim.BtnPressDur)
			end
		end)
		button.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.Touch then
				tweenTo(rest, Tokens.Anim.BtnReleaseDur,
					Enum.EasingStyle.Back, Enum.EasingDirection.Out)
			end
		end)
	end
end

Anim.Presets = Presets  -- exposed for screens that want to introspect
return Anim
