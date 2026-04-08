--------------------------------------------------------------------------------------------------------------
-- Services
local TweenService = game:GetService("TweenService")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
--[[
	OnHover_WiggleIcon(button: GuiButton, config: table?)

	Applies a brief wiggle animation to an icon when the button is hovered.

	Config Options:
	- WiggleRotation (number) : Rotation offset applied during the wiggle (default: 10)
	- TweenInfo      (TweenInfo) : TweenInfo used for the wiggle animation (default: TweenInfo.new(0.15, Quad, InOut))
]]
function OnHover_WiggleIcon(button, config)

	-- Confirm button is a "GuiButton"
	if not button:IsA("GuiButton") then
		warn(script.Name, "expects a GuiButton")
		return
	end

	-- Guard Against Double Binding
	if button:GetAttribute(script.Name) then return end
	button:SetAttribute(script.Name, true)

	-- Get Stroke
	local icon = button:FindFirstChild("Icon")
	if not icon then
		warn(script.Name, "could not find instance named <Icon> under", button:GetFullName())
		return
	end

	-- Initial State
	local origRotation = icon.Rotation

	-- Animation Config
	config = config or {}
	local wiggleRotation = config.WiggleRotation or 10
	local tweenInfo = config.TweenInfo or TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut)

	local isClicking = false

	-- Tween Functions
	local function TweenIconRotation(newRotation)
		return TweenService:Create(icon, tweenInfo, {Rotation = newRotation})
	end

	-- Hover
	button.MouseEnter:Connect(function()
		if isClicking then return end
		
		local tweens = {
			TweenIconRotation(origRotation + wiggleRotation),
			TweenIconRotation(origRotation - wiggleRotation),
			TweenIconRotation(origRotation + wiggleRotation),
			TweenIconRotation(origRotation),
		}

		for i = 1, #tweens - 1 do
			tweens[i].Completed:Once(function()
				tweens[i + 1]:Play()
			end)
		end

		tweens[1]:Play()
	end)
end
--------------------------------------------------------------------------------------------------------------


return OnHover_WiggleIcon