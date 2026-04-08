--------------------------------------------------------------------------------------------------------------
-- Services
local TweenService = game:GetService("TweenService")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
--[[
	OnHover_Expand(button: GuiButton, config: table?)

	Applies an expand animation to a button when hovered.

	Config Options:
	- HoverScale (number)     : Scale applied on hover (default: 1.1)
	- TweenInfo  (TweenInfo)  : TweenInfo used for all tweens (default: TweenInfo.new(0.15, Quad, InOut))
]]
function OnHover_Expand(button, config)
	
	-- Confirm button is a "GuiButton"
	if not button:IsA("GuiButton") then
		warn(script.Name, "expects a GuiButton")
		return
	end

	-- Guard Against Double Binding
	if button:GetAttribute(script.Name) then return end
	button:SetAttribute(script.Name, true)

	-- Cache Original Button Info
	local origSize = button.Size

	-- Animation Config
	config = config or {}
	local hoverScale =   config.HoverScale   or 1.1
	local tweenInfo  =   config.TweenInfo    or TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut)

	local isClicking = false
	
	-- Tween Functions
	local function TweenSize(scale)
		local newSize = UDim2.new(
			origSize.X.Scale * scale,
			origSize.X.Offset * scale,
			origSize.Y.Scale * scale,
			origSize.Y.Offset * scale
		)
		return TweenService:Create(button, tweenInfo, {Size = newSize})
	end

	-- Hover
	button.MouseEnter:Connect(function()
		if isClicking then return end
		TweenSize(hoverScale):Play()
	end)

	-- Unhover
	button.MouseLeave:Connect(function()
		if isClicking then return end
		TweenSize(1):Play()
	end)

	-- Activated
	--button.Activated:Connect(function()
	--	if isClicking then return end
	--	isClicking = true

	--	local tween = TweenSize(1)
	--	tween:Play()

	--	tween.Completed:Once(function()
	--		isClicking = false
	--	end)
	--end)

end
--------------------------------------------------------------------------------------------------------------


return OnHover_Expand
