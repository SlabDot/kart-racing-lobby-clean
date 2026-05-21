--!nonstrict
-- UI/Variant: interactive-state helper for any GuiButton.
-- Eliminates per-component hover/press/focus/disabled boilerplate.
--
-- Variants reference Theme.variant[name].{rest, hover, pressed, focused,
-- disabled, loading}. Each state may set:
--   bg, text, stroke, transparency, scale
-- Missing states inherit from `rest`. State transitions tween via Theme.ease.
--
-- local handle = Variant.attach(buttonInstance, {
--   variant = "Primary",       -- key into Theme.variant
--   role    = "button",        -- "button" | "iconButton" | "toggle" | "input"
--   onClick = function() end,
--   onFocus = function() end,
--   focusable = true,          -- registers with UI/Focus if set
-- })
-- handle:setDisabled(true)
-- handle:setLoading(true)
-- handle:setActive(true)        -- e.g., currently-selected tab
-- handle:Destroy()

local RS = game:GetService("ReplicatedStorage")
local Packages = RS:WaitForChild("Packages")
local Theme    = require(Packages.UI.Theme)
local Motion   = require(Packages.Motion)
local Maid     = require(Packages.Maid)

local Variant = {}

local STATES = { "rest", "hover", "pressed", "focused", "disabled", "loading", "active" }

local function lookupVariant(name)
	-- Theme exposes variants under theme.variant[name]; fall back to a sensible default
	local tokens = Theme.tokens()
	local v = tokens.variant and tokens.variant[name]
	if v then return v end
	return {
		rest     = { bg = Theme.color("accent"),    text = Theme.color("text"), stroke = nil },
		hover    = { bg = Theme.color("accentDk") },
		pressed  = { bg = Theme.color("accentDk"),  scale = 0.97 },
		focused  = { stroke = Theme.color("accent"), strokeThickness = 2 },
		disabled = { bg = Theme.color("muted"),    text = Theme.color("muted"), transparency = 0.4 },
		loading  = { transparency = 0.2 },
		active   = { bg = Theme.color("accentDk") },
	}
end

local function resolve(state, def)
	-- Merge state's tokens onto rest tokens
	local rest = def.rest or {}
	local s = def[state] or {}
	local out = {}
	for k, v in pairs(rest) do out[k] = v end
	for k, v in pairs(s)    do out[k] = v end
	return out
end

local function apply(handle, state)
	local tokens = resolve(state, handle._def)
	local props = {}
	if tokens.bg           then props.BackgroundColor3 = tokens.bg end
	if tokens.transparency then props.BackgroundTransparency = tokens.transparency end
	if tokens.text and handle._textLabel then handle._textLabel.TextColor3 = tokens.text end
	if next(props) then Motion.tween(handle._inst, props, Theme.ease("hover")) end
	if tokens.scale and handle._scaler then
		Motion.tween(handle._scaler, { Scale = tokens.scale }, { 0.08, "Quad", "Out" })
	end
	if tokens.stroke and handle._stroke then
		handle._stroke.Color = tokens.stroke
		if tokens.strokeThickness then handle._stroke.Thickness = tokens.strokeThickness end
	end
end

function Variant.attach(inst: GuiObject, opts)
	opts = opts or {}
	local def = lookupVariant(opts.variant or "Primary")
	local handle = {
		_inst    = inst,
		_def     = def,
		_maid    = Maid.new(),
		_state   = "rest",
		_textLabel = inst:IsA("TextButton") and inst or inst:FindFirstChildWhichIsA("TextLabel"),
		_stroke    = inst:FindFirstChildOfClass("UIStroke"),
		_scaler    = inst:FindFirstChildOfClass("UIScale"),
		_disabled = false,
		_loading  = false,
		_active   = false,
		_hover    = false,
		_pressed  = false,
		_focused  = false,
	}

	-- Ensure a UIScale so we can do press-pop
	if not handle._scaler then
		local s = Instance.new("UIScale")
		s.Scale = 1
		s.Parent = inst
		handle._scaler = s
		handle._maid:Give(s)
	end

	local function refresh()
		local state
		if handle._disabled then state = "disabled"
		elseif handle._loading then state = "loading"
		elseif handle._pressed then state = "pressed"
		elseif handle._hover and not handle._active then state = "hover"
		elseif handle._focused then state = "focused"
		elseif handle._active then state = "active"
		else state = "rest"
		end
		if state ~= handle._state then
			handle._state = state
			apply(handle, state)
		end
	end

	if inst:IsA("GuiButton") then
		handle._maid:Give(inst.MouseEnter:Connect(function() handle._hover = true; refresh() end))
		handle._maid:Give(inst.MouseLeave:Connect(function() handle._hover = false; handle._pressed = false; refresh() end))
		handle._maid:Give(inst.MouseButton1Down:Connect(function() handle._pressed = true; refresh() end))
		handle._maid:Give(inst.MouseButton1Up:Connect(function() handle._pressed = false; refresh() end))
		handle._maid:Give(inst.Activated:Connect(function()
			if handle._disabled or handle._loading then return end
			if opts.onClick then opts.onClick() end
		end))
		handle._maid:Give(inst.SelectionGained:Connect(function() handle._focused = true; refresh() end))
		handle._maid:Give(inst.SelectionLost:Connect(function() handle._focused = false; refresh() end))
	end

	function handle:setDisabled(v) self._disabled = v; refresh() end
	function handle:setLoading(v)  self._loading  = v; refresh() end
	function handle:setActive(v)   self._active   = v; refresh() end
	function handle:state()        return self._state end
	function handle:Destroy()      self._maid:Destroy() end

	apply(handle, "rest")
	return handle
end

return Variant
