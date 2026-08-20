local Players = game:GetService("Players")
local TeleportService = game:GetService("TeleportService")
local plr = Players.LocalPlayer

local db = true
local function TeleportAFK()
	if not db then return end
	db = false 
	task.delay(10,function() db = true end)
	
	local suc, err = pcall(function()
		TeleportService:Teleport(game.PlaceId, plr)
	end)
	if not suc then warn(err) end
end

plr.Idled:Connect(function(Time)
	if Time >= 1080 then
		TeleportAFK()
	end
end)