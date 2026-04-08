--------------------------------------------------------------------------------------------------------------
-- Services
local TweenService = game:GetService("TweenService")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
--[[
	OnHover_ChangeColor(button: GuiButton, config: table?)

	Applies a background color tween when the button is hovered.

	Config Options:
	- HoverColor (Color3) : Background color applied on hover (default: Color3.fromRGB(0, 170, 255))
	- TweenInfo  (TweenInfo) : TweenInfo used for the color tween (default: TweenInfo.new(0.15, Quad, InOut))
]]
function OnHover_ChangeColor(button, config)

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
	local origPos = button.Position
	local origColor = button.BackgroundColor3

	-- Animation Config
	config = config or {}
	local hoverColor =   config.HoverColor   or Color3.fromRGB(0, 170, 255)
	local tweenInfo  =   config.TweenInfo    or TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut)

	local isClicking = false
	
	-- Tween Functions
	local function TweenColor(color)
		return TweenService:Create(button, tweenInfo, {BackgroundColor3 = color})
	end
	
	-- Hover
	button.MouseEnter:Connect(function()
		if isClicking then return end
		TweenColor(hoverColor):Play()
	end)

	-- Unhover
	button.MouseLeave:Connect(function()
		if isClicking then return end
		TweenColor(origColor):Play()
	end)

	-- Activated
	button.Activated:Connect(function()
		if isClicking then return end
		isClicking = true

		local tween = TweenColor(origColor)
		tween:Play()

		tween.Completed:Once(function()
			isClicking = false
		end)
	end)
end
--------------------------------------------------------------------------------------------------------------


return OnHover_ChangeColor