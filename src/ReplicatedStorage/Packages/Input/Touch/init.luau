--!nonstrict
-- Input/Touch: mobile virtual stick + buttons. Auto-shows only on touch.
--
-- local stick = Touch.stick(playerGui, { side = "Left", size = 120 })
-- stick.Changed:Connect(function(v) move(v.X, v.Y) end)  -- normalized -1..1
-- local fire = Touch.button(playerGui, { id = "fire", icon = "rbxassetid://...", side = "Right" })
-- fire.Pressed:Connect(...); fire.Released:Connect(...)
-- Touch.setVisible(false)

local UserInputService = game:GetService("UserInputService")

local Signal   = require(script.Parent.Parent.Parent.Signal)
local Maid     = require(script.Parent.Parent.Parent.Maid)
local Platform = require(script.Parent.Parent.Parent.Platform)
local UI       = require(script.Parent.Parent.Parent.UI.Core)
local Theme    = require(script.Parent.Parent.Parent.UI.Theme)

local Touch = {}

local controls = {}   -- registered widgets so setVisible affects all
local visible  = Platform.isMobile()

local function applyVisible(ctrl)
	ctrl._root.Visible = visible and ctrl._wanted ~= false
end

function Touch.setVisible(v: boolean)
	visible = v and true or false
	for _, c in ipairs(controls) do applyVisible(c) end
end

function Touch.isVisible() return visible end

-- ---------- Virtual Stick ----------
function Touch.stick(parent: Instance, opts)
	opts = opts or {}
	local radius = (opts.size or 120) * 0.5
	local side = opts.side or "Left"
	local anchor = side == "Right" and UDim2.new(1, -radius - 32, 1, -radius - 80)
		or UDim2.new(0, radius + 32, 1, -radius - 80)

	local root = UI.Frame{
		Name = "_VirtualStick",
		Size = UDim2.fromOffset(radius * 2, radius * 2),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = anchor,
		BackgroundTransparency = 1,
		ZIndex = 900,
		Visible = visible,
	}
	local base = UI.Frame{
		Name = "Base",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Theme.color("panel"),
		BackgroundTransparency = 0.55,
		UI.Corner(radius),
		UI.Stroke(2, Theme.color("stroke"), 0.4),
	}
	base.Parent = root
	local knob = UI.Frame{
		Name = "Knob",
		Size = UDim2.fromOffset(radius, radius),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		BackgroundColor3 = Theme.color("accent"),
		BackgroundTransparency = 0.15,
		UI.Corner(radius * 0.5),
	}
	knob.Parent = base

	local hit = Instance.new("TextButton")
	hit.Size = UDim2.fromScale(1, 1)
	hit.BackgroundTransparency = 1
	hit.Text = ""
	hit.AutoButtonColor = false
	hit.ZIndex = 901
	hit.Parent = root

	root.Parent = parent

	local maid = Maid.new()
	local self = {
		_root = root,
		_wanted = true,
		Changed = Signal.new(),
		Released = Signal.new(),
		value = Vector2.new(0, 0),
	}

	local activeTouch
	local center

	local function setKnob(delta: Vector2)
		local mag = delta.Magnitude
		if mag > radius then delta = delta.Unit * radius end
		knob.Position = UDim2.new(0.5, delta.X, 0.5, delta.Y)
		local v = Vector2.new(delta.X / radius, delta.Y / radius)
		if v ~= self.value then
			self.value = v
			self.Changed:Fire(v)
		end
	end

	local function release()
		activeTouch = nil
		center = nil
		setKnob(Vector2.new(0, 0))
		self.Released:Fire()
	end

	maid:Give(hit.InputBegan:Connect(function(input)
		if activeTouch then return end
		if input.UserInputType ~= Enum.UserInputType.Touch
			and input.UserInputType ~= Enum.UserInputType.MouseButton1 then return end
		activeTouch = input
		-- Anchor the base under the touch start position.
		center = Vector2.new(input.Position.X, input.Position.Y)
		root.Position = UDim2.fromOffset(center.X, center.Y)
		setKnob(Vector2.new(0, 0))
	end))
	maid:Give(UserInputService.InputChanged:Connect(function(input)
		if input ~= activeTouch then return end
		local now = Vector2.new(input.Position.X, input.Position.Y)
		setKnob(now - center)
	end))
	maid:Give(UserInputService.InputEnded:Connect(function(input)
		if input ~= activeTouch then return end
		release()
		-- Snap base back to resting anchor.
		root.Position = anchor
	end))

	function self:setVisible(v)
		self._wanted = v and true or false
		applyVisible(self)
	end
	function self:Destroy()
		maid:Destroy()
		root:Destroy()
		for i, c in ipairs(controls) do if c == self then table.remove(controls, i); break end end
	end

	table.insert(controls, self)
	applyVisible(self)
	return self
end

-- ---------- Touch Button ----------
function Touch.button(parent: Instance, opts)
	opts = opts or {}
	local size = opts.size or 80
	local side = opts.side or "Right"
	local pad = opts.pad or 28
	local position = opts.position
	if not position then
		position = side == "Left"
			and UDim2.new(0, pad + size * 0.5, 1, -pad - size * 0.5)
			or UDim2.new(1, -pad - size * 0.5, 1, -pad - size * 0.5)
	end

	local btn = UI.ImageButton{
		Name = "_TouchButton_" .. (opts.id or "btn"),
		Size = UDim2.fromOffset(size, size),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = position,
		BackgroundColor3 = Theme.color("panel"),
		BackgroundTransparency = 0.4,
		Image = opts.icon or "",
		ImageTransparency = opts.icon and 0 or 1,
		ZIndex = 900,
		Visible = visible,
		UI.Corner(size * 0.5),
		UI.Stroke(2, Theme.color("stroke"), 0.4),
	}
	if opts.label then
		UI.Text{
			Name = "Label", Text = opts.label, Size = UDim2.fromScale(1, 1),
			TextXAlignment = Enum.TextXAlignment.Center, TextYAlignment = Enum.TextYAlignment.Center,
			TextColor3 = Theme.color("text"), TextSize = Theme.size("body"), Font = Theme.font("body"),
		}.Parent = btn
	end
	btn.Parent = parent

	local maid = Maid.new()
	local self = {
		_root = btn, _wanted = true, id = opts.id,
		Pressed = Signal.new(), Released = Signal.new(), isDown = false,
	}
	local function isPointer(t)
		return t == Enum.UserInputType.Touch or t == Enum.UserInputType.MouseButton1
	end
	maid:Give(btn.InputBegan:Connect(function(input)
		if isPointer(input.UserInputType) then
			self.isDown = true; btn.BackgroundTransparency = 0.2; self.Pressed:Fire()
		end
	end))
	maid:Give(btn.InputEnded:Connect(function(input)
		if isPointer(input.UserInputType) and self.isDown then
			self.isDown = false; btn.BackgroundTransparency = 0.4; self.Released:Fire()
		end
	end))

	function self:setVisible(v)
		self._wanted = v and true or false
		applyVisible(self)
	end
	function self:Destroy()
		maid:Destroy()
		btn:Destroy()
		for i, c in ipairs(controls) do if c == self then table.remove(controls, i); break end end
	end

	table.insert(controls, self)
	applyVisible(self)
	return self
end

return Touch
