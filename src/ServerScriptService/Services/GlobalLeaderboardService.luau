local GlobalLeaderboardService = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local RunService = game:GetService("RunService")
local DataStoreService = game:GetService("DataStoreService")
local UserService = game:GetService("UserService")

-- Constant
local UPDATE_TIME = 180 -- Time in seconds between leaderboard updates
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Testing Functions

function GlobalLeaderboardService.GenerateDummyEntries(leaderboardName, count)
	local leaderboard = DataStoreService:GetOrderedDataStore(leaderboardName)

	for i = 1, count do
		local randomUserId = tostring(math.random(100000, 99999999)) -- fake userId as string
		local randomValue = math.random(0, 99999999) -- random value count

		local success, err = pcall(function()
			leaderboard:SetAsync(randomUserId, randomValue)
		end)

		if success then
			print(string.format("Set %s to %d wins", randomUserId, randomValue))
		else
			warn(string.format("Failed to set %s: %s", randomUserId, err))
		end

		task.wait() -- optional: throttle to avoid rate limit
	end
end

function GlobalLeaderboardService.ClearAllEntries(leaderboardName)
	local leaderboard = DataStoreService:GetOrderedDataStore(leaderboardName)

	local pageSize = 100
	local isFinished = false
	local currentPage = nil

	local success, pages = pcall(function()
		return leaderboard:GetSortedAsync(false, pageSize)
	end)

	if not success then
		warn("Failed to load leaderboard for reset:", pages)
		return
	end

	currentPage = pages

	while not isFinished do
		if currentPage == nil then 
			return 
		end
		
		for _, entry in ipairs(currentPage:GetCurrentPage()) do
			local key = entry.key
			local ok, err = pcall(function()
				leaderboard:RemoveAsync(key)
			end)

			if not ok then
				warn("Failed to remove key:", key, err)
			else
				print("Removed:", key)
			end
		end

		if currentPage.IsFinished then
			isFinished = true
		else
			local successNext, nextPage = pcall(function()
				return currentPage:AdvanceToNextPageAsync()
			end)

			if successNext then
				currentPage = nextPage
			else
				warn("Failed to advance to next page:", nextPage)
				break
			end
		end
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Public Functions
function GlobalLeaderboardService.GetLeaderboardNameSuffix()
	return RunService:IsStudio() and "_Test" or "_Live"
end

function GlobalLeaderboardService.GetGlobalLeaderboardData(leaderboardName : string, ascending : boolean, pageSize : number)
	local leaderboard = DataStoreService:GetOrderedDataStore(leaderboardName)
	
	local success, result = pcall(function()
		return leaderboard:GetSortedAsync(ascending, pageSize)
	end)

	if not success then
		warn("[GlobalLeaderboardService] Failed to get leaderboard data:", result)
		return nil
	end
	
	return result
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function GlobalLeaderboardService.UpdatePlayerDataAsync(leaderboardName, player, newValue)
	task.spawn(function()
		local leaderboard = DataStoreService:GetOrderedDataStore(leaderboardName)

		local success, message = pcall(function()
			local roundedValue = math.round(newValue)
			leaderboard:SetAsync(tostring(player.UserId), roundedValue)
		end)

		if not success then
			warn("[GlobalLeaderboardService] Failed to update data for", leaderboardName, player.Name, message, newValue)
		end
	end)
end

function GlobalLeaderboardService.ClearLeaderboardUI(ScrollingFrame)
	for _, child in pairs(ScrollingFrame:GetChildren()) do
		if not child:IsA("Frame") then continue end          -- Not a frame
		if child.Name == "EmptySpace" then continue end      -- Is Empty Space Frame
		if child.Name == "ItemTemplate" then continue end    -- Is Original Item Template
		child:Destroy()
	end
end

function GlobalLeaderboardService.UpdateLeaderboard(leaderboardName, ScrollingFrame, UIItemTemplate, numTopPlayer)
	local leaderboard = DataStoreService:GetOrderedDataStore(leaderboardName)
	
	local success, result = pcall(function()
		return leaderboard:GetSortedAsync(false, numTopPlayer)
	end)
	
	if not success then
		warn("Failed to get leaderboard:", result)
		return
	end

	local dataPage = result:GetCurrentPage()
	for rank, data in ipairs(dataPage) do
		local userId = tonumber(data.key)
		local score = data.value

		-- Username
		local playerName = "[Unknown]"
		
		-- Username Look Up
		--local nameSuccess, nameResult = pcall(function()
		--	return game.Players:GetNameFromUserIdAsync(userId)
		--end)
		--if nameSuccess then
		--	playerName = nameResult
		--end
		
		-- DisplayName Look Up
		local successUserInfoTable, userInfoTable = pcall(function()
			return UserService:GetUserInfosByUserIdsAsync({userId})
		end)
		if successUserInfoTable and userInfoTable then
			if #userInfoTable > 0 then
				local user = userInfoTable[1]
				playerName = user.DisplayName
			end
		end
		
		-- Image Look Up
		local thumbnail = ""
		local thumbnailType = Enum.ThumbnailType.HeadShot
		local thumbnailSize = Enum.ThumbnailSize.Size150x150

		local thumbnailSuccess, thumbnailResult, thumbnailIsReady = pcall(function()
			return game.Players:GetUserThumbnailAsync(userId, thumbnailType, thumbnailSize)
		end)

		if thumbnailSuccess and thumbnailIsReady then
			thumbnail = thumbnailResult
		end

		-- Update UI
		local item = UIItemTemplate:Clone()
		item.Parent = ScrollingFrame
		item.Name = "Item"
		item.Visible = true
		
		item.TextsFrame.RankTextLabel.Text = "#" .. tostring(rank)
		item.TextsFrame.NameTextLabel.Text = playerName
		item.TextsFrame.ScoreTextLabel.Text = tostring(score)
		
		item.ImageLabel.Image = thumbnail
		
		-- Throttle every 5 items
		if rank % 5 == 0 then
			task.wait()
		end
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function GlobalLeaderboardService.StartContinuousUpdateAsync(leaderboardName, UpdateValueProvider, ScrollingFrame, UIItemTemplate, numTopPlayers)
	task.spawn(function()
		while true do
			
			-- Update scores for all online players
			for _, player in pairs(game.Players:GetPlayers()) do
				local success, value = pcall(function()
					return UpdateValueProvider(player)
				end)

				if success and typeof(value) == "number" then
					GlobalLeaderboardService.UpdatePlayerDataAsync(leaderboardName, player, value)
				end
			end

			-- Update UI
			GlobalLeaderboardService.ClearLeaderboardUI(ScrollingFrame)
			GlobalLeaderboardService.UpdateLeaderboard(leaderboardName, ScrollingFrame, UIItemTemplate, numTopPlayers)

			task.wait(UPDATE_TIME)
		end
	end)
end
--------------------------------------------------------------------------------------------------------------


return GlobalLeaderboardService
