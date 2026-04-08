--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local MarketplaceService = game:GetService("MarketplaceService")

-- Server Framework
local Framework          = game.ServerScriptService.Framework
local SavedDataService   = require(Framework.SavedData.SavedDataService)
local LeaderStatsService = require(Framework.LeaderStatsService.LeaderStatsService)
local PlayerStatsService = require(Framework.PlayerStatsService.PlayerStatsService)

-- Server Services 
local ServerServices = game.ServerScriptService.Services

-- Server Player Services 
local FriendsTrackerService    = require(game.ServerScriptService.Services.PlayerServices.FriendsTrackerService)
local GroupTrackerService      = require(game.ServerScriptService.Services.PlayerServices.GroupTrackerService)

-- Game Services
local CashService              = require(game.ServerScriptService.Services.PlayerServices.CashService)
local WinsService              = require(game.ServerScriptService.Services.PlayerServices.WinsService)
local WinStreakService         = require(game.ServerScriptService.Services.PlayerServices.WinStreakService)

-- Special Roll Services
local LuckyRollService         = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.LuckyRollService)
local SuperRollService         = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.SuperRollService)
local GuaranteedJackpotService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.GuaranteedJackpotService)

-- Chair Services
local ChairConfig              = require(game.ReplicatedStorage.Services.Configs.ChairConfig)
local ChairDisplayCollisionService = require(ServerServices.ChairDisplayCollisionService)
local KeyService               = require(game.ServerScriptService.Services.PlayerServices.Chair.KeyService)
local ChairCollectionService   = require(game.ServerScriptService.Services.PlayerServices.Chair.ChairCollectionService)
local ChairEquipService        = require(game.ServerScriptService.Services.PlayerServices.Chair.ChairEquipService)
local ChairShopRotation        = require(game.ServerScriptService.Services.PlayerServices.Chair.ChairShopRotation)

-- Luck Services
local NameTagService = require(ServerServices.PlayerServices.NameTagService)
local LuckService = require(ServerServices.PlayerServices.LuckService)

-- New Player Services
local BounceCheckService = require(ServerServices.PlayerServices.BounceCheckService)
local StarterQuestService = require(ServerServices.PlayerServices.StarterQuestService)

-- Stats
local GoldTableStatsService = require(ServerServices.PlayerServices.GoldTableStatsService)

-- Daily Quest
local DailyQuestService = require(ServerServices.PlayerServices.DailyQuestService)

-- Events
local EventSpinnerTicketService = require(game.ServerScriptService.Services.PlayerServices.Event.EventSpinnerTicketService) 
local EventSpinnerService       = require(game.ServerScriptService.Services.PlayerServices.Event.EventSpinnerService) 
local EventService              = require(game.ServerScriptService.Services.PlayerServices.Event.EventService) 
local Event_ServerJackpotReward_Service = require(game.ServerScriptService.Services.PlayerServices.Event.Event_ServerJackpotReward_Service) 

local Cash_GlobalLeaderboard = require(ServerServices.PlayerServices.CashService.Cash_GlobalLeaderboard)
local Wins_GlobalLeaderboard = require(ServerServices.PlayerServices.WinsService.Wins_GlobalLeaderboard)
local WinStreak_GlobalLeaderboard = require(ServerServices.PlayerServices.WinStreakService.WinStreak_GlobalLeaderboard)

local Cash_TopDancingModel = require(ServerServices.PlayerServices.CashService.Cash_TopDancingModel)
local Wins_TopDancingModel = require(ServerServices.PlayerServices.WinsService.Wins_TopDancingModel)
local WinStreak_TopDancingModel = require(ServerServices.PlayerServices.WinStreakService.WinStreak_TopDancingModel)

-- Server Services
local GameTablesManager = require(ServerServices.GameTablesManager)
local RevengeProfileManager = require(ServerServices.RevengeProfileManager)

-- Developer Product Services
local ServerDeveloperProductsManager = require(ServerServices.DeveloperProductServices.ServerDeveloperProductsManager)

-- Unused For Now
local ProductManager = require(Framework.SavedData.ProductManager)

-- Owners
local GiveFlyingCarpetService = require(ServerServices.PlayerServices.GiveFlyingCarpetService)
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function WarnPlayerStepFailure(player, stepName, err)
	warn(string.format("[Main_Server] %s failed for %s (%d): %s", stepName, player.Name, player.UserId, tostring(err)))
end

local function SafeRunPlayerStep(player, stepName, callback)
	local success, err = pcall(callback)
	if not success then
		WarnPlayerStepFailure(player, stepName, err)
		return false
	end

	return true
end

local function SafeUserOwnsGamePassAsync(player, gamePassId)
	local success, ownsGamePass = pcall(function()
		return MarketplaceService:UserOwnsGamePassAsync(player.UserId, gamePassId)
	end)

	if not success then
		WarnPlayerStepFailure(player, "MarketplaceService:UserOwnsGamePassAsync", ownsGamePass)
		return false
	end

	return ownsGamePass
end

local function HandlePlayerAdded(player)
	-- Server Frameworks
	SafeRunPlayerStep(player, "LeaderStatsService.OnPlayerAdded", function()
		LeaderStatsService.OnPlayerAdded(player)
	end)
	SafeRunPlayerStep(player, "PlayerStatsService.OnPlayerAdded", function()
		PlayerStatsService.OnPlayerAdded(player)
	end)

	-- Server Player Services 
	SafeRunPlayerStep(player, "FriendsTrackerService.OnPlayerAdded", function()
		FriendsTrackerService.OnPlayerAdded(player)
	end)
	SafeRunPlayerStep(player, "GroupTrackerService.OnPlayerAdded", function()
		GroupTrackerService.OnPlayerAdded(player)
	end)

	-- Game Services
	SafeRunPlayerStep(player, "CashService.OnPlayerAdded", function()
		CashService.OnPlayerAdded(player)
	end)
	SafeRunPlayerStep(player, "WinsService.OnPlayerAdded", function()
		WinsService.OnPlayerAdded(player)
	end)
	SafeRunPlayerStep(player, "WinStreakService.OnPlayerAdded", function()
		WinStreakService.OnPlayerAdded(player)
	end)

	-- Special Rolls
	SafeRunPlayerStep(player, "LuckyRollService.OnPlayerAdded", function()
		LuckyRollService.OnPlayerAdded(player)
	end)
	SafeRunPlayerStep(player, "SuperRollService.OnPlayerAdded", function()
		SuperRollService.OnPlayerAdded(player)
	end)
	SafeRunPlayerStep(player, "GuaranteedJackpotService.OnPlayerAdded", function()
		GuaranteedJackpotService.OnPlayerAdded(player)
	end)

	-- Chair Services
	SafeRunPlayerStep(player, "KeyService.OnPlayerAdded", function()
		KeyService.OnPlayerAdded(player)
	end)
	SafeRunPlayerStep(player, "ChairCollectionService.OnPlayerAdded", function()
		ChairCollectionService.OnPlayerAdded(player)
	end)
	SafeRunPlayerStep(player, "ChairEquipService.OnPlayerAdded", function()
		ChairEquipService.OnPlayerAdded(player)
	end)

	-- Luck Services
	SafeRunPlayerStep(player, "NameTagService.OnPlayerAdded", function()
		NameTagService.OnPlayerAdded(player)
	end)
	SafeRunPlayerStep(player, "LuckService.OnPlayerAdded", function()
		LuckService.OnPlayerAdded(player)
	end)

	-- New Player Services
	SafeRunPlayerStep(player, "BounceCheckService.OnPlayerAdded", function()
		BounceCheckService.OnPlayerAdded(player)
	end)
	SafeRunPlayerStep(player, "StarterQuestService.OnPlayerAdded", function()
		StarterQuestService.OnPlayerAdded(player)
	end)

	-- Stats
	SafeRunPlayerStep(player, "GoldTableStatsService.OnPlayerAdded", function()
		GoldTableStatsService.OnPlayerAdded(player)
	end)

	-- Daily Quest
	SafeRunPlayerStep(player, "DailyQuestService.OnPlayerAdded", function()
		DailyQuestService.OnPlayerAdded(player)
	end)

	-- Events
	SafeRunPlayerStep(player, "EventSpinnerTicketService.OnPlayerAdded", function()
		EventSpinnerTicketService.OnPlayerAdded(player)
	end)

	-- Flying Carpet Service
	SafeRunPlayerStep(player, "GiveFlyingCarpetService.OnPlayerAdded", function()
		GiveFlyingCarpetService.OnPlayerAdded(player)
	end)

	if SafeUserOwnsGamePassAsync(player, 1752444862) then
		player:SetAttribute("CanUseAutoSpin", true)
	end
end

local function HandlePlayerRemoving(player)

	-- Server Player Services 
	SafeRunPlayerStep(player, "FriendsTrackerService.OnPlayerRemoving", function()
		FriendsTrackerService.OnPlayerRemoving(player)
	end)
	SafeRunPlayerStep(player, "GroupTrackerService.OnPlayerRemoving", function()
		GroupTrackerService.OnPlayerRemoving(player)
	end)

	SafeRunPlayerStep(player, "Cash_GlobalLeaderboard.OnPlayerRemoving", function()
		Cash_GlobalLeaderboard.OnPlayerRemoving(player)
	end)
	SafeRunPlayerStep(player, "Wins_GlobalLeaderboard.OnPlayerRemoving", function()
		Wins_GlobalLeaderboard.OnPlayerRemoving(player)
	end)
	SafeRunPlayerStep(player, "WinStreak_GlobalLeaderboard.OnPlayerRemoving", function()
		WinStreak_GlobalLeaderboard.OnPlayerRemoving(player)
	end)
end

local function HandleHumanoidCreated(player)

end

local function HandleHumanoidDied(player)

end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
Players.PlayerAdded:Connect(function(player)

	-- Retrieve Permanent Data Profile Of Player
	local profileLoadSucceeded, success = pcall(function()
		return SavedDataService.OnPlayerAdded(player)
	end)
	if not profileLoadSucceeded then
		WarnPlayerStepFailure(player, "SavedDataService.OnPlayerAdded", success)
		player:Kick("Data failed to load. Please rejoin.")
		return
	end
	if not success then return end

	-- Additional Player Set Up
	HandlePlayerAdded(player)

	-- Player character is already here
	if player.Character then
		local character = player.Character

		-- Humanoid Created
		local humanoid = character:WaitForChild("Humanoid")
		HandleHumanoidCreated(player, character, humanoid)

		-- Humanoid Died
		humanoid.Died:Connect(function()
			HandleHumanoidDied(player, character, humanoid)
		end)
	end

	-- Player's character Added
	player.CharacterAdded:Connect(function(character)

		-- Humanoid Created
		local humanoid = character:WaitForChild("Humanoid")
		HandleHumanoidCreated(player, character, humanoid)

		-- Humanoid Died
		humanoid.Died:Connect(function()
			HandleHumanoidDied(player, character, humanoid)
		end)
	end)

end)

Players.PlayerRemoving:Connect(function(player)
	if not SavedDataService.HasProfile(player) then return end  -- No profile

	-- Handle Player Removal
	HandlePlayerRemoving(player)

	-- Remove Permanent Data Profile Of Player
	local removeSucceeded, success = pcall(function()
		return SavedDataService.OnPlayerRemoving(player)
	end)
	if not removeSucceeded then
		WarnPlayerStepFailure(player, "SavedDataService.OnPlayerRemoving", success)
		return
	end
	if not success then return end
end)

game.ReplicatedStorage.RemoteEvents.TrollEvent.OnServerEvent:Connect(function(p, TargetName)
	print("[TrollEvent] Received from", p.Name, "target=", TargetName)
	local pg = p:FindFirstChild("PlayerGui")
	if not pg then warn("[TrollEvent]", p.Name, "has no PlayerGui yet") return end
	local trollUi = pg:FindFirstChild("TrollUi")
	if not trollUi then warn("[TrollEvent]", p.Name, "has no TrollUi ScreenGui") return end
	local targetValue = trollUi:FindFirstChild("Target")
	if not targetValue then
		warn("[TrollEvent]", p.Name, "TrollUi has no 'Target' StringValue — creating one to unblock ProcessReceipt")
		targetValue = Instance.new("StringValue")
		targetValue.Name = "Target"
		targetValue.Parent = trollUi
	end
	targetValue.Value = TargetName
	print("[TrollEvent]", p.Name, "Target.Value set to", TargetName)
end)
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Player Services
FriendsTrackerService.Initialize()
GroupTrackerService.Initialize()

-- Chair Services
ChairDisplayCollisionService.Initialize()
ChairCollectionService.Initialize()
ChairEquipService.Initialize()
ChairShopRotation.Initialize()

-- Luck Initialize
NameTagService.Initialize()
LuckService.Initalize()

-- New Player Services
BounceCheckService.Initialize()

Cash_GlobalLeaderboard.Initialize()
Wins_GlobalLeaderboard.Initialize()
WinStreak_GlobalLeaderboard.Initialize()

Cash_TopDancingModel.Initialize()
Wins_TopDancingModel.Initialize()
WinStreak_TopDancingModel.Initialize()


-- Game Services
GameTablesManager.Initialize()
RevengeProfileManager.Initialize()

-- Developer Product Services
ServerDeveloperProductsManager.Initialize()

-- Stats
GoldTableStatsService.Initialize()

-- Daily Quest
DailyQuestService.Initialize()

-- Events
EventSpinnerTicketService.Initialize()
EventSpinnerService.Initialize()
EventService.Initialize()
Event_ServerJackpotReward_Service.Initialize()
--------------------------------------------------------------------------------------------------------------
