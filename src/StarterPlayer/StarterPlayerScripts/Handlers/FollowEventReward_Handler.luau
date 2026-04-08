local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local CollectionService = game:GetService("CollectionService")
local SocialService = game:GetService("SocialService")

-- Constants
local EVENT_ID = "9090942782158930585"
local FOLLOW_EVENT_REWARD_TAG = "FollowEventReward"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function PromptFollowEvent()
	local success, err = pcall(function()
		return SocialService:PromptRsvpToEventAsync(EVENT_ID)
	end)
end


local function SetUp(model)
	
	-- Get proximity prompt
	local ProximityPrompt = model:FindFirstChild("ProximityPrompt", true)
	if not ProximityPrompt then return end

	local triggerConnection = nil
	triggerConnection = ProximityPrompt.Triggered:Connect(function(player)
		PromptFollowEvent()
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()	
	for _, model in CollectionService:GetTagged(FOLLOW_EVENT_REWARD_TAG) do
		if not model:IsA("Model") then continue end
		SetUp(model)
	end
end
--------------------------------------------------------------------------------------------------------------

return module
