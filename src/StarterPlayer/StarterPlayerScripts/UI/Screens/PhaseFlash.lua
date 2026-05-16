--[[
	PhaseFlash — center-screen cinematic flash used for moments that need
	to feel "loud": combat starting, a new stage beginning, the match's
	opening "MATCH BEGIN" moment.

	Single-purpose component shared by the client for any phase punctuation;
	the caller picks the title + color + duration.

	Public:
	  :Show({ title, subtitle?, color?, holdSeconds? })

	Renders above gameplay HUD (DisplayOrder 92) but below the lobby (95)
	and MatchEnd (100).
--]]

local TweenService = game:GetService("TweenService")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))

local PhaseFlash = Component.extend("PhaseFlash")
Component.bindNew(PhaseFlash)

local DEFAULT_COLOR = Color3.fromRGB(255, 220, 110)
local DEFAULT_HOLD  = 1.0
local FADE_IN       = TweenInfo.new(0.18, Enum.EasingStyle.Quart, Enum.EasingDirection.Out)
local FADE_OUT      = TweenInfo.new(0.35, Enum.EasingStyle.Quart, Enum.EasingDirection.In)

function PhaseFlash:Render()
	local refs = self.refs

	return e("ScreenGui", {
		Name = "PhaseFlashOverlay",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		Enabled = false,
		DisplayOrder = 92,
		Ref = function(i) refs.root = i end,
		Children = {
			e("Frame", {
				Name = "Container",
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.42),
				Size = UDim2.fromOffset(640, 200),
				BackgroundTransparency = 1,
				Children = {
					Primitives.Label({
						Name = "Title",
						Text = "",
						Font = Theme.Font,
						TextSize = 96,
						TextColor3 = DEFAULT_COLOR,
						TextStrokeTransparency = 0.3,
						TextXAlignment = Enum.TextXAlignment.Center,
						Position = UDim2.new(0, 0, 0, 0),
						Size = UDim2.new(1, 0, 0, 120),
						BackgroundTransparency = 1,
						Ref = function(i) refs.title = i end,
					}),
					Primitives.Label({
						Name = "Subtitle",
						Text = "",
						Font = Theme.FontRegular,
						TextSize = 22,
						TextColor3 = Theme.Colors.TextMuted,
						TextXAlignment = Enum.TextXAlignment.Center,
						Position = UDim2.new(0, 0, 0, 130),
						Size = UDim2.new(1, 0, 0, 32),
						BackgroundTransparency = 1,
						Ref = function(i) refs.subtitle = i end,
					}),
				},
			}),
		},
	})
end

function PhaseFlash:Show(opts)
	opts = opts or {}
	local refs = self.refs
	if not refs.title then return end

	local color = opts.color or DEFAULT_COLOR
	local hold  = opts.holdSeconds or DEFAULT_HOLD

	refs.title.Text = opts.title or ""
	refs.title.TextColor3 = color
	refs.subtitle.Text = opts.subtitle or ""

	refs.root.Enabled = true

	-- Reset to over-scaled + transparent for the fade-in punch.
	refs.title.TextTransparency = 1
	refs.subtitle.TextTransparency = 1
	TweenService:Create(refs.title, FADE_IN, { TextTransparency = 0 }):Play()
	TweenService:Create(refs.subtitle, FADE_IN, { TextTransparency = 0.2 }):Play()

	self._showToken = (self._showToken or 0) + 1
	local token = self._showToken
	task.delay(hold, function()
		if self._showToken ~= token then return end
		TweenService:Create(refs.title, FADE_OUT, { TextTransparency = 1 }):Play()
		local out = TweenService:Create(refs.subtitle, FADE_OUT, { TextTransparency = 1 })
		out:Play()
		out.Completed:Connect(function()
			if self._showToken == token and refs.root then
				refs.root.Enabled = false
			end
		end)
	end)
end

return PhaseFlash
