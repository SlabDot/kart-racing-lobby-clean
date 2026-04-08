local Players = game:GetService("Players")
local StarterGui = game:GetService("StarterGui")

local player = Players.LocalPlayer

local function DisableRespawnButton()
	-- Try SetCore repeatedly until it works
	while true do
		local success, err = pcall(function()
			StarterGui:SetCore("ResetButtonCallback", false)
		end)
		if success then break end
		task.wait(1)
	end
end

-- Wait for PlayerGui to exist
if not player:FindFirstChild("PlayerGui") then
	player:WaitForChild("PlayerGui")
end

DisableRespawnButton()