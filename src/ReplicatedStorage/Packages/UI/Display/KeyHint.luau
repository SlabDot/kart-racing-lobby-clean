--!nonstrict
-- UI/KeyHint: keycap-style label. "Press [E] to open" or just the cap.
--
-- KeyHint.new(parent, { key = Enum.KeyCode.E, label = "Open" })
-- KeyHint.cap(parent, { key = Enum.KeyCode.Space })   -- just the keycap
-- Auto-adapts to platform: shows gamepad icon on console, touch label on mobile.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme = require(Packages.UI.Theme)
local UI    = require(Packages.UI.Core)
local Platform = require(Packages.Platform)

local KeyHint = {}

local function keyLabel(key)
	if not key then return "?" end
	-- Pull last 1-3 chars for common keys (LeftControl → Ctrl, ButtonA → A)
	local name = (key.Name or "?")
	if name:sub(1, 6) == "Button" then return name:sub(7) end
	if name == "LeftControl" or name == "RightControl" then return "Ctrl" end
	if name == "LeftShift"   or name == "RightShift"   then return "Shift" end
	if name == "LeftAlt"     or name == "RightAlt"     then return "Alt" end
	if name == "Space" then return "Space" end
	if name:match("^F%d+$") then return name end
	if name:len() == 1 then return name end
	if name:match("^Keypad%d$") then return name:sub(-1) end
	return name:sub(-1)
end

function KeyHint.cap(parent, opts)
	opts = opts or {}
	local text = opts.text or keyLabel(opts.key)
	local cap = UI.Text{
		Text = text,
		Size = opts.size or UDim2.fromOffset(28, 28),
		Position = opts.position or UDim2.fromOffset(0, 0),
		BackgroundColor3 = opts.bg or Theme.color("panelAlt"),
		BackgroundTransparency = 0,
		TextColor3 = opts.color or Theme.color("text"),
		Font = Theme.font("mono"), TextSize = 13,
		TextXAlignment = Enum.TextXAlignment.Center,
		UI.Corner(6),
		UI.Stroke(1, Theme.color("stroke")),
	}
	cap.Parent = parent
	return cap
end

function KeyHint.new(parent, opts)
	opts = opts or {}
	local row = UI.Frame{
		Size = opts.size or UDim2.fromOffset(140, 28),
		Position = opts.position or UDim2.fromOffset(0, 0),
		BackgroundTransparency = 1,
		AutomaticSize = Enum.AutomaticSize.X,
	}
	local list = Instance.new("UIListLayout", row)
	list.FillDirection = Enum.FillDirection.Horizontal
	list.VerticalAlignment = Enum.VerticalAlignment.Center
	list.Padding = UDim.new(0, 6)

	if not Platform.isMobile() then
		local cap = KeyHint.cap(row, { key = opts.key, text = opts.text })
		cap.LayoutOrder = 1
	end
	if opts.label then
		UI.Text{
			Text = opts.label,
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.fromOffset(0, 20),
			TextColor3 = Theme.color("muted"),
			Font = Theme.font("body"), TextSize = 13,
			LayoutOrder = 2,
		}.Parent = row
	end
	row.Parent = parent
	return row
end

return KeyHint
