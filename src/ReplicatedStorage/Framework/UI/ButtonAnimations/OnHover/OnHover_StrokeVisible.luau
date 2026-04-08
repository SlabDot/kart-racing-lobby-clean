--------------------------------------------------------------------------------------------------------------
-- Services
local TweenService = game:GetService("TweenService")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
--[[
	OnHover_StrokeVisible(button: GuiButton, config: table?)

	Initially, hide the UI Stroke. Show the UI Stroke when the button is hovered.

	Config Options:
	- TweenInfo  (TweenInfo)  : TweenInfo used for the color tween (default: TweenInfo.new(0.2, Quad, InOut))
]]
function OnHover_StrokeVisible(button, config)

	-- Confirm button is a "GuiButton"
	if not button:IsA("GuiButton") then
		warn(script.Name, "expects a GuiButton")
		return
	end

	-- Guard Against Double Binding
	if button:GetAttribute(script.Name) then return end
	button:SetAttribute(script.Name, true)

	-- Get Stroke
	local stroke = button:FindFirstChildWhichIsA("UIStroke")
	if not stroke then
		warn(script.Name, "could not find UIStroke under", button:GetFullName())
		return
	end

	-- Initialize Stroke
	stroke.Enabled = true
	stroke.Transparency = 1

	-- Animation Config
	config = config or {}
	local tweenInfo = config.TweenInfo or TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut)

	local isClicking = false

	-- Tween Functions
	local function TweenTransparency(newTransparency)
		return TweenService:Create(stroke, tweenInfo, {Transparency = newTransparency})
	end

	-- Hover
	button.MouseEnter:Connect(function()
		if isClicking then return end
		TweenTransparency(0):Play()
	end)

	-- Unhover
	button.MouseLeave:Connect(function()
		if isClicking then return end
		TweenTransparency(1):Play()
	end)

	-- Activated
	button.Activated:Connect(function()
		if isClicking then return end
		isClicking = true

		local tween = TweenTransparency(0)
		tween:Play()

		tween.Completed:Once(function()
			isClicking = false
		end)
	end)
end
--------------------------------------------------------------------------------------------------------------


return OnHover_StrokeVisible
