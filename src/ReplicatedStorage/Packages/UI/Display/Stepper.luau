--!nonstrict
-- UI/Stepper: horizontal step indicator. Numbered circles connected by lines.
--
-- local s = Stepper.new(parent, {
--   steps = { "Account", "Profile", "Done" },
--   current = 2,
--   size = UDim2.fromOffset(360, 60),
-- })
-- s:setCurrent(3)
-- s:value() -> current step index

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Motion = require(Packages.Motion)

local Stepper = {}
local Class   = {}
Class.__index = Class

function Stepper.new(parent, opts)
	opts = opts or {}
	assert(type(opts.steps) == "table" and #opts.steps > 0,
		"Stepper.new: opts.steps required (non-empty array)")
	local root = UI.Frame{
		Size = opts.size or UDim2.fromOffset(360, 60),
		Position = opts.position or UDim2.fromOffset(0, 0),
		BackgroundTransparency = 1,
	}
	root.Parent = parent

	local self = setmetatable({
		_root = root, _circles = {}, _labels = {}, _lines = {},
		_steps = opts.steps, _current = opts.current or 1,
	}, Class)

	local n = #opts.steps
	for i = 1, n do
		local x = n == 1 and 0.5 or (i - 1) / (n - 1)   -- single-step: center
		local circle = UI.Frame{
			Size = UDim2.fromOffset(28, 28),
			AnchorPoint = Vector2.new(0.5, 0),
			Position = UDim2.fromScale(x, 0),
			BackgroundColor3 = i <= self._current and Theme.color("accent") or Theme.color("panelAlt"),
			UI.Corner(999),
			UI.Stroke(2, i <= self._current and Theme.color("accent") or Theme.color("stroke")),
		}
		UI.Text{
			Text = tostring(i), Size = UDim2.fromScale(1, 1),
			TextColor3 = Color3.new(1, 1, 1),
			Font = Theme.font("body"), TextSize = 13,
			TextXAlignment = Enum.TextXAlignment.Center,
		}.Parent = circle
		circle.Parent = root
		self._circles[i] = circle

		local label = UI.Text{
			Text = opts.steps[i],
			Size = UDim2.fromOffset(100, 16),
			AnchorPoint = Vector2.new(0.5, 0),
			Position = UDim2.fromScale(x, 0) + UDim2.fromOffset(0, 32),
			TextColor3 = i <= self._current and Theme.color("text") or Theme.color("muted"),
			Font = Theme.font("body"), TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Center,
		}
		label.Parent = root
		self._labels[i] = label

		if i < n then
			local line = UI.Frame{
				Size = UDim2.new(1/(n-1), -36, 0, 2),
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(x + 1/(n-1)/2, 0) + UDim2.fromOffset(0, 14),
				BackgroundColor3 = i < self._current and Theme.color("accent") or Theme.color("stroke"),
			}
			line.Parent = root
			self._lines[i] = line
		end
	end
	return self
end

function Class:setCurrent(n)
	if n == self._current then return end
	self._current = n
	for i, c in ipairs(self._circles) do
		Motion.tween(c, {
			BackgroundColor3 = i <= n and Theme.color("accent") or Theme.color("panelAlt"),
		}, Theme.ease("hover"))
		local stroke = c:FindFirstChildOfClass("UIStroke")
		if stroke then stroke.Color = i <= n and Theme.color("accent") or Theme.color("stroke") end
		self._labels[i].TextColor3 = i <= n and Theme.color("text") or Theme.color("muted")
	end
	for i, l in ipairs(self._lines) do
		Motion.tween(l, { BackgroundColor3 = i < n and Theme.color("accent") or Theme.color("stroke") }, Theme.ease("hover"))
	end
end
function Class:value() return self._current end
function Class:instance() return self._root end
function Class:Destroy() self._root:Destroy() end

return Stepper
