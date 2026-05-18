--[[
	SettingsButton — persistent top-left corner button.

	Shows a ⚙ gear icon. Clicking opens a tiny settings panel with a
	"🏠 My Board" return row.

	API:
	  :SetReturnCallback(fn)    — fn() called when "My Board" row is clicked.
	  :SetSettingsCallback(fn)  — fn() called when the gear is clicked
	                              (default: toggle the panel).
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService  = game:GetService("UserInputService")
local RunService        = game:GetService("RunService")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Tokens     = require(Framework:WaitForChild("Tokens"))
local Touch      = require(Framework:WaitForChild("Touch"))

local SoundManager = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("SoundManager"))

local SettingsButton = Component.extend("SettingsButton")
Component.bindNew(SettingsButton)

SettingsButton.Transitions = { enter = "Fade", exit = "Fade" }

-- All platform-conditional sizing in Tokens.Settings.
local BTN_SIZE = Tokens.Pick(Tokens.Settings.BtnSize)
local PANEL_W  = Tokens.Pick(Tokens.Settings.PanelW)
local ROW_H    = Tokens.Pick(Tokens.Settings.RowH)

-- Build a horizontal volume row: label on the left, click-and-drag track on
-- the right, percent value at the far right. Calls cb(value) when the track
-- is interacted with. `initial` is the current 0..1 volume.
local function buildVolumeRow(label, initial, cb, layoutOrder)
	local fillRef, percentRef
	local function applyValue(v, fireCb)
		v = math.clamp(v, 0, 1)
		if fillRef then fillRef.Size = UDim2.new(v, 0, 1, 0) end
		if percentRef then percentRef.Text = ("%d%%"):format(math.floor(v * 100 + 0.5)) end
		if fireCb and cb then cb(v) end
	end

	local dragging = false
	local trackRef
	local function setFromInput(input)
		if not trackRef then return end
		local x = input.Position.X - trackRef.AbsolutePosition.X
		local frac = math.clamp(x / math.max(1, trackRef.AbsoluteSize.X), 0, 1)
		applyValue(frac, true)
	end

	return e("Frame", {
		Name = label .. "Row",
		Size = UDim2.new(1, 0, 0, ROW_H),
		BackgroundTransparency = 1,
		LayoutOrder = layoutOrder,
		Children = {
			-- Label
			e("TextLabel", {
				Text = label,
				Size = UDim2.fromOffset(50, ROW_H),
				Position = UDim2.fromOffset(8, 0),
				BackgroundTransparency = 1,
				Font = Enum.Font.Gotham,
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = Color3.fromRGB(200, 210, 230),
			}),
			-- Track (click + drag)
			e("Frame", {
				Name = "Track",
				AnchorPoint = Vector2.new(0, 0.5),
				Position = UDim2.new(0, 60, 0.5, 0),
				Size = UDim2.new(1, -106, 0, 6),
				BackgroundColor3 = Color3.fromRGB(40, 48, 65),
				BorderSizePixel = 0,
				Corner = UDim.new(1, 0),
				Ref = function(inst)
					trackRef = inst
					inst.InputBegan:Connect(function(input)
						if input.UserInputType == Enum.UserInputType.MouseButton1
							or input.UserInputType == Enum.UserInputType.Touch then
							dragging = true
							setFromInput(input)
						end
					end)
					inst.InputEnded:Connect(function(input)
						if input.UserInputType == Enum.UserInputType.MouseButton1
							or input.UserInputType == Enum.UserInputType.Touch then
							dragging = false
						end
					end)
				end,
				Children = {
					-- Fill (colored portion up to value)
					e("Frame", {
						Name = "Fill",
						Size = UDim2.new(initial, 0, 1, 0),
						BackgroundColor3 = Color3.fromRGB(120, 200, 255),
						BorderSizePixel = 0,
						Corner = UDim.new(1, 0),
						Ref = function(inst) fillRef = inst end,
					}),
				},
			}),
			-- Percent value (right-aligned)
			e("TextLabel", {
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.new(1, -8, 0.5, 0),
				Size = UDim2.fromOffset(36, ROW_H),
				BackgroundTransparency = 1,
				Font = Enum.Font.Gotham,
				TextSize = 11,
				TextXAlignment = Enum.TextXAlignment.Right,
				TextColor3 = Color3.fromRGB(160, 175, 200),
				Text = ("%d%%"):format(math.floor(initial * 100 + 0.5)),
				Ref = function(inst) percentRef = inst end,
			}),
			-- Global mouse-move dragger: while `dragging`, follow the cursor
			-- across the whole row so the user doesn't have to stay perfectly
			-- on the 6-pixel-tall track.
			e("Frame", {
				BackgroundTransparency = 1,
				Size = UDim2.fromScale(1, 1),
				Ref = function(inst)
					local conn
					conn = UserInputService.InputChanged:Connect(function(input)
						if dragging and input.UserInputType == Enum.UserInputType.MouseMovement then
							setFromInput(input)
						end
					end)
					inst.AncestryChanged:Connect(function(_, parent)
						if not parent and conn then conn:Disconnect() conn = nil end
					end)
				end,
			}),
		},
	})
end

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
							-- Touch.BindHover routes MouseEnter/Leave on desktop
							-- and tap-toggle on touch — same visual on both.
							self:Track(Touch.BindHover(i,
								function() i.BackgroundTransparency = 0.0 end,
								function() i.BackgroundTransparency = 0.1 end))
							i.Activated:Connect(function()
								if self._settingsCb then self._settingsCb() end
							end)
						end,
					}),

					-- Small settings panel (expands downward in normal mode on click)
					e("Frame", {
						Name             = "SettingsPanel",
						AnchorPoint      = Vector2.new(0, 0),
						Position         = UDim2.new(0, 0, 1, 4),
						Size             = UDim2.fromOffset(PANEL_W, 0),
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
								Ref           = function(inst) inst.Padding = UDim.new(0, 2) end,
							}),
							-- Return-to-board row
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
									self:Track(Touch.BindHover(i,
										function()
											i.BackgroundColor3 = Color3.fromRGB(40, 48, 65)
											i.BackgroundTransparency = 0
										end,
										function() i.BackgroundTransparency = 1 end))
									i.Activated:Connect(function()
										self:_closePanel()
										if self._returnCb then self._returnCb() end
									end)
								end,
							}),
							-- Music + SFX volume sliders. SoundGroup volumes
							-- persist for the session; player closing the panel
							-- doesn't reset them.
							buildVolumeRow("Music", SoundManager.getVolume("music"),
								function(v) SoundManager.setVolume("music", v) end, 2),
							buildVolumeRow("SFX", SoundManager.getVolume("sfx"),
								function(v) SoundManager.setVolume("sfx", v) end, 3),
						},
					}),
				},
			}),
		},
	})
end

function SettingsButton:_closePanel()
	if self.refs.settingsPanel then
		self.refs.settingsPanel.Size = UDim2.fromOffset(PANEL_W, 0)
	end
	self._panelOpen = false
end

function SettingsButton:_togglePanel()
	local panel = self.refs.settingsPanel
	if not panel then return end
	if self._panelOpen then
		self:_closePanel()
	else
		-- Sum each row's actual height + UIListLayout padding so the panel
		-- fits its children exactly. Excludes the layout itself.
		local h = 8  -- top + bottom padding
		local rows = 0
		for _, child in ipairs(panel:GetChildren()) do
			if child:IsA("GuiObject") and not child:IsA("UIListLayout") then
				h = h + (child.AbsoluteSize.Y > 0 and child.AbsoluteSize.Y or child.Size.Y.Offset)
				rows = rows + 1
			end
		end
		h = h + math.max(0, rows - 1) * 2  -- ListLayout Padding = 2
		panel.Size = UDim2.fromOffset(PANEL_W, h)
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
