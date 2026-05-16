--[[
	SettingsButton — persistent top-left corner button.

	Shows a ⚙ gear icon. Clicking opens a tiny settings panel with a
	"🏠 My Board" return row.

	API:
	  :SetReturnCallback(fn)    — fn() called when "My Board" row is clicked.
	  :SetSettingsCallback(fn)  — fn() called when the gear is clicked
	                              (default: toggle the panel).
--]]

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))

local SettingsButton = Component.extend("SettingsButton")
Component.bindNew(SettingsButton)

local BTN_SIZE = 36

function SettingsButton:Render()
	local r = self.refs

	return e("ScreenGui", {
		Name           = "SettingsButton",
		ResetOnSpawn   = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Children = {
			-- Outer container anchors the gear button and settings panel.
			e("Frame", {
				Name        = "Container",
				AnchorPoint = Vector2.new(0, 0),
				Position    = UDim2.new(0, 10, 0, 10),
				Size        = UDim2.fromOffset(200, BTN_SIZE),
				BackgroundTransparency = 1,
				Children = {

					-- Gear / return pill
					e("TextButton", {
						Name             = "MainBtn",
						Size             = UDim2.fromOffset(BTN_SIZE, BTN_SIZE),
						Position         = UDim2.new(0, 0, 0, 0),
						BackgroundColor3 = Color3.fromRGB(22, 26, 36),
						BackgroundTransparency = 0.1,
						BorderSizePixel  = 0,
						AutoButtonColor  = false,
						Text             = "⚙",
						Font             = Enum.Font.GothamBold,
						TextSize         = 18,
						TextColor3       = Color3.fromRGB(180, 195, 220),
						Corner           = UDim.new(1, 0),
						Stroke = {
							Color        = Color3.fromRGB(70, 85, 115),
							Thickness    = 1.5,
							Transparency = 0.3,
						},
						Ref = function(i)
							r.mainBtn = i
							i.MouseEnter:Connect(function()
								i.BackgroundTransparency = 0.0
							end)
							i.MouseLeave:Connect(function()
								i.BackgroundTransparency = 0.1
							end)
							i.MouseButton1Click:Connect(function()
								if self._settingsCb then self._settingsCb() end
							end)
						end,
					}),

					-- Small settings panel (expands downward in normal mode on click)
					e("Frame", {
						Name             = "SettingsPanel",
						AnchorPoint      = Vector2.new(0, 0),
						Position         = UDim2.new(0, 0, 1, 4),
						Size             = UDim2.fromOffset(160, 0),
						BackgroundColor3 = Color3.fromRGB(20, 24, 34),
						BackgroundTransparency = 0.05,
						BorderSizePixel  = 0,
						ClipsDescendants = true,
						Corner           = UDim.new(0, 6),
						Stroke = {
							Color        = Color3.fromRGB(70, 85, 115),
							Thickness    = 1,
							Transparency = 0.4,
						},
						Ref              = function(i) r.settingsPanel = i end,
						Children = {
							-- UIListLayout: Create's `Padding` prop is SPECIAL (reserved
							-- for UIPadding child construction), so set the layout's own
							-- Padding via Ref to avoid the collision. UIListLayout default
							-- is UDim.new(0, 0) so we'd only need this if we want a gap.
							e("UIListLayout", {
								FillDirection = Enum.FillDirection.Vertical,
								SortOrder     = Enum.SortOrder.LayoutOrder,
								Ref           = function(inst) inst.Padding = UDim.new(0, 0) end,
							}),
							-- Settings rows added here; for now just a placeholder.
							e("TextButton", {
								Name             = "ReturnRow",
								Size             = UDim2.new(1, 0, 0, 34),
								BackgroundTransparency = 1,
								BorderSizePixel  = 0,
								AutoButtonColor  = false,
								Font             = Enum.Font.Gotham,
								TextSize         = 13,
								TextColor3       = Color3.fromRGB(200, 210, 230),
								TextXAlignment   = Enum.TextXAlignment.Left,
								Text             = "   🏠  My Board",
								LayoutOrder      = 1,
								Ref = function(i)
									r.returnRow = i
									i.MouseEnter:Connect(function()
										i.BackgroundColor3 = Color3.fromRGB(40, 48, 65)
										i.BackgroundTransparency = 0
									end)
									i.MouseLeave:Connect(function()
										i.BackgroundTransparency = 1
									end)
									i.MouseButton1Click:Connect(function()
										self:_closePanel()
										if self._returnCb then self._returnCb() end
									end)
								end,
							}),
						},
					}),
				},
			}),
		},
	})
end

function SettingsButton:_closePanel()
	if self.refs.settingsPanel then
		self.refs.settingsPanel.Size = UDim2.fromOffset(160, 0)
	end
	self._panelOpen = false
end

function SettingsButton:_togglePanel()
	local panel = self.refs.settingsPanel
	if not panel then return end
	if self._panelOpen then
		self:_closePanel()
	else
		-- Count rows to determine height.
		local rowCount = 0
		for _, child in ipairs(panel:GetChildren()) do
			if child:IsA("GuiObject") and not child:IsA("UIListLayout") then
				rowCount = rowCount + 1
			end
		end
		panel.Size = UDim2.fromOffset(160, rowCount * 34 + 8)
		self._panelOpen = true
	end
end

function SettingsButton:SetReturnCallback(fn)
	self._returnCb = fn
end

function SettingsButton:SetSettingsCallback(fn)
	self._settingsCb = fn
end

function SettingsButton:OnMount()
	self._panelOpen  = false
	-- Default settings callback: just toggle the panel.
	self._settingsCb = function()
		self:_togglePanel()
	end
end

return SettingsButton
