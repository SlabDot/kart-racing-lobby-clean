--------------------------------------------------------------------------------------------------------------
-- Services
local TweenService = game:GetService("TweenService")local TweenService = game:GetService("TweenService")
local Lighting = game:GetService("Lighting")
local Camera = workspace.CurrentCamera
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
--[[
	FovPopUp(frame: Frame, config: table?)

	Applies a PopUp animation to a frame while increasing the camera FOV
	and applying a blur effect.

	Config Options:
	- FovIncrease (number)   : Amount to increase FieldOfView (default: 10)
	- BlurSize    (number)   : Blur size while open (default: 20)
	- TweenInfo   (TweenInfo): TweenInfo used for all animations
	                           (default: TweenInfo.new(0.3, Quad, InOut))

	Returns:
	- controller table with methods:
	  - Open()
	  - Close()
	  - Toggle()
	  - IsOpen()
]]
local function FovPopUp(frame, config)
	
	-- Validate it is a frame
	if not frame:IsA("Frame") then
		warn(script.Name, "expects a Frame")
		return
	end

	-- Prevent double binding
	if frame:GetAttribute(script.Name) then return end
	frame:SetAttribute(script.Name, true)

	config = config or {}

	local fovIncrease = config.FovIncrease or 10
	local blurSize = config.BlurSize or 20
	local tweenInfo = config.TweenInfo
		or TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut)

	local origSize = frame.Size
	local origFov = Camera.FieldOfView
	local isOpen = false

	-- Create blur effect (owned by this animation)
	local blur = Instance.new("BlurEffect")
	blur.Size = 0
	blur.Name = script.Name .. "_Blur"
	blur.Parent = Lighting

	-- Initial frame state
	frame.Visible = false
	frame.Size = UDim2.new(0, 0, 0, 0)
	frame.BackgroundTransparency = 1

	-- Frame tween helper
	local function FrameTween(scale, transparency)
		return TweenService:Create(frame, tweenInfo, {
			Size = UDim2.new(
				origSize.X.Scale * scale,
				origSize.X.Offset * scale,
				origSize.Y.Scale * scale,
				origSize.Y.Offset * scale
			),
			BackgroundTransparency = transparency
		})
	end

	-- Camera + blur tween helper
	local function CameraTweens(fov, blurAmount)
		return
			TweenService:Create(Camera, tweenInfo, { FieldOfView = fov }), TweenService:Create(blur, tweenInfo, { Size = blurAmount })
	end

	-- Open animation
	local function Open()
		if isOpen then return end
		isOpen = true

		frame.Visible = true

		local frameTween = FrameTween(1, 0)
		local camTween, blurTween = CameraTweens(origFov + fovIncrease, blurSize)

		frameTween:Play()
		camTween:Play()
		blurTween:Play()
	end

	-- Close animation
	local function Close()
		if not isOpen then return end
		isOpen = false

		local frameTween = FrameTween(0, 1)
		local camTween, blurTween = CameraTweens(origFov, 0)

		frameTween.Completed:Once(function()
			frame.Visible = false
		end)

		frameTween:Play()
		camTween:Play()
		blurTween:Play()
	end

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


return FovPopUp
