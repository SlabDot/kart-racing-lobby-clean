local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer
local CollectionService = game:GetService("CollectionService")
local GroupService = game:GetService("GroupService")

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Bindable Events
local ServerMessage_BindableEvent = game.ReplicatedStorage.BindableEvents.ServerMessage.ServerMessage

-- Remote Events
local JoinedGroup_RemoteEvent = game.ReplicatedStorage.RemoteEvents.JoinedGroup.JoinedGroup

-- Constants
local GROUP_ID = 136634953
local JOINED_GROUP_LUCK_BOOST = 0.75

-- Constants
local JOIN_GROUP_REWARD_TAG = "JoinGroupReward"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function PromptJoinGroup(joinGroupRewardModel, triggerConnection)

	local success, result = pcall(function()
		return GroupService:PromptJoinAsync(GROUP_ID)
	end)
	
	-- Successfully Joined Group
	if success and result == Enum.GroupMembershipStatus.Joined then
		triggerConnection:Disconnect()
		joinGroupRewardModel:Destroy()
		ServerMessage_BindableEvent:Fire(string.format('You Have Received <font color="rgb(0,255,255)">+%d%% Luck</font>', JOINED_GROUP_LUCK_BOOST * 100))
		JoinedGroup_RemoteEvent:FireServer(LocalPlayer)
		return
	end
end

function module.SetUp(joinGroupRewardModel)
	
	-- Check if player already joined the group
	local success, isInGroup = pcall(function()
		return LocalPlayer:IsInGroupAsync(GROUP_ID)
	end)

	-- Player already joined the group
	if success and isInGroup then
		joinGroupRewardModel:Destroy()
		return
	end
	
	-- Get proximity prompt
	local ProximityPrompt = joinGroupRewardModel:FindFirstChild("ProximityPrompt", true)
	if not ProximityPrompt then return end

	-- Proximity Prompt Logic
	local triggerConnection = nil
	triggerConnection = ProximityPrompt.Triggered:Connect(function(player)		
		PromptJoinGroup(joinGroupRewardModel, triggerConnection)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	
	CollectionService:GetInstanceAddedSignal(JOIN_GROUP_REWARD_TAG):Connect(function(instance)
		if not instance:IsA("Model") then return end
		module.SetUp(instance)
	end)
	
	for _, joinGroupRewardModel in CollectionService:GetTagged(JOIN_GROUP_REWARD_TAG) do
		if not joinGroupRewardModel:IsA("Model") then continue end
		module.SetUp(joinGroupRewardModel)
	end
end
--------------------------------------------------------------------------------------------------------------


return module
