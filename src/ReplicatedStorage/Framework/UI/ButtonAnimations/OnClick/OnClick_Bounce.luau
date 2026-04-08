--------------------------------------------------------------------------------------------------------------
-- Services
local TweenService = game:GetService("TweenService")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
--[[
	OnClick_Bounce(button: GuiButton, config: table?)

	Applies a bounce animation to a button when clicked.

	Config Options:
	- BounceUp   (number)     : Y scale offset when bouncing upward (default: -0.02)
	- BounceDown (number)     : Y scale offset when bouncing downward (default: 0.02)
	- TweenInfo  (TweenInfo)  : TweenInfo used for all tweens (default: TweenInfo.new(0.15, Quad, InOut))
]]
function OnClick_Bounce(button, config)
	
	-- Confirm button is a "GuiButton"
	if not button:IsA("GuiButton") then
		warn(script.Name, "expects a GuiButton")
		return
	end

	-- Guard Against Double Binding
	if button:GetAttribute(script.Name) then return end
	button:SetAttribute(script.Name, true)

	-- Cache Original Button Info
	local origPos = button.Position

	-- Animation Config
	config = config or {}
	local bounceUp   =   config.BounceUp     or -0.02
	local bounceDown =   config.BounceDown   or 0.02
	local tweenInfo  =   config.TweenInfo    or TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut)

	local isClicking = false
	
	-- Tween Functions
	local function TweenPosition(offset)
		local newPos = UDim2.new(
			origPos.X.Scale,
			origPos.X.Offset,
			origPos.Y.Scale + offset,
			origPos.Y.Offset
		)
		return TweenService:Create(button, tweenInfo, {Position = newPos})
	end

	-- Activated
	button.Activated:Connect(function()
		if isClicking then return end
		isClicking = true

		local tweens = {
			TweenPosition(bounceUp),
			TweenPosition(bounceDown),
			TweenPosition(0),
		}

		for i = 1, #tweens - 1 do
			tweens[i].Completed:Once(function()
				tweens[i + 1]:Play()
			end)
		end

		tweens[#tweens].Completed:Once(function()
			isClicking = false
		end)

		tweens[1]:Play()
	end)

end
--------------------------------------------------------------------------------------------------------------


return OnClick_Bounce
