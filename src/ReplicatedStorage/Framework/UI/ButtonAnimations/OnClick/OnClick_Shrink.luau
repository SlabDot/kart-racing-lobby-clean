--------------------------------------------------------------------------------------------------------------
-- Services
local TweenService = game:GetService("TweenService")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
--[[
	OnClick_Shrink(button: GuiButton, config: table?)

	Applies a brief shrink animation when the button is clicked.

	Config Options:
	- ClickScale (number)    : Scale applied on click (default: 0.9)
	- TweenInfo  (TweenInfo): TweenInfo used for the animation (default: TweenInfo.new(0.2, Quad, InOut))
]]
function OnClick_Shrink(button, config)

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
	local clickScale   =   config.ClickScale   or 0.9
	local tweenInfo  =   config.TweenInfo      or TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut)

	local isClicking = false

	-- Tween Functions
	local function TweenScale(scale)
		local newSize = UDim2.new(
			origSize.X.Scale * scale,
			origSize.X.Offset * scale,
			origSize.Y.Scale * scale,
			origSize.Y.Offset * scale
		)
		return TweenService:Create(button, tweenInfo, {Size = newSize})
	end

	-- Activated
	button.Activated:Connect(function()	
		if isClicking then return end
		isClicking = true
		
		local shrink = TweenScale(clickScale)
		local reset = TweenScale(1)
		
		shrink:Play()
		shrink.Completed:Once(function()
			reset:Play()
			reset.Completed:Once(function()
				isClicking = false
			end)
		end)
	end)

end
--------------------------------------------------------------------------------------------------------------


return OnClick_Shrink
