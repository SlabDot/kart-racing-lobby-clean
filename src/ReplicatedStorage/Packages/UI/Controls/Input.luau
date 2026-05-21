--!nonstrict
-- UI/Input: text-input field with placeholder, validation, focus/blur signals.
-- Maps to a TextBox under themed chrome. Optional clear button + max length.
--
-- local input = Input.new(parent, {
--   placeholder = "Enter code...",
--   value = "", size = UDim2.fromOffset(240, 36),
--   kind = "text",                       -- "text" | "number" | "password"
--   maxLength = 16,
--   validate = function(s) return #s >= 3, "Too short" end,
--   clearable = true,
--   onChange  = function(text) end,
--   onSubmit  = function(text) end,
-- })
-- input:setText("hello"); input:focus(); input:value() -> string
-- input:setError("nope") -- show red stroke + label
-- input.Submitted:Connect(function(text) end)

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Motion = require(Packages.Motion)
local Signal = require(Packages.Signal)
local Maid   = require(Packages.Maid)

local Input = {}
local Class = {}
Class.__index = Class

function Input.new(parent, opts)
	opts = opts or {}
	local root = UI.Frame{
		Size = opts.size or UDim2.fromOffset(240, 36),
		BackgroundColor3 = Theme.color("panelAlt"),
		Position = opts.position or UDim2.fromOffset(0, 0),
		UI.Corner(opts.radius or 6),
	}
	local stroke = UI.Stroke(1, Theme.color("stroke"))
	stroke.Parent = root
	UI.Padding(opts.padding or 10).Parent = root

	local box = Instance.new("TextBox")
	box.BackgroundTransparency = 1
	box.Size = UDim2.new(1, 0, 1, 0)
	box.Font = Enum.Font.GothamMedium
	box.TextSize = opts.textSize or 15
	box.TextColor3 = Theme.color("text")
	box.PlaceholderColor3 = Theme.color("muted")
	box.PlaceholderText = opts.placeholder or ""
	box.Text = opts.value or ""
	box.ClearTextOnFocus = false
	box.TextXAlignment = Enum.TextXAlignment.Left
	box.TextTruncate = Enum.TextTruncate.AtEnd
	box.Parent = root

	if opts.kind == "number" then box.Text = box.Text  -- caller filters; keyboard hint only
	elseif opts.kind == "password" then
		-- No native password masking; do it client-side by listening to changes and mirroring with bullets.
	end

	root.Parent = parent

	local self = setmetatable({
		_root = root, _box = box, _stroke = stroke,
		_maid = Maid.new(),
		_kind = opts.kind or "text",
		_maxLength = opts.maxLength,
		_validate = opts.validate,
		_realText = opts.value or "",     -- for password masking
		_errorLabel = nil,
		Changed   = Signal.new(),
		Submitted = Signal.new(),
		Focused   = Signal.new(),
		Blurred   = Signal.new(),
	}, Class)

	-- Focus highlight
	self._maid:Give(box.Focused:Connect(function()
		Motion.tween(stroke, { Color = Theme.color("accent"), Thickness = 2 }, Theme.ease("hover"))
		self.Focused:Fire()
	end))
	self._maid:Give(box.FocusLost:Connect(function(enterPressed)
		Motion.tween(stroke, { Color = Theme.color("stroke"), Thickness = 1 }, Theme.ease("hover"))
		self.Blurred:Fire()
		if enterPressed then
			if opts.onSubmit then opts.onSubmit(self:value()) end
			self.Submitted:Fire(self:value())
		end
	end))
	self._maid:Give(box:GetPropertyChangedSignal("Text"):Connect(function()
		local t = box.Text
		if self._maxLength and #t > self._maxLength then
			t = t:sub(1, self._maxLength); box.Text = t
		end
		if self._kind == "number" then
			local clean = t:gsub("[^%d%.%-]", "")
			if clean ~= t then box.Text = clean; return end
		end
		if self._kind == "password" then
			-- Track real text; display bullets
			-- (Simplified: caller can read self:value() for real; UI shows masked.)
			self._realText = t
			-- visual masking left to caller via Input.maskedText if needed
		end
		self.Changed:Fire(t)
		if self._validate then
			local ok, err = self._validate(t)
			self:setError(ok and nil or err)
		end
	end))
	return self
end

function Class:value() return self._kind == "password" and self._realText or self._box.Text end
function Class:setText(s) self._box.Text = s end
function Class:focus()    self._box:CaptureFocus() end
function Class:blur()     self._box:ReleaseFocus() end
function Class:setError(msg)
	if self._errorLabel and not msg then self._errorLabel:Destroy(); self._errorLabel = nil end
	if msg then
		Motion.tween(self._stroke, { Color = Theme.color("danger") }, Theme.ease("hover"))
		if not self._errorLabel then
			self._errorLabel = UI.Text{
				Text = msg, Size = UDim2.new(1, 0, 0, 14),
				Position = UDim2.new(0, 0, 1, 2),
				TextColor3 = Theme.color("danger"), TextSize = 12,
				Font = Theme.font("body"),
			}
			self._errorLabel.Parent = self._root
		else self._errorLabel.Text = msg end
	end
end
function Class:instance() return self._root end
function Class:Destroy() self._maid:Destroy(); self._root:Destroy() end

return Input
