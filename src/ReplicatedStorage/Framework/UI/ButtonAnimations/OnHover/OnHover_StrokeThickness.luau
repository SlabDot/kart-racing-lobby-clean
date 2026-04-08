--------------------------------------------------------------------------------------------------------------
-- Services
local TweenService = game:GetService("TweenService")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
--[[
	OnHover_StrokeThickness(button: GuiButton, config: table?)

	Applies a UIStroke thickness tween when the button is hovered.

	Config Options:
	- HoverThickness (Color3) : Stroke thickness applied on hover  (default: origThickness + 0.02)
	- TweenInfo  (TweenInfo)  : TweenInfo used for the color tween (default: TweenInfo.new(0.2, Quad, InOut))
]]
function OnHover_StrokeThickness(button, config)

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
		--warn(script.Name, "could not find UIStroke under", button:GetFullName())
		return
	end

	-- Cache Original Button Info
	local origThickness = stroke.Thickness

	-- Animation Config
	config = config or {}
	local hoverThickness  =   config.HoverThickness   or   origThickness + 0.02
	local tweenInfo       =   config.TweenInfo        or   TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut)

	local isClicking = false

	-- Tween Functions
	local function TweenThickness(newThickness)
		return TweenService:Create(stroke, tweenInfo, {Thickness = newThickness})
	end

	-- Hover
	button.MouseEnter:Connect(function()
		if isClicking then return end
		TweenThickness(hoverThickness):Play()
	end)

	-- Unhover
	button.MouseLeave:Connect(function()
		if isClicking then return end
		TweenThickness(origThickness):Play()
	end)

	-- Activated
	button.Activated:Connect(function()
		if isClicking then return end
		isClicking = true

		local tween = TweenThickness(origThickness)
		tween:Play()

		tween.Completed:Once(function()
			isClicking = false
		end)
	end)
end
--------------------------------------------------------------------------------------------------------------


return OnHover_StrokeThickness
