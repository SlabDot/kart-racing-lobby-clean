local TopDancingModelService = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local UserService = game:GetService("UserService")

-- Server Services
local ServerServices = game.ServerScriptService.Services
local GlobalLeaderboardService = require(ServerServices.GlobalLeaderboardService)

-- Constant 
local UPDATE_TIME = 180 -- Time in seconds between Top Dancing Model updates
--------------------------------------------------------------------------------------------------------------


--------------------------------------------------------------------------------------------------------------
local function HandleAnimation(topDancingModel, animationId)
	local animator = topDancingModel.Humanoid.Animator

	local animation = Instance.new("Animation")
	animation.Parent = animator
	animation.AnimationId = animationId

	local animationTrack = animator:LoadAnimation(animation)
	animationTrack:Play()
end

local function UpdateTopDancingModel(leaderboardName, topDancingModel)
	local leaderboardData = GlobalLeaderboardService.GetGlobalLeaderboardData(leaderboardName, false, 1)
	if not leaderboardData then return end 

	local page = leaderboardData:GetCurrentPage()
	if not page then return end

	local entry = page[1]
	if not entry then return end

	local userId = tonumber(entry.key)
	local score = entry.value
	
	-- Get Name
	--local successName, playerName = pcall(function()
	--	return Players:GetNameFromUserIdAsync(userId)
	--end)
	--if successName then
	--	topDancingModel.Name = playerName
	--	topDancingModel.BillboardGui.Name_TextLabel.Text = playerName
	--end
	
	-- Get Display Name
	local successUserInfoTable, userInfoTable = pcall(function()
		return UserService:GetUserInfosByUserIdsAsync({userId})
	end)
	if successUserInfoTable and userInfoTable then
		if #userInfoTable > 0 then
			local user = userInfoTable[1]
			topDancingModel.Name = user.DisplayName
			topDancingModel.BillboardGui.Name_TextLabel.Text = user.DisplayName
		end
	end

	-- Apply appearance
	local successDesc, description = pcall(function()
		return Players:GetHumanoidDescriptionFromUserIdAsync(userId)
	end)
	if successDesc then
		topDancingModel.Humanoid:ApplyDescription(description)
	end
end

function TopDancingModelService.StartContinuousUpdateAsync(leaderboardName, topDancingModel, animationId)	
	task.spawn(function()
		HandleAnimation(topDancingModel, animationId)
		
		while true do
			UpdateTopDancingModel(leaderboardName, topDancingModel)
			task.wait(UPDATE_TIME)
		end
	end)
end
--------------------------------------------------------------------------------------------------------------

return TopDancingModelService
