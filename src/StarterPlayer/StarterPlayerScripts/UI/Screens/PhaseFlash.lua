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
PhaseFlash.SkipResponsiveScale = true  -- full-screen modal: avoid double-shrinking

local DEFAULT_COLOR = Color3.fromRGB(255, 220, 110)
local DEFAULT_HOLD  = 1.3
-- Slower timings + Back-easing overshoot on the scale give the title a
-- more deliberate "land" instead of a hard pop. The vignette under it
-- adds cinematic weight by briefly darkening the world.
local FADE_IN       = TweenInfo.new(0.25, Enum.EasingStyle.Quart, Enum.EasingDirection.Out)
local FADE_OUT      = TweenInfo.new(0.40, Enum.EasingStyle.Quart, Enum.EasingDirection.In)
local SCALE_IN      = TweenInfo.new(0.32, Enum.EasingStyle.Back,  Enum.EasingDirection.Out)
local SCALE_OUT     = TweenInfo.new(0.28, Enum.EasingStyle.Quad,  Enum.EasingDirection.In)
local SCALE_FROM    = 0.85
local SCALE_TO      = 1.00
local VIGNETTE_PEAK = 0.55  -- BackgroundTransparency at peak (1 = invisible)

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
			-- Full-screen vignette: a black sheet that fades in under the
			-- title so the world briefly recedes. Critical for the
			-- "transition" reading — without it the flash is just text on
			-- top of the same scene.
			e("Frame", {
				Name = "Vignette",
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.5),
				Size = UDim2.fromScale(1, 1),
				BackgroundColor3 = Color3.fromRGB(0, 0, 0),
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
				ZIndex = 1,
				Ref = function(i) refs.vignette = i end,
			}),
			e("Frame", {
				Name = "Container",
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.42),
				Size = UDim2.fromOffset(640, 200),
				BackgroundTransparency = 1,
				ZIndex = 2,
				Children = {
					-- Drives the entrance/exit overshoot. UIScale leaves
					-- the layout unchanged while pulsing the visual size.
					e("UIScale", {
						Scale = SCALE_FROM,
						Ref = function(i) refs.scale = i end,
					}),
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
						ZIndex = 3,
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
						ZIndex = 3,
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

	-- Reset state for the entrance: text fully transparent, scale collapsed,
	-- vignette invisible. We then tween in over FADE_IN / SCALE_IN.
	refs.title.TextTransparency = 1
	refs.subtitle.TextTransparency = 1
	if refs.scale then refs.scale.Scale = SCALE_FROM end
	if refs.vignette then refs.vignette.BackgroundTransparency = 1 end

	TweenService:Create(refs.title,    FADE_IN, { TextTransparency = 0 }):Play()
	TweenService:Create(refs.subtitle, FADE_IN, { TextTransparency = 0.2 }):Play()
	if refs.scale then
		TweenService:Create(refs.scale, SCALE_IN, { Scale = SCALE_TO }):Play()
	end
	if refs.vignette then
		TweenService:Create(refs.vignette, FADE_IN, { BackgroundTransparency = VIGNETTE_PEAK }):Play()
	end

	self._showToken = (self._showToken or 0) + 1
	local token = self._showToken
	task.delay(hold, function()
		if self._showToken ~= token then return end
		TweenService:Create(refs.title, FADE_OUT, { TextTransparency = 1 }):Play()
		if refs.scale then
			TweenService:Create(refs.scale, SCALE_OUT, { Scale = SCALE_FROM }):Play()
		end
		if refs.vignette then
			TweenService:Create(refs.vignette, FADE_OUT, { BackgroundTransparency = 1 }):Play()
		end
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
