--!nonstrict
--@title: UIAnim
--@description:
--	Lifecycle-free GUI animation helpers (button pop, pop-in/out, fill bars, flash).
--	Matches the per-tile UIScale tween feel used by GridSelector. Require on demand.

local TweenService = game:GetService("TweenService")

local UIAnim = {}

local HOVER_SCALE = 1.06
local PRESS_SCALE = 0.92
local POP_SCALE = 0.85

local QUICK = TweenInfo.new(0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local POP = TweenInfo.new(0.18, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
local FILL = TweenInfo.new(0.25, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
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

local function scaleTo(uiScale: UIScale, target: number, info: TweenInfo?)
	TweenService:Create(uiScale, info or QUICK, { Scale = target }):Play()
end

function UIAnim.bindButton(button: GuiButton, opts: { hover: number?, press: number? }?): () -> ()
	opts = opts or {}
	-- Authored buttons sometimes ship with Active=false, which silently blocks Activated (the
	-- press anim still fires via InputBegan, so it looks responsive but does nothing). Anything we
	-- bind feedback to is meant to be clicked, so force it interactive.
	button.Active = true
	local hover = opts.hover or HOVER_SCALE
	local press = opts.press or PRESS_SCALE
	local scale = ensureScale(button)
	local held = false

	local conns: { RBXScriptConnection } = {}
	table.insert(conns, button.MouseEnter:Connect(function()
		if not held then scaleTo(scale, hover) end
	end))
	table.insert(conns, button.MouseLeave:Connect(function()
		held = false
		scaleTo(scale, 1)
	end))
	table.insert(conns, button.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			held = true
			scaleTo(scale, press)
		end
	end))
	table.insert(conns, button.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			if held then
				held = false
				scaleTo(scale, hover)
			end
		end
	end))

	return function()
		for _, c in conns do c:Disconnect() end
		table.clear(conns)
	end
end

function UIAnim.popIn(gui: GuiObject)
	local scale = ensureScale(gui)
	scale.Scale = POP_SCALE
	gui.Visible = true
	scaleTo(scale, 1, POP)
end

function UIAnim.popOut(gui: GuiObject, onDone: (() -> ())?)
	local scale = ensureScale(gui)
	local tween = TweenService:Create(scale, QUICK, { Scale = POP_SCALE })
	tween.Completed:Connect(function()
		gui.Visible = false
		if onDone then onDone() end
	end)
	tween:Play()
end

function UIAnim.fillBar(fill: GuiObject, alpha: number)
	alpha = math.clamp(alpha, 0, 1)
	TweenService:Create(fill, FILL, {
		Size = UDim2.new(alpha, 0, 1, 0),
		Position = UDim2.new(alpha / 2, 0, 0.5, 0),
	}):Play()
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
