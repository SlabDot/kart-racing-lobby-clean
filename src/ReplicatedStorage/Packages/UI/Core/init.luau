--!nonstrict
-- UI/Core: imperative Instance builders. Each fn takes a props table, returns
-- the created Instance. Children can be passed as the array part of the props
-- table. No reactive framework — game code keeps its own state, calls .new(),
-- and mutates instances directly.
--
-- local UI = require(...Packages.UI.Core)
-- local frame = UI.Frame{
--   Name = "Panel", Size = UDim2.fromOffset(300, 200),
--   BackgroundColor3 = Theme.color("panel"),
--   UI.Corner(8), UI.Stroke(1, Theme.color("stroke")),
--   UI.Text{ Text = "Hello", Size = UDim2.fromScale(1,1) },
-- }

local UI = {}

local function apply(inst: Instance, props)
	-- Apply named properties; collect array children separately.
	for k, v in pairs(props) do
		if type(k) == "string" then
			(inst :: any)[k] = v
		end
	end
	for _, child in ipairs(props) do
		if typeof(child) == "Instance" then child.Parent = inst end
	end
	return inst
end

local function maker(className, defaults)
	return function(props)
		props = props or {}
		local inst = Instance.new(className)
		if defaults then for k, v in pairs(defaults) do (inst :: any)[k] = v end end
		return apply(inst, props)
	end
end

-- ---------- Containers ----------
UI.Frame  = maker("Frame", { BackgroundTransparency = 0, BorderSizePixel = 0 })
UI.Canvas = maker("CanvasGroup", { BackgroundTransparency = 1 })
UI.Scroll = maker("ScrollingFrame", { BackgroundTransparency = 0, BorderSizePixel = 0, ScrollBarThickness = 4 })
UI.ScreenGui = maker("ScreenGui", { ResetOnSpawn = false, ZIndexBehavior = Enum.ZIndexBehavior.Sibling })

-- ---------- Text & Image ----------
UI.Text = maker("TextLabel", {
	BackgroundTransparency = 1,
	TextColor3 = Color3.fromRGB(240, 244, 252),
	TextSize = 16,
	Font = Enum.Font.GothamMedium,
	TextXAlignment = Enum.TextXAlignment.Left,
	TextYAlignment = Enum.TextYAlignment.Center,
})
UI.Image = maker("ImageLabel", { BackgroundTransparency = 1 })

-- ---------- Buttons ----------
UI.Button = maker("TextButton", {
	BackgroundColor3 = Color3.fromRGB(115, 175, 255),
	BorderSizePixel = 0,
	TextColor3 = Color3.fromRGB(255, 255, 255),
	TextSize = 16,
	Font = Enum.Font.GothamBold,
	AutoButtonColor = false,
})
UI.ImageButton = maker("ImageButton", { BackgroundTransparency = 1, AutoButtonColor = false })

-- ---------- Decorations ----------
function UI.Corner(radius)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius or 8)
	return c
end
function UI.Stroke(thickness, color, transparency)
	local s = Instance.new("UIStroke")
	s.Thickness = thickness or 1
	s.Color = color or Color3.fromRGB(50, 60, 76)
	s.Transparency = transparency or 0
	return s
end
function UI.Padding(p)
	local u = Instance.new("UIPadding")
	if type(p) == "number" then
		u.PaddingTop = UDim.new(0, p)
		u.PaddingBottom = UDim.new(0, p)
		u.PaddingLeft = UDim.new(0, p)
		u.PaddingRight = UDim.new(0, p)
	else
		u.PaddingTop = UDim.new(0, p.top or p.y or 0)
		u.PaddingBottom = UDim.new(0, p.bottom or p.y or 0)
		u.PaddingLeft = UDim.new(0, p.left or p.x or 0)
		u.PaddingRight = UDim.new(0, p.right or p.x or 0)
	end
	return u
end
function UI.Gradient(props)
	local g = Instance.new("UIGradient")
	for k, v in pairs(props or {}) do (g :: any)[k] = v end
	return g
end
function UI.SizeConstraint(min, max)
	local c = Instance.new("UISizeConstraint")
	if min then c.MinSize = min end
	if max then c.MaxSize = max end
	return c
end
function UI.AspectRatio(ratio)
	local a = Instance.new("UIAspectRatioConstraint")
	a.AspectRatio = ratio or 1
	return a
end
function UI.Scale(s)
	local u = Instance.new("UIScale")
	u.Scale = s or 1
	return u
end

-- ---------- Helpers ----------
function UI.tag(inst: Instance, ...)
	local CollectionService = game:GetService("CollectionService")
	for _, t in ipairs({ ... }) do CollectionService:AddTag(inst, t) end
	return inst
end

return UI
