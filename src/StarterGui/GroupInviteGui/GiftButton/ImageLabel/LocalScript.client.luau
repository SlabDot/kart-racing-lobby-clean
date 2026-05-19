local TweenService = game:GetService("TweenService")

-- The UI element we want to shake
local giftIcon = script.Parent 

-- ⚙️ Configuration
local SECONDS_BETWEEN_SHAKES = 4
local SHAKE_SPEED = 0.06 
local SHAKE_ANGLE = 15 -- How far it rotates left/right (in degrees)

-- How the shake moves (Smooth in and out, reverses automatically)
local tweenInfo = TweenInfo.new(SHAKE_SPEED, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, 0, true)

local function playShakeAnimation()
	-- Do 3 quick back-and-forth wiggles
	for i = 1, 3 do
		-- Tilt Right
		local rightTilt = TweenService:Create(giftIcon, tweenInfo, {Rotation = SHAKE_ANGLE})
		rightTilt:Play()
		rightTilt.Completed:Wait() -- Waits for the tilt to finish

		-- Tilt Left
		local leftTilt = TweenService:Create(giftIcon, tweenInfo, {Rotation = -SHAKE_ANGLE})
		leftTilt:Play()
		leftTilt.Completed:Wait()
	end

	-- Snap safely back to dead center just in case
	TweenService:Create(giftIcon, tweenInfo, {Rotation = 0}):Play()
end

-- 🔄 The Infinite Loop
task.spawn(function()
	while task.wait(SECONDS_BETWEEN_SHAKES) do
		playShakeAnimation()
	end
end)