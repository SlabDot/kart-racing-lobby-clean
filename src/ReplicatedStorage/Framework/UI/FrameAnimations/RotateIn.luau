--------------------------------------------------------------------------------------------------------------
-- Services
local TweenService = game:GetService("TweenService")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
--[[
	RotateIn(frame: Frame, config: table?)

	Applies a rotate-in PopUp animation to a frame.

	Config Options:
	- StartRotation (number) : Initial rotation angle (default: 15)
	- TweenInfo     (TweenInfo) : TweenInfo used for open/close animation
	                              (default: TweenInfo.new(0.3, Quad, InOut))

	Returns:
	- controller table with methods:
	  - Open()
	  - Close()
	  - Toggle()
	  - IsOpen()
]]
local function RotateIn(frame, config)
	
	-- Validate it is a frame
	if not frame:IsA("Frame") then
		warn(script.Name, "expects a Frame")
		return
	end

	-- Prevent double binding
	if frame:GetAttribute(script.Name) then return end
	frame:SetAttribute(script.Name, true)

	config = config or {}

	local startRotation = config.StartRotation or 15
	local tweenInfo = config.TweenInfo
		or TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut)

	local origSize = frame.Size
	local isOpen = false

	-- Initial state
	frame.Visible = false
	frame.Size = UDim2.new(0, 0, 0, 0)
	frame.BackgroundTransparency = 1
	frame.Rotation = startRotation

	-- Tween helper
	local function MakeTween(scale, transparency, rotation)
		return TweenService:Create(frame, tweenInfo, {
			Size = UDim2.new(
				origSize.X.Scale * scale,
				origSize.X.Offset * scale,
				origSize.Y.Scale * scale,
				origSize.Y.Offset * scale
			),
			BackgroundTransparency = transparency,
			Rotation = rotation
		})
	end

	-- Open animation
	local function Open()
		if isOpen then return end
		isOpen = true

		frame.Visible = true
		MakeTween(1, 0, 0):Play()
	end

	-- Close animation
	local function Close()
		if not isOpen then return end
		isOpen = false

		local tween = MakeTween(0, 1, startRotation)
		
		tween.Completed:Once(function()
			frame.Visible = false
		end)
		
		tween:Play()
	end

	-- Public API for this frame
	return {
		Open = Open,
		Close = Close,
		Toggle = function()
			if isOpen then
				Close()
			else
				Open()
			end
		end,
		IsOpen = function()
			return isOpen
		end
	}
end
--------------------------------------------------------------------------------------------------------------


return RotateIn