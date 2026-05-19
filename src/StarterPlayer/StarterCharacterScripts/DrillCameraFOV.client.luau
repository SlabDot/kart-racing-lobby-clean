local TweenService = game:GetService("TweenService")
local camera = workspace.CurrentCamera
local character = script.Parent
local humanoid = character:WaitForChild("Humanoid")

-- ⚙️ CAMERA SETTINGS
local DEFAULT_FOV = 70
local DRILL_FOV = 95 -- Increase this if you want it to zoom out even more!
local TWEEN_TIME = 0.6 -- How fast it smoothly zooms in and out

local fovTweenInfo = TweenInfo.new(TWEEN_TIME, Enum.EasingStyle.Sine, Enum.EasingDirection.Out)

-- 🎧 Listen for the exact moment the player sits down or stands up
humanoid.Seated:Connect(function(isSeated, seatPart)
	if isSeated and seatPart then
		-- Check if the thing they sat in is actually one of our Drills!
		local vehicle = seatPart:FindFirstAncestorWhichIsA("Model")

		if vehicle and string.find(vehicle.Name, "DrillVehicle") then
			-- 🚀 Zoom OUT
			TweenService:Create(camera, fovTweenInfo, {FieldOfView = DRILL_FOV}):Play()
		end
	else
		-- 🛑 Zoom IN (Back to normal)
		TweenService:Create(camera, fovTweenInfo, {FieldOfView = DEFAULT_FOV}):Play()
	end
end)