local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local ServerStorage = game:GetService("ServerStorage")
local OwnerConfig = require(game.ServerScriptService.Services.OwnerConfig)
--------------------------------------------------------------------------------------------------------------


local function giveToolToPlayer(player)
	task.delay(5, function()
		local tool = ServerStorage:FindFirstChild("FlyingCarpet")
		if tool then
			local clone = tool:Clone()
			clone.Parent = player:WaitForChild("Backpack")
		else
			warn("Tool not found in ServerStorage!")
		end
	end)
end

function module.OnPlayerAdded(player)
	if OwnerConfig.IsOwner(player) then
		giveToolToPlayer(player)
	end
	
	-- print(player, OwnerConfig.IsOwner(player))
end

return module
