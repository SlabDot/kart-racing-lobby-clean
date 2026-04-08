local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer
local CollectionService = game:GetService("CollectionService")
local policyService = game:GetService("PolicyService")

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Constants
local COMMUNCATION_SERVER_SIGN_TAG = "CommunicationServerSign"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function SetUp(model)
	local success, output = pcall(function()
		return policyService:GetPolicyInfoForPlayerAsync(LocalPlayer)
	end)
	
	if success then
		if table.find(output.AllowedExternalLinkReferences, "Discord") then
			-- player can view sign
			Utils.SetModelVisible(model, true)
			model.TextPart.SurfaceGui.Enabled = true
		end
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()	
	for _, model in CollectionService:GetTagged(COMMUNCATION_SERVER_SIGN_TAG) do
		if not model:IsA("Model") then continue end
		SetUp(model)
	end
end
--------------------------------------------------------------------------------------------------------------



return module


