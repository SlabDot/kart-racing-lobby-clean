local EasterRewards = {}

--Services--
local DS = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local RPS = game:GetService("ReplicatedStorage")

--DataStores--
local EasterRewardDS = DS:GetDataStore("EasterRewardDS")

local CashService = require(game.ServerScriptService.Services.PlayerServices.CashService)
local ChairCollectionService = require(game.ServerScriptService.Services.PlayerServices.Chair.ChairCollectionService)
local EventSpinnerTicketService = require(game.ServerScriptService.Services.PlayerServices.Event.EventSpinnerTicketService)
local KeyService = require(game.ServerScriptService.Services.PlayerServices.Chair.KeyService)

--Remotes--

--Vars--
local CachedData = {}
local TimerValue = 86400
--local TimerValue = 10

local function GetClaimedCount(data)
	local claimedCount = 0
	for _, _ in ipairs(data.Claimed) do
		claimedCount += 1
	end
	return claimedCount
end

local function GetNextUnclaimedDay(data)
	for day = 1, 7 do
		if not table.find(data.Claimed, day) then
			return day
		end
	end
	return nil
end

function EasterRewards.GetData(player : Player)
	if CachedData[player] then
		return CachedData[player]
	end



	local success, result = pcall(function()
		return EasterRewardDS:GetAsync(player.UserId)
	end)

	if success and result then
		if GetClaimedCount(result) == 7 then
			result.TimeLeft = 0
		else
			result.TimeLeft = math.max(0, TimerValue - (os.time() - result.LastClaimed))
		end

		CachedData[player] = result

		if result.CanClaimAll then
			player:SetAttribute("SkipAllEaster",true)
		end

		return result
	elseif success and not result then
		return EasterRewards.Update(player)
	end
end

function EasterRewards.Update(player : Player, data)

	local defaultData = data or {Claimed = {}, LastClaimed = os.time(),TimeLeft = 0}
	local success, result = pcall(function()
		EasterRewardDS:SetAsync(player.UserId,defaultData)
	end)

	if not data then
		CachedData[player] = defaultData
		return defaultData
	else
		return data
	end
end

function EasterRewards.SkipDay(player : Player, day : number)
	local data = EasterRewards.GetData(player)
	if not data then return end

	local unlockedUntil = data.UnlockedUntil or GetClaimedCount(data)
	local expectedDay = unlockedUntil + 1

	if day ~= expectedDay then
		warn("Wrong day to skip:", day, "expected:", expectedDay)
		return
	end

	if table.find(data.Claimed, day) then
		warn("Day already claimed:", day)
		return
	end

	data.UnlockedUntil = day
	data.TimeLeft = 0
	data.LastClaimed = os.time() - TimerValue

	CachedData[player] = data
	EasterRewards.Update(player, data)

	player:SetAttribute("EasterUnlockedDay", day)
end

function EasterRewards.Claim(player : Player,args)
	local data = EasterRewards.GetData(player)
	if not data then
		return false
	end

	local nextUnclaimedDay = GetNextUnclaimedDay(data)
	if not nextUnclaimedDay then
		return false, data, false
	end

	local claimDay = tonumber(args.Day) or nextUnclaimedDay
	local unlockedUntil = data.UnlockedUntil or GetClaimedCount(data)
	local highestClaimableDay = math.max(unlockedUntil, nextUnclaimedDay)

	if claimDay < 1 or claimDay > 7 then
		return false, data, false
	end

	if table.find(data.Claimed, claimDay) then
		warn("Day already claimed:", claimDay)
		return false, data, false
	end

	if claimDay > highestClaimableDay then
		return false, data, false
	end

	if claimDay > unlockedUntil and claimDay > 1 then
		local canClaimBool = CanClaim(data)
		if not canClaimBool then
			return false, data, false
		end
	end

	local customStats = player:FindFirstChild("CustomStats")

	local stats = player:FindFirstChild("leaderstats")
	local wins = stats and stats:FindFirstChild("Wins")

	if claimDay ==1 then
		KeyService.IncrementKeys(player, 5)
	elseif claimDay == 2 then
		EventSpinnerTicketService.Increment_EventSpinnerTickets(player , 5)
	elseif claimDay == 3 then
		ChairCollectionService.IncrementCollectionAmount(player, "Bunny", 1)
	elseif claimDay == 4 then
		EventSpinnerTicketService.Increment_EventSpinnerTickets(player , 10)
	elseif claimDay == 5 then
		KeyService.IncrementKeys(player, 50)
	elseif claimDay == 6 then
		CashService.IncrementCash(player,50000)
	elseif claimDay == 7 then
		ChairCollectionService.IncrementCollectionAmount(player, "Easter", 1)
	end

	data.LastClaimed = os.time()
	data.TimeLeft = TimerValue
	table.insert(data.Claimed,claimDay)

	--print("new time left",data.TimeLeft,"new time since last claimed",os.time()-data.LastClaimed)

	local reset = false
	if GetClaimedCount(data) == 7 then
		data.CanClaimAll = false
		player:SetAttribute("SkipAllEaster", nil)

		CachedData[player] = data
		EasterRewards.Update(player, data)

		reset = true
		return true, data, reset
	else
		EasterRewards.Update(player, data)
	end

	CachedData[player] = data
	--warn(#data.Claimed == 7)
	return true, data,reset
end

function EasterRewards.PlayerRemoving(player : Player)

	if not CachedData[player] then
		return
	end

	CachedData[player].CanClaimAll = player:GetAttribute("SkipAllEaster")
	local success = pcall(function()
		EasterRewardDS:SetAsync(player.UserId,CachedData[player])
	end)
	CachedData[player] = nil
end

function EasterRewards.OnEvent(player : Player,args)
	if not EasterRewards[args.Action] then
		warn("undefined action")
		return
	end
	return EasterRewards[args.Action](player,args)
end

function EasterRewards.Init()
	game.ReplicatedStorage.BindableEvents.SkipEasterDay.Event:Connect(function(player, day)
		EasterRewards.SkipDay(player, day)
	end)

	RPS.RemoteEvents.EasterRewards.OnServerInvoke = EasterRewards.OnEvent
	Players.PlayerRemoving:Connect(EasterRewards.PlayerRemoving)
	task.spawn(TimerValueRun)
end
--utils--

function CanClaim(data)
	if data.TimeLeft <= 0 then return true end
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

task.spawn(EasterRewards.Init)

return EasterRewards
