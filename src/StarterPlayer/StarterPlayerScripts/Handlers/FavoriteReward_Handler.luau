local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local CollectionService = game:GetService("CollectionService")
local AvatarEditorService = game:GetService("AvatarEditorService")

-- Constants
local PLACE_ID = game.PlaceId
local FAVORITE_REWARD_TAG = "FavoriteReward"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function PromptFavorite()
	local success, err = pcall(function()
		AvatarEditorService:PromptSetFavorite(PLACE_ID, 1, true)
	end)
end


local function SetUp(model)
	
	-- Get proximity prompt
	local ProximityPrompt = model:FindFirstChild("ProximityPrompt", true)
	if not ProximityPrompt then return end
	
	local triggerConnection = nil
	triggerConnection = ProximityPrompt.Triggered:Connect(function(player)
		PromptFavorite()
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()	
	for _, model in CollectionService:GetTagged(FAVORITE_REWARD_TAG) do
		if not model:IsA("Model") then continue end
		SetUp(model)
	end
end
--------------------------------------------------------------------------------------------------------------


return module
