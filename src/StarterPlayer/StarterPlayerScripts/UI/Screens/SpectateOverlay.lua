--[[
	SpectateOverlay — bottom bar shown while spectating another player's board
	or standing at the God Altar.

	API:
	    SpectateOverlay:Show(mode, name)
	        mode: "spectating" | "altar"
	        name: player name string (or nil for altar default)

	    SpectateOverlay:Hide()

	    SpectateOverlay:SetReturnCallback(fn)
	        Fires fn() when the "← My Board" button is clicked.
--]]

local Framework = script.Parent.Parent:WaitForChild("Framework")
local e         = require(Framework:WaitForChild("Create"))
local Component = require(Framework:WaitForChild("Component"))

local SpectateOverlay = Component.extend("SpectateOverlay")
Component.bindNew(SpectateOverlay)
SpectateOverlay.SkipResponsiveScale = true  -- full-screen modal: avoid double-shrinking

SpectateOverlay.Transitions = { enter = "Fade", exit = "Fade" }

-- Internal constants --------------------------------------------------------

local COLOR_BG           = Color3.fromRGB(14, 17, 24)
local COLOR_STROKE       = Color3.fromRGB(60, 75, 110)
local COLOR_EYEBROW      = Color3.fromRGB(130, 150, 190)
local COLOR_NAME         = Color3.fromRGB(255, 255, 255)
local COLOR_BTN          = Color3.fromRGB(255, 196, 64)
local COLOR_BTN_HOVER    = Color3.fromRGB(255, 215, 90)
local COLOR_BTN_TEXT     = Color3.fromRGB(20, 18, 10)

local EYEBROW_TEXT = {
	spectating = "SPECTATING",
	altar      = "AT ALTAR",
}

-- Render --------------------------------------------------------------------

function SpectateOverlay:Render()
	local refs = self.refs

	return e("ScreenGui", {
		Name             = "SpectateOverlay",
		Enabled          = false,
		IgnoreGuiInset   = true,
		ResetOnSpawn     = false,
		ZIndexBehavior   = Enum.ZIndexBehavior.Sibling,

		Children = {

			-- SpecBar: full-width bar anchored to the bottom of the screen
			e("Frame", {
				Name                 = "SpecBar",
				AnchorPoint          = Vector2.new(0.5, 1),
				Position             = UDim2.new(0.5, 0, 1, -12),
				Size                 = UDim2.new(0.72, 0, 0, 72),
				BackgroundColor3     = COLOR_BG,
				BackgroundTransparency = 0.08,
				BorderSizePixel      = 0,

				Corner  = UDim.new(0, 10),
				Stroke  = {
					Color        = COLOR_STROKE,
					Thickness    = 1.5,
					Transparency = 0.3,
				},

				Children = {

					-- Left / center text group
					e("Frame", {
						Name                   = "TextGroup",
						AnchorPoint            = Vector2.new(0, 0.5),
						Position               = UDim2.new(0, 16, 0.5, 0),
						-- Leave room for the button on the right (140 + 16 + 16 margin)
						Size                   = UDim2.new(1, -(140 + 48), 1, 0),
						BackgroundTransparency = 1,
						BorderSizePixel        = 0,

						Layout = {
							Type            = "UIListLayout",
							FillDirection   = Enum.FillDirection.Vertical,
							HorizontalAlignment = Enum.HorizontalAlignment.Center,
							VerticalAlignment   = Enum.VerticalAlignment.Center,
							Padding         = UDim.new(0, 2),
						},

						Children = {

							-- Eyebrow label ("SPECTATING" / "AT ALTAR")
							e("TextLabel", {
								Name                   = "Eyebrow",
								Size                   = UDim2.new(1, 0, 0, 16),
								BackgroundTransparency = 1,
								Text                   = "SPECTATING",
								Font                   = Enum.Font.GothamBold,
								TextSize               = 11,
								TextColor3             = COLOR_EYEBROW,
								TextXAlignment         = Enum.TextXAlignment.Center,
								TextYAlignment         = Enum.TextYAlignment.Center,
								Ref = function(inst) refs.eyebrow = inst end,
							}),

							-- Player / location name
							e("TextLabel", {
								Name                   = "NameLabel",
								Size                   = UDim2.new(1, 0, 0, 24),
								BackgroundTransparency = 1,
								Text                   = "",
								Font                   = Enum.Font.GothamBold,
								TextSize               = 18,
								TextColor3             = COLOR_NAME,
								TextXAlignment         = Enum.TextXAlignment.Center,
								TextYAlignment         = Enum.TextYAlignment.Center,
								TextTruncate           = Enum.TextTruncate.AtEnd,
								Ref = function(inst) refs.nameLabel = inst end,
							}),
						},
					}),

					-- "← My Board" return button (right side)
					e("TextButton", {
						Name                 = "ReturnBtn",
						AnchorPoint          = Vector2.new(1, 0.5),
						Position             = UDim2.new(1, -16, 0.5, 0),
						Size                 = UDim2.new(0, 140, 0, 44),
						BackgroundColor3     = COLOR_BTN,
						BorderSizePixel      = 0,
						Text                 = "← My Board",
						Font                 = Enum.Font.GothamBold,
						TextSize             = 15,
						TextColor3           = COLOR_BTN_TEXT,
						AutoButtonColor      = false,

						Corner = UDim.new(0, 8),

						Events = {
							MouseEnter = function()
								refs.returnBtn.BackgroundColor3 = COLOR_BTN_HOVER
							end,
							MouseLeave = function()
								refs.returnBtn.BackgroundColor3 = COLOR_BTN
							end,
							Activated = function()
								if self._returnCallback then
									self._returnCallback()
								end
							end,
						},

						Ref = function(inst) refs.returnBtn = inst end,
					}),
				},
			}),
		},
	})
end

-- Public API ----------------------------------------------------------------

--[[
	Show the overlay.
	mode: "spectating" | "altar"
	name: string — the player name or location label (nil defaults to "God Altar" for altar mode)
--]]
function SpectateOverlay:Show(mode, name)
	local eyebrowText = EYEBROW_TEXT[mode] or "SPECTATING"

	local displayName
	if name and name ~= "" then
		displayName = name
	elseif mode == "altar" then
		displayName = "God Altar"
	else
		displayName = ""
	end

	self.refs.eyebrow.Text   = eyebrowText
	self.refs.nameLabel.Text = displayName

	self:SetEnabled(true)
end

-- Hide the overlay.
function SpectateOverlay:Hide()
	self:SetEnabled(false)
end

-- Register a callback fired when the "← My Board" button is clicked.
function SpectateOverlay:SetReturnCallback(fn)
	self._returnCallback = fn
end

return SpectateOverlay
