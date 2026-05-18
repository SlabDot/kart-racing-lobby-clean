--[[
	Themed primitives built on top of Create. Each returns an Instance.
	Edit this file to reskin the entire UI — Screens reach for these, not raw
	Instance.new.
--]]

local e        = require(script.Parent:WaitForChild("Create"))
local Theme    = require(script.Parent:WaitForChild("Theme"))
local Platform = require(script.Parent:WaitForChild("Platform"))
local Anim     = require(script.Parent:WaitForChild("Anim"))

local Primitives = {}

-- Min size that a button must be on touch so a finger reliably hits it.
-- Apple HIG says 44pt, Roblox's own touch targets sit around 48 — we use 44
-- as the floor and let buttons grow larger naturally.
local TAP_MIN = Platform.TapTargetMin

-- Inflate a UDim2 so the offset components are at least `min` on both axes.
-- Scale components untouched; only used on touch to enforce min hit size
-- without messing with desktop layouts.
local function ensureMinOffset(size: UDim2, min: number): UDim2
	local x = size.X
	local y = size.Y
	local newX = (x.Scale == 0 and x.Offset < min) and UDim.new(0, min) or x
	local newY = (y.Scale == 0 and y.Offset < min) and UDim.new(0, min) or y
	if newX == x and newY == y then return size end
	return UDim2.new(newX, newY)
end

function Primitives.Panel(props)
	props = props or {}
	props.BackgroundColor3 = props.BackgroundColor3 or Theme.Colors.Panel
	props.BorderSizePixel = 0
	props.Corner = props.Corner or Theme.CornerRadius
	props.Stroke = props.Stroke or {
		Color = Theme.Colors.PanelStroke,
		Thickness = Theme.StrokeThickness,
		Transparency = 0.3,
	}
	return e("Frame", props)
end

function Primitives.Label(props)
	props = props or {}
	props.BackgroundTransparency = props.BackgroundTransparency or 1
	props.Font = props.Font or Theme.FontRegular
	props.TextColor3 = props.TextColor3 or Theme.Colors.Text
	props.TextSize = props.TextSize or 16
	props.TextXAlignment = props.TextXAlignment or Enum.TextXAlignment.Left
	props.TextYAlignment = props.TextYAlignment or Enum.TextYAlignment.Center
	return e("TextLabel", props)
end

function Primitives.Stat(props)
	-- props: { caption, value, valueColor, valueRef, frameProps }
	local frameProps = props.frameProps or {}
	frameProps.BackgroundTransparency = 1
	frameProps.Layout = {
		Type = "UIListLayout",
		FillDirection = Enum.FillDirection.Vertical,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, 2),
	}
	frameProps.Children = {
		Primitives.Label({
			Text = props.caption or "",
			TextColor3 = Theme.Colors.TextMuted,
			TextSize = 12,
			Size = UDim2.new(1, 0, 0, 14),
			LayoutOrder = 1,
		}),
		Primitives.Label({
			Text = tostring(props.value or ""),
			TextColor3 = props.valueColor or Theme.Colors.Text,
			Font = Theme.Font,
			TextSize = 22,
			Size = UDim2.new(1, 0, 0, 26),
			LayoutOrder = 2,
			Ref = props.valueRef,
		}),
	}
	return e("Frame", frameProps)
end

function Primitives.Button(props)
	props = props or {}
	props.BackgroundColor3 = props.BackgroundColor3 or Theme.Colors.Accent
	props.AutoButtonColor = props.AutoButtonColor ~= false
	props.BorderSizePixel = 0
	props.Font = props.Font or Theme.Font
	props.TextColor3 = props.TextColor3 or Theme.Colors.Background
	props.TextSize = props.TextSize or 16
	props.Corner = props.Corner or Theme.CornerRadius
	if Platform.IsTouch() and props.Size then
		props.Size = ensureMinOffset(props.Size, TAP_MIN)
	end
	-- Auto-bind press/hover/release feedback via Anim.BindButton. Authors
	-- opt out by passing `Feedback = false` (e.g. for invisible hit-area
	-- buttons or buttons that drive their own tween chain like the Shop
	-- cards). The bind itself is idempotent so wrapping primitives that
	-- already had ad-hoc feedback won't double-fire.
	local wantsFeedback = props.Feedback ~= false
	props.Feedback = nil  -- never assigned as a TextButton property
	local btn = e("TextButton", props)
	if wantsFeedback then Anim.BindButton(btn) end
	return btn
end

-- BindAutoScale — attaches a UIScale that keeps a frame's authored
-- content fitting a runtime cell size. Pattern: design the inside at
-- one reference resolution (refSize), let this binding compute
-- `min(actualX/refX, actualY/refY)` and apply it as a UIScale. The
-- frame's children stay laid out as authored; the whole composite
-- shrinks/grows uniformly to fit its actual parent cell.
--
-- This is what Roblox's own UI uses for grid items (catalog tiles,
-- avatar editor squares) where rewriting every internal element to
-- scale-based would be more code than it's worth.
--
-- Reconnects on AbsoluteSize change so it adapts when the parent
-- layout (UIGridLayout, UIListLayout, viewport resize) updates.
function Primitives.BindAutoScale(frame, refSize, minScale, maxScale)
	minScale = minScale or 0.35
	maxScale = maxScale or 2.0
	local s = frame:FindFirstChild("__AutoFitScale")
	if not (s and s:IsA("UIScale")) then
		s = Instance.new("UIScale")
		s.Name = "__AutoFitScale"
		s.Parent = frame
	end
	local function update()
		local sz = frame.AbsoluteSize
		if sz.X <= 0 or sz.Y <= 0 then return end
		local sx = sz.X / refSize.X
		local sy = sz.Y / refSize.Y
		s.Scale = math.clamp(math.min(sx, sy), minScale, maxScale)
	end
	frame:GetPropertyChangedSignal("AbsoluteSize"):Connect(update)
	update()
	return s
end

-- ScaleLabel — TextLabel with TextScaled + UITextSizeConstraint baked
-- in. Pair with a scale-based Size to get text that fills its box,
-- clamped to a sane range. Default range covers the usable phone (10pt)
-- to 4K (96pt) spectrum.
function Primitives.ScaleLabel(props)
	props = props or {}
	local minTS = props.MinTextSize or 10
	local maxTS = props.MaxTextSize or 96
	props.MinTextSize = nil
	props.MaxTextSize = nil
	props.TextScaled = props.TextScaled ~= false  -- default true
	local children = props.Children or {}
	table.insert(children, e("UITextSizeConstraint", {
		MinTextSize = minTS,
		MaxTextSize = maxTS,
	}))
	props.Children = children
	return Primitives.Label(props)
end

-- ScaleButton — Button with TextScaled label, a tap-target floor on
-- touch, and configurable min/max absolute sizes. Pair with scale-based
-- Size for buttons that adapt to their container.
--
-- Example: a Ready button that's 22% of the modal's width, 7% tall, but
-- never smaller than 200×48 and never larger than 420×80:
--   ScaleButton({ Size = UDim2.fromScale(0.22, 0.07),
--                 MinX = 200, MinY = 48,
--                 MaxX = 420, MaxY = 80, Text = "Ready" })
function Primitives.ScaleButton(props)
	props = props or {}
	local minTS = props.MinTextSize or 12
	local maxTS = props.MaxTextSize or 40
	props.MinTextSize = nil
	props.MaxTextSize = nil
	props.TextScaled = props.TextScaled ~= false  -- default true

	-- Pull size-constraint inputs out before passing to Button. Touch
	-- gets a 44pt min height floor (Platform.TapTargetMin) unless the
	-- caller specified a larger MinY.
	local minX = props.MinX
	local minY = math.max(props.MinY or 0, Platform.IsTouch() and Platform.TapTargetMin or 0)
	local maxX = props.MaxX
	local maxY = props.MaxY
	props.MinX, props.MinY, props.MaxX, props.MaxY = nil, nil, nil, nil

	local children = props.Children or {}
	table.insert(children, e("UITextSizeConstraint", {
		MinTextSize = minTS, MaxTextSize = maxTS,
	}))
	if minX or minY > 0 or maxX or maxY then
		table.insert(children, e("UISizeConstraint", {
			MinSize = Vector2.new(minX or 0, minY or 0),
			MaxSize = Vector2.new(maxX or math.huge, maxY or math.huge),
		}))
	end
	props.Children = children
	return Primitives.Button(props)
end

-- FitContainer — a frame that fills its parent at a given scale, padded
-- inward from the edges. Use as the root of a modal so the layout always
-- adapts to the viewport instead of measuring in absolute pixels.
--
-- Example: 80% of viewport, with internal layout, max 1400px wide on
-- a 4K monitor.
--   FitContainer({ ScaleX = 0.86, ScaleY = 0.78, MaxX = 1400 })
function Primitives.FitContainer(props)
	props = props or {}
	local sx = props.ScaleX or 0.86
	local sy = props.ScaleY or 0.78
	local frameProps = {
		Name = props.Name or "FitContainer",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(sx, sy),
		BackgroundTransparency = props.BackgroundTransparency or 1,
		BackgroundColor3 = props.BackgroundColor3,
		BorderSizePixel = 0,
		Ref = props.Ref,
		Children = props.Children,
		Layout = props.Layout,
		Padding = props.Padding,
	}
	-- Clamp absolute size if requested so 4K monitors don't get an absurd
	-- block and tiny phones don't shrink the modal into illegibility.
	if props.MinX or props.MinY or props.MaxX or props.MaxY then
		frameProps.Children = frameProps.Children or {}
		local sc = Instance.new("UISizeConstraint")
		if props.MinX or props.MinY then
			sc.MinSize = Vector2.new(props.MinX or 0, props.MinY or 0)
		end
		if props.MaxX or props.MaxY then
			sc.MaxSize = Vector2.new(props.MaxX or math.huge, props.MaxY or math.huge)
		end
		table.insert(frameProps.Children, sc)
	end
	return e("Frame", frameProps)
end

-- AspectFrame — a frame that keeps a fixed width:height ratio regardless
-- of how its parent stretches. Use for cards, portraits, anything whose
-- proportions matter visually.
function Primitives.AspectFrame(props)
	props = props or {}
	local ratio = props.AspectRatio or 1
	props.AspectRatio = nil
	local children = props.Children or {}
	table.insert(children, e("UIAspectRatioConstraint", {
		AspectRatio = ratio,
		DominantAxis = props.DominantAxis or Enum.DominantAxis.Width,
		AspectType   = props.AspectType   or Enum.AspectType.FitWithinMaxSize,
	}))
	props.Children = children
	return e("Frame", props)
end

-- ScaleGrid — a UIGridLayout whose cells are scale-sized so the grid
-- always fits its parent. `cols` and `rows` define the intended grid
-- dimensions; cells get `1/cols` (minus gap) width and `1/rows` (minus
-- gap) height. Pair with AspectFrame children to keep card proportions.
function Primitives.ScaleGrid(props)
	props = props or {}
	local cols  = props.Cols  or 4
	local rows  = props.Rows  or 2
	local gap   = props.GapScale or 0.012  -- 1.2% of grid by default
	-- (1 - (cols-1)*gap) / cols → exact cell width that distributes gaps.
	local cellW = (1 - (cols - 1) * gap) / cols
	local cellH = (1 - (rows - 1) * gap) / rows
	return e("UIGridLayout", {
		CellSize        = UDim2.fromScale(cellW, cellH),
		CellPadding     = UDim2.fromScale(gap, gap),
		SortOrder       = Enum.SortOrder.LayoutOrder,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		VerticalAlignment   = Enum.VerticalAlignment.Center,
		FillDirectionMaxCells = cols,
	})
end

-- IconButton — square button intended for icons (gear, close, tab icons).
-- Uses UIAspectRatioConstraint so the icon stays square at any scale; on
-- touch the size is clamped up to TAP_MIN.
function Primitives.IconButton(props)
	props = props or {}
	local size = props.Size or UDim2.fromOffset(36, 36)
	if Platform.IsTouch() then size = ensureMinOffset(size, TAP_MIN) end
	props.Size = size
	props.AspectRatio = 1
	return Primitives.Button(props)
end

return Primitives
