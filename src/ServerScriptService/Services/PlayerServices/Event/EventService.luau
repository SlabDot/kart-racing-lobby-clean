local module = {}

--------------------------------------------------------------------------------------------------------------
-- Config
local EventConfig = require(game.ReplicatedStorage.Services.Configs.EventConfig)

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Constants
local CHECK_INTERVAL = 1

-- References
local EventState = game.ReplicatedStorage.EventState
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	task.spawn(function()
		while true do
			
			-- Calculate Timer Values	
			local currentTime = Utils.Now()
			local lastEventStartTime = currentTime - (currentTime % EventConfig.Settings.FREQUENCY)
			local lastEventEndTime = lastEventStartTime + EventConfig.Settings.DURATION
			local nextEventStartTime = lastEventStartTime + EventConfig.Settings.FREQUENCY

			-- Significant Values
			local isEventActive = currentTime >= lastEventStartTime and currentTime < lastEventEndTime
			
			-- Update Event State Attributes
			EventState:SetAttribute(EventConfig.Attributes.IS_EVENT_ACTIVE, isEventActive)
			EventState:SetAttribute(EventConfig.Attributes.LAST_EVENT_END_TIME, lastEventEndTime)
			EventState:SetAttribute(EventConfig.Attributes.NEXT_EVENT_START_TIME, nextEventStartTime)
			
			-- Wait until next check
			task.wait(CHECK_INTERVAL)
		end
	end)
end
--------------------------------------------------------------------------------------------------------------

return module
