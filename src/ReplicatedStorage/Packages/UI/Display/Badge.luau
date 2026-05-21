--!nonstrict
-- UI/Badge: small count/dot indicator. Attach to any GuiObject's corner.
--
-- local b = Badge.attach(button, { count = 3, kind = "danger" })   -- "info"|"success"|"warning"|"danger"|"accent"
-- local b = Badge.attach(button, { dot = true })   -- no number, just a colored dot
-- b:setCount(5)
-- b:setVisible(false)
-- b:Destroy()

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme = require(Packages.UI.Theme)
local UI    = require(Packages.UI.Core)

local Badge = {}
local Class = {}
Class.__index = Class

local COLOR = {
	info    = "accent",
	success = "success",
	warning = "warning",
	danger  = "danger",
	accent  = "accent",
}

function Badge.attach(host: GuiObject, opts)
	opts = opts or {}
	local color = Theme.color(COLOR[opts.kind or "danger"])
	local container
	if opts.dot then
		container = UI.Frame{
			Size = UDim2.fromOffset(8, 8),
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, -2, 0, 2),
			BackgroundColor3 = color,
			ZIndex = (host.ZIndex or 1) + 5,
			UI.Corner(999),
			UI.Stroke(1, Color3.new(0, 0, 0), 0.5),
		}
	else
		container = UI.Frame{
			Size = UDim2.fromOffset(18, 18),
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, 4, 0, -4),
			BackgroundColor3 = color,
			ZIndex = (host.ZIndex or 1) + 5,
			UI.Corner(999),
		}
		UI.Text{
			Text = tostring(opts.count or 0),
			Size = UDim2.fromScale(1, 1),
			TextColor3 = Color3.new(1, 1, 1),
			Font = Theme.font("body"), TextSize = 11,
			TextXAlignment = Enum.TextXAlignment.Center,
		}.Parent = container
	end
	container.Parent = host
	return setmetatable({ _frame = container, _dot = opts.dot }, Class)
end

function Class:setCount(n)
	if self._dot then return end
	local label = self._frame:FindFirstChildWhichIsA("TextLabel")
	if label then label.Text = tostring(n) end
	self._frame.Visible = n > 0
end
function Class:setVisible(v) self._frame.Visible = v end
function Class:Destroy() self._frame:Destroy() end

return Badge
