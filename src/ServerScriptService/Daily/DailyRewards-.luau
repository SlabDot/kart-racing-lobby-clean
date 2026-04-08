local DailyRewards = {}

--Services--
local DS = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local RPS = game:GetService("ReplicatedStorage")

--DataStores--
local DailyRewardDS = DS:GetDataStore("DailyRewardDS")

--local PlayerBalance  = require(game.ServerScriptService:WaitForChild("PlayerBalance"))

--Modules--
local CashService = require(game.ServerScriptService.Services.PlayerServices.CashService)
local ChairCollectionService = require(game.ServerScriptService.Services.PlayerServices.Chair.ChairCollectionService)
local EventSpinnerTicketService = require(game.ServerScriptService.Services.PlayerServices.Event.EventSpinnerTicketService)

--Remotes--

--Vars--
local CachedData = {}
local TimerValue = 86400
local Connections = {}
local TOTAL_DAILY_REWARDS = 7
local ClaimLocks = {}
local RefreshDataForCurrentCycle
--local TimerValue = 10

local function SaveData(player : Player, data)
	local targetData = data or CachedData[player]
	if not targetData then return false end

	local success = pcall(function()
		DailyRewardDS:SetAsync(player.UserId, targetData)
	end)

	return success
end

function DailyRewards.GetData(player : Player)

	if CachedData[player] then
		CachedData[player] = RefreshDataForCurrentCycle(player, CachedData[player])
		return CachedData[player]
	end

	local success, result = pcall(function()
		return DailyRewardDS:GetAsync(player.UserId)
	end)

	--print(result)
	--if success and result then
	--	local LastClaimed = result.LastClaimed
	--	local timePassedSinceLJ = os.time()-LastClaimed

	--	if timePassedSinceLJ>=TimerValue*2 then
	--		--warn("reset")
	--		result = nil
	--	end
	--end

	--print(success,result)
	if success and result then
		result = RefreshDataForCurrentCycle(player, result)
		CachedData[player] = result
		return result
	elseif success and not result then
		return DailyRewards.Update(player)
	else
		--warn(result)
	end
end

function DailyRewards.Update(player : Player, data)

	local defaultData = data or {Claimed = {}, LastClaimed = os.time(),TimeLeft = 0}

	CachedData[player] = defaultData

	if not data then
		SaveData(player, defaultData)
	end

	return defaultData
	--print(success,result)
end

local function ShouldResetClaimCycle(data)
	if not data then return false end
	if type(data.Claimed) ~= "table" then return false end
	if #data.Claimed < TOTAL_DAILY_REWARDS then return false end
	if type(data.LastClaimed) ~= "number" then return true end

	return os.time() - data.LastClaimed >= TimerValue
end

RefreshDataForCurrentCycle = function(player : Player, data)
	local targetData = data or {Claimed = {}, LastClaimed = os.time(), TimeLeft = 0}

	if type(targetData.Claimed) ~= "table" then
		targetData.Claimed = {}
	end

	if ShouldResetClaimCycle(targetData) then
		targetData = {
			Claimed = {};
			LastClaimed = os.time();
			TimeLeft = 0;
		}

		if data and data.CanClaimAll then
			targetData.CanClaimAll = true
		end

		CachedData[player] = targetData
		SaveData(player, targetData)
	end

	targetData.TimeLeft = math.max(0, TimerValue - (os.time() - targetData.LastClaimed))
	return targetData
end

local function GetNextUnclaimedDay(data)
	for day = 1, TOTAL_DAILY_REWARDS do
		if not table.find(data.Claimed, day) then
			return day
		end
	end
end

local function ResetClaimCycleNow(player: Player, data)
	local targetData = {
		Claimed = {};
		LastClaimed = os.time();
		TimeLeft = 0;
	}

	if data and data.CanClaimAll then
		targetData.CanClaimAll = true
	end

	CachedData[player] = targetData
	SaveData(player, targetData)
	return targetData
end

function DailyRewards.Claim(player : Player, args)
	if ClaimLocks[player] then return end
	ClaimLocks[player] = true

	local data = DailyRewards.GetData(player)
	if not data then
		ClaimLocks[player] = nil
		return
	end

	local hasSkipAll = player:GetAttribute("SkipAll") == true
	if hasSkipAll then
		data.CanClaimAll = true

		if not GetNextUnclaimedDay(data) then
			data = ResetClaimCycleNow(player, data)
		end
	end

	local claimDay = GetNextUnclaimedDay(data)
	local requestedDay = args and tonumber(args.Day)
	if hasSkipAll and requestedDay and requestedDay >= 1 and requestedDay <= TOTAL_DAILY_REWARDS then
		if table.find(data.Claimed, requestedDay) then
			ClaimLocks[player] = nil
			return
		end

		claimDay = requestedDay
	end

	if not claimDay then
		ClaimLocks[player] = nil
		return
	end

	--print(player,claimDay)

	if claimDay >1 then
		local canClaimBool = CanClaim(data)
		--print("can clain",canClaimBool)
		if not canClaimBool and not data.CanClaimAll then
			ClaimLocks[player] = nil
			return
		end
		--if not CanClaim(playerObj,data) then return end
	end

	local customStats = player:FindFirstChild("CustomStats")

	local stats = player:FindFirstChild("leaderstats")
	local wins = stats and stats:FindFirstChild("Wins")

	if claimDay ==1 then
		CashService.IncrementCash(player,50)

	elseif claimDay == 2 then
		ChairCollectionService.IncrementCollectionAmount(player, "Avocado", 1)

	elseif claimDay == 3 then
		CashService.IncrementCash(player,5000)


	elseif claimDay == 4 then
		EventSpinnerTicketService.Increment_EventSpinnerTickets(player,10*5)

	elseif claimDay == 5 then
		CashService.IncrementCash(player,25000)

	elseif claimDay == 6 then
		EventSpinnerTicketService.Increment_EventSpinnerTickets(player,10*10)


	elseif claimDay == 7 then
		ChairCollectionService.IncrementCollectionAmount(player, "Galaxy", 1)
	end

	--print("current time left",data.TimeLeft,"time since lST CLAIMED",os.time()-data.LastClaimed)

	data.LastClaimed = os.time()
	data.TimeLeft = TimerValue
	table.insert(data.Claimed,claimDay)

	--print("new time left",data.TimeLeft,"new time since last claimed",os.time()-data.LastClaimed)

	local completedAllRewards = #data.Claimed >= TOTAL_DAILY_REWARDS
	DailyRewards.Update(player,data)
	CachedData[player] = data
	ClaimLocks[player] = nil

	return true, data, completedAllRewards
end

function DailyRewards.PlayerAdded(player : Player)
	if player:GetAttribute("SkipAll") then
		local data = DailyRewards.GetData(player)
		data.CanClaimAll = true
		if not GetNextUnclaimedDay(data) then
			data = ResetClaimCycleNow(player, data)
		end
	end

	player:GetAttributeChangedSignal("SkipAll"):Connect(function()
		if player:GetAttribute("SkipAll") then
			local data = DailyRewards.GetData(player)
			data.CanClaimAll = true
			if not GetNextUnclaimedDay(data) then
				data = ResetClaimCycleNow(player, data)
			end
		end
	end)
end

function DailyRewards.PlayerRemoving(player : Player)

	if not CachedData[player] then
		ClaimLocks[player] = nil
		return
	end
	local success = pcall(function()
		--CachedData[player].LastClaimed = os.time()
		SaveData(player, CachedData[player])
	end)
	CachedData[player] = nil

	if Connections[player] then
		Connections[player]:Disconnect()
		Connections[player] = nil
	end

	ClaimLocks[player] = nil
end

function DailyRewards.OnEvent(player : Player,args)
	if not DailyRewards[args.Action] then
		warn("undefined action")
		return
	end
	return DailyRewards[args.Action](player,args)
end

function DailyRewards.Init()
	RPS.RemoteEvents.DailyRewards.OnServerInvoke = DailyRewards.OnEvent
	Players.PlayerAdded:Connect(DailyRewards.PlayerAdded)
	Players.PlayerRemoving:Connect(DailyRewards.PlayerRemoving)

	for _, player in ipairs(Players:GetPlayers()) do
		DailyRewards.PlayerAdded(player)
	end

	task.spawn(TimerValueRun)
end
--utils--

function CanClaim(data)
	--if playerObj.Player.UserId == 4938536034 then return true end
	if os.time() - data.LastClaimed < TimerValue then return end
	return true
end

function TimerValueRun()
	while true do
		task.wait(1)
		for _, player in ipairs(Players:GetChildren()) do
			local data = CachedData[player]
			if not data then continue end
			data.TimeLeft -= 1
			data.TimeLeft=math.max(data.TimeLeft,0)
		end
	end
end

task.spawn(DailyRewards.Init)

return DailyRewards
