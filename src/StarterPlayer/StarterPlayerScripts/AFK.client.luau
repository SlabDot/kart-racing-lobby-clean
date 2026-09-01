local Players = game:GetService("Players")
local TeleportService = game:GetService("TeleportService")
local plr = Players.LocalPlayer

local db = true
local function TeleportAFK()
	-- Studio can never teleport, and `Idled` keeps firing once a session is idle: without this the
	-- output fills with "Cannot Teleport in the Roblox Studio" every 30 seconds for as long as it is
	-- left running. The server's AfkService is gated the same way.
	if game:GetService("RunService"):IsStudio() then return end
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