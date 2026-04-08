--------------------------------------------------------------------------------------------------------------
-- Services
local TweenService = game:GetService("TweenService")

-- References
local ShineFrameTemplate = script:WaitForChild("ShineFrame")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
--[[
	ApplyEffect_Shine(button: GuiButton, config: table?)

	Applies a looping shine animation across the button using a cloned shine frame.

	Config Options:
	- TweenInfo (TweenInfo) : TweenInfo used for the shine animation
	                           (default: TweenInfo.new(
	                               1,
	                               Enum.EasingStyle.Circular,
	                               Enum.EasingDirection.In,
	                               -1, -- loop forever
	                               false
	                           ))

	Notes:
	- Clones a ShineFrame template parented under this module
	- The shine animation loops indefinitely
	- Prevents double-binding using the module name
	- Intended for decorative / ambient UI effects
]]
function ApplyEffect_Shine(button, config)
	-- Confirm button is a "GuiButton"
	if not button:IsA("GuiButton") then
		warn(script.Name, "expects a GuiButton")
		return
	end

	-- Guard Against Double Binding
	if button:GetAttribute(script.Name) then return end
	button:SetAttribute(script.Name, true)

	-- Get Shine Frame
	local ShineFrame = ShineFrameTemplate:Clone()
	ShineFrame.Parent = button
	
	-- Get Shine
	local Shine = ShineFrame:WaitForChild("Shine")
	Shine.Position = UDim2.fromScale(-0.5, 0.5)
	
	-- Animation Config
	config = config or {}
	local tweenInfo = config.TweenInfo or TweenInfo.new(1, Enum.EasingStyle.Circular, Enum.EasingDirection.In, -1, false)
	
	TweenService:Create(Shine, tweenInfo, {Position = UDim2.fromScale(1.5, 0.5)}):Play()
	
end
--------------------------------------------------------------------------------------------------------------


return ApplyEffect_Shine
