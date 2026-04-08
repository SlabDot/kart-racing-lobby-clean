local GameTableService_Client = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local RunService = game:GetService("RunService")

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function GameTableService_Client.StartCountdown(GameTableInstance, connectionKey, duration, onUpdate, onComplete)
	
	-- Stop Existing Count Down Connection
	if GameTableInstance[connectionKey] then
		GameTableInstance[connectionKey]:Disconnect()
		GameTableInstance[connectionKey] = nil
	end

	-- Count Down Connection Variables
	local startTime = GameTableInstance:GetLastChangedState()

	-- Count Down Connection
	GameTableInstance[connectionKey] = RunService.RenderStepped:Connect(function()

		-- Calculate remaining time
		local remainingTime = startTime + duration - Utils.Now()
		remainingTime = math.max(0, remainingTime)
		
		if onUpdate then
			onUpdate(remainingTime)
		end

		-- Stop countdown if time is up
		if remainingTime <= 0 then
			if GameTableInstance[connectionKey] then
				GameTableInstance[connectionKey]:Disconnect()
				GameTableInstance[connectionKey] = nil
			end
			
			if onComplete then
				onComplete()
			end
			return
		end
	end)
end
--------------------------------------------------------------------------------------------------------------


return GameTableService_Client