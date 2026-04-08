local DailyRewards = {}

--Services--
local DS = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local RPS = game:GetService("ReplicatedStorage")

--DataStores--
local DailyRewardDS = DS:GetDataStore("DailyRewardDS")

local CashService = require(game.ServerScriptService.Services.PlayerServices.CashService)
local ChairCollectionService = require(game.ServerScriptService.Services.PlayerServices.Chair.ChairCollectionService)
local EventSpinnerTicketService = require(game.ServerScriptService.Services.PlayerServices.Event.EventSpinnerTicketService)

--Folders--
--local Events = RPS:WaitForChild("Remotes")

--Remotes--

--Vars--
local CachedData = {}
local TimerValue = 86400
--local TimerValue = 10

function DailyRewards.GetData(player : Player)
	
	if CachedData[player] then
		--print("return cache")
		return CachedData[player]
	end
	
	local success, result = pcall(function()
		--DailyRewardDS:RemoveAsync(3698040927)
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
		--print((os.time()-result.LastClaimed))
		--print("LOADED FROM DS:", result.Claimed, "TimeLeft:", result.TimeLeft, "LastClaimed delta:", os.time()-result.LastClaimed)
		if #result.Claimed == 7 then
			result = {
				Claimed = {},
				LastClaimed = os.time() - TimerValue,
				TimeLeft = 0,
				CanClaimAll = false
			}
			pcall(function()
				DailyRewardDS:SetAsync(player.UserId, result)
			end)
		else
			result.TimeLeft = math.max(0, TimerValue - (os.time() - result.LastClaimed))
		end
		
		CachedData[player] = result
		
		if result.CanClaimAll then
			player:SetAttribute("SkipAll",true)
		end
		
		return result
	elseif success and not result then
		return DailyRewards.Update(player)
	else
		--warn(result)
	end
end

function DailyRewards.Update(player : Player, data)
	
	local defaultData = data or {Claimed = {}, LastClaimed = os.time(),TimeLeft = 0}
	local success, result = pcall(function()
		DailyRewardDS:SetAsync(player.UserId,defaultData)
	end)
	
	if not data then
		CachedData[player] = defaultData
		return defaultData
	else
		return data
	end
	--print(success,result)
end

function DailyRewards.Claim(player : Player,args)
	local data = DailyRewards.GetData(player)
	
	local claimDay = #data.Claimed + 1
	
	if player:GetAttribute("SkipAll") then
		claimDay = args.Day or claimDay
	end
	
	--print(player,claimDay)
	
	if claimDay >1 then
		local canClaimBool = CanClaim(data)
		--print("can clain",canClaimBool)
		if not canClaimBool and not player:GetAttribute("SkipAll") then warn("return") return end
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
	
	if table.find(data.Claimed, claimDay) then
		warn("Day already claimed:", claimDay)
		return false, data, false
	end
	
	
	data.LastClaimed = os.time()
	data.TimeLeft = TimerValue
	table.insert(data.Claimed,claimDay)
	
	--print("new time left",data.TimeLeft,"new time since last claimed",os.time()-data.LastClaimed)
	
	local reset = false
	if #data.Claimed == 7 then
		warn("reseting data")
		
		local resetData = {
			Claimed = {},
			LastClaimed = os.time() - TimerValue,
			TimeLeft = 0,
			CanClaimAll = false
		}
		local success = pcall(function()
			DailyRewardDS:SetAsync(player.UserId, resetData)
		end)
		
		CachedData[player] = resetData	
		player:SetAttribute("SkipAll",nil)
		reset = true
		
		return true, resetData, reset
	else
		DailyRewards.Update(player,data)
	end
	
	CachedData[player] = data
	--warn(#data.Claimed == 7)
	return true, data,reset
end

function DailyRewards.PlayerRemoving(player : Player)
	
	if not CachedData[player] then
		return
	end
	
	CachedData[player].CanClaimAll = player:GetAttribute("SkipAll")
	--warn(CachedData[player])
	local success = pcall(function()
		--CachedData[player].LastClaimed = os.time()
		DailyRewardDS:SetAsync(player.UserId,CachedData[player])
	end)
	CachedData[player] = nil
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
	Players.PlayerRemoving:Connect(DailyRewards.PlayerRemoving)
	task.spawn(TimerValueRun)
end
--utils--

function CanClaim(data)
	--if playerObj.Player.UserId == 4938536034 then return true end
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

task.spawn(DailyRewards.Init)

return DailyRewards
