--------------------------------------------------------------------------------------------------------------
-- Services
local TweenService = game:GetService("TweenService")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
--[[
	OnHover_Rotate(button: GuiButton, config: table?)

	Applies a rotation to a button when hovered.

	Config Options:
	- HoverRotation (number)     : Rotation applied on hover (default: 10)
	- TweenInfo  (TweenInfo)  : TweenInfo used for all tweens (default: TweenInfo.new(0.2, Quad, InOut))
]]
function OnHover_Rotate(button, config)

	-- Confirm button is a "GuiButton"
	if not button:IsA("GuiButton") then
		warn(script.Name, "expects a GuiButton")
		return
	end

	-- Guard Against Double Binding
	if button:GetAttribute(script.Name) then return end
	button:SetAttribute(script.Name, true)

	-- Cache Original Button Info

	-- Animation Config
	config = config or {}
	local hoverRotation   =   config.HoverRotation   or 10
	local tweenInfo       =   config.TweenInfo       or TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut)

	local isClicking = false

	-- Tween Functions
	local function TweenRotation(newRotation)
		return TweenService:Create(button, tweenInfo, {Rotation = newRotation})
	end

	-- Hover
	button.MouseEnter:Connect(function()
		if isClicking then return end
		TweenRotation(hoverRotation):Play()
	end)

	-- Unhover
	button.MouseLeave:Connect(function()
		if isClicking then return end
		TweenRotation(0):Play()
	end)

	-- Activated
	button.Activated:Connect(function()
		if isClicking then return end
		isClicking = true

		local tween = TweenRotation(0)
		tween:Play()

		tween.Completed:Once(function()
			isClicking = false
		end)
	end)

end
--------------------------------------------------------------------------------------------------------------


return OnHover_Rotate
