local GroupTrackerService = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Bindable Event
local GroupTrackerUpdated_BindableEvent = script.GroupTrackerUpdated

-- Remote Events
local JoinedGroup_RemoteEvent = game.ReplicatedStorage.RemoteEvents.JoinedGroup.JoinedGroup

-- Constants
local GROUP_ID = 136634953

-- Variables
local Data = {}  -- [player] = true if in group
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function CheckGroupMembershipAsync(player)
	local success, isInGroup = pcall(function()
		return player:IsInGroupAsync(GROUP_ID)
	end)

	return success and isInGroup
end

local function FireBindableEvent_GroupTrackerUpdated(player, isNowInGroup)
	GroupTrackerUpdated_BindableEvent:Fire(player, isNowInGroup)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoving FUNCTIONS

function GroupTrackerService.OnPlayerAdded(player)
	
	-- Initalize Data
	Data[player] = false

	-- Check if player is already in group
	task.spawn(function()
		local isInGroup = CheckGroupMembershipAsync(player)
		if isInGroup then
			Data[player] = true
			FireBindableEvent_GroupTrackerUpdated(player, true)
		end
	end)
end

function GroupTrackerService.OnPlayerRemoving(player)
	Data[player] = nil
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS
function GroupTrackerService.IsInGroup(player)
	return Data[player] == true
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function GroupTrackerService.Initialize()
	
	-- Connect Joined Group Remote Event
	JoinedGroup_RemoteEvent.OnServerEvent:Connect(function(player)
		
		if not player then return end                       -- No player
		if Data[player] == true then return end             -- Player is already tracked as in group

		-- Can't validate immediately. It will return false even though the player joined on client side
		local isInGroup = CheckGroupMembershipAsync(player)
		isInGroup = true

		if isInGroup then
			Data[player] = true
			FireBindableEvent_GroupTrackerUpdated(player, true)
		end
	end)
end
--------------------------------------------------------------------------------------------------------------


return GroupTrackerService
