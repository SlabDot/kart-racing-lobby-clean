--------------------------------------------------------------------------------------------------------------
-- Services
local TweenService = game:GetService("TweenService")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
--[[
	BouncePopUp(frame: Frame, config: table?)

	Applies a bouncing PopUp open/close animation to a frame.

	Config Options:
	- TweenInfo (TweenInfo)
	- StartScale (number) -- default: 0
]]
local function BouncePopUp(frame, config)
	
	-- Validate it is a frame
	if not frame:IsA("Frame") then
		warn(script.Name, "expects a Frame")
		return
	end

	-- Prevent double binding
	if frame:GetAttribute(script.Name) then return end
	frame:SetAttribute(script.Name, true)

	config = config or {}

	local tweenInfo = config.TweenInfo
		or TweenInfo.new(0.1, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut)

	local startScale = config.StartScale or 0

	local origSize = frame.Size
	local isOpen = false

	-- Initial state
	frame.Size = UDim2.fromScale(
		origSize.X.Scale * startScale,
		origSize.Y.Scale * startScale
	)
	frame.BackgroundTransparency = 1
	frame.Visible = false

	local function MakeTween(scale, transparency)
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

	local function Open()
		if isOpen then return end
		isOpen = true

		frame.Visible = true

		local tweens = {
			MakeTween(1.2, 0),
			MakeTween(0.8, 0),
			MakeTween(1, 0),
		}

		for i = 1, #tweens - 1 do
			tweens[i].Completed:Once(function()
				tweens[i + 1]:Play()
			end)
		end

		tweens[1]:Play()
	end

	local function Close()
		if not isOpen then return end
		isOpen = false

		local tween = MakeTween(0, 1)
		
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


return BouncePopUp