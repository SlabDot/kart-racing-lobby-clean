--!nonstrict
-- Menus/Settings: open a settings panel of toggles + sliders + keybinds.
--
-- Settings.open(playerGui, {
--   schema = {
--     { kind = "toggle", id = "music",  label = "Music",  default = true },
--     { kind = "slider", id = "sfxVol", label = "SFX",    min = 0, max = 1, default = 0.8 },
--     { kind = "keybind", id = "openShop", label = "Open Shop", default = Enum.KeyCode.B },
--   },
--   values = {},                                                 -- initial overrides
--   onChange = function(id, value) ... end,
-- })

local Theme  = require(script.Parent.Parent.UI.Theme)
local UI     = require(script.Parent.Parent.UI.Core)
local Layout = require(script.Parent.Parent.UI.Layout)
local Modal  = require(script.Parent.Parent.UI.Modal)

local Settings = {}

local function buildRow(item, value, onChange)
	local row = UI.Frame{
		Size = UDim2.new(1, 0, 0, 40),
		BackgroundColor3 = Theme.color("panelAlt"),
		UI.Corner(6),
		UI.Padding(10),
	}
	UI.Text{
		Text = item.label, Size = UDim2.new(0.55, 0, 1, 0),
		TextColor3 = Theme.color("text"),
		Font = Theme.font("body"), TextSize = Theme.size("body"),
	}.Parent = row

	if item.kind == "toggle" then
		local btn = UI.Button{
			Text = value and "ON" or "OFF",
			Size = UDim2.new(0.4, 0, 0, 26),
			Position = UDim2.new(0.6, 0, 0.5, -13),
			BackgroundColor3 = value and Theme.color("success") or Theme.color("muted"),
			UI.Corner(6),
		}
		btn.Parent = row
		btn.Activated:Connect(function()
			value = not value
			btn.Text = value and "ON" or "OFF"
			btn.BackgroundColor3 = value and Theme.color("success") or Theme.color("muted")
			onChange(item.id, value)
		end)
	elseif item.kind == "slider" then
		local bar = UI.Frame{
			Size = UDim2.new(0.4, 0, 0, 8),
			Position = UDim2.new(0.6, 0, 0.5, -4),
			BackgroundColor3 = Theme.color("stroke"),
			UI.Corner(4),
		}
		local fill = UI.Frame{
			Size = UDim2.fromScale((value - item.min) / (item.max - item.min), 1),
			BackgroundColor3 = Theme.color("accent"),
			UI.Corner(4),
		}
		fill.Parent = bar
		bar.Parent = row
		-- Drag handler omitted for brevity — game can hook InputBegan/InputChanged.
	elseif item.kind == "keybind" then
		local btn = UI.Button{
			Text = value.Name,
			Size = UDim2.new(0.4, 0, 0, 26),
			Position = UDim2.new(0.6, 0, 0.5, -13),
			BackgroundColor3 = Theme.color("accentDk"),
			UI.Corner(6),
		}
		btn.Parent = row
		btn.Activated:Connect(function()
			btn.Text = "..."
			local UIS = game:GetService("UserInputService")
			local conn
			conn = UIS.InputBegan:Connect(function(input)
				if input.UserInputType == Enum.UserInputType.Keyboard then
					value = input.KeyCode
					btn.Text = value.Name
					onChange(item.id, value)
					conn:Disconnect()
				end
			end)
		end)
	end
	return row
end

function Settings.open(parent: Instance, cfg)
	local values = {}
	for _, item in ipairs(cfg.schema) do values[item.id] = (cfg.values and cfg.values[item.id]) or item.default end

	return Modal.push{
		parent = parent,
		build = function(root)
			local panel = UI.Frame{
				Size = UDim2.fromOffset(440, 520),
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.5),
				BackgroundColor3 = Theme.color("panel"),
				UI.Corner(12),
				UI.Stroke(1, Theme.color("stroke")),
				UI.Padding(16),
			}
			panel.Parent = root
			UI.Text{
				Text = "Settings",
				Size = UDim2.new(1, 0, 0, 36),
				Font = Theme.font("display"),
				TextSize = Theme.size("title"),
				TextColor3 = Theme.color("text"),
				TextXAlignment = Enum.TextXAlignment.Center,
			}.Parent = panel
			local scroll = UI.Scroll{
				Size = UDim2.new(1, 0, 1, -48),
				Position = UDim2.fromOffset(0, 44),
				BackgroundTransparency = 1,
				CanvasSize = UDim2.fromScale(0, 0),
				AutomaticCanvasSize = Enum.AutomaticSize.Y,
			}
			Layout.List{ spacing = 6 }.Parent = scroll
			scroll.Parent = panel
			for _, item in ipairs(cfg.schema) do
				buildRow(item, values[item.id], function(id, v)
					values[id] = v; if cfg.onChange then cfg.onChange(id, v) end
				end).Parent = scroll
			end
		end,
	}
end

return Settings
