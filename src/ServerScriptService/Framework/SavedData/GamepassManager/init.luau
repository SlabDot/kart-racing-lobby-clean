--[[
		Manage buying gamepasses and syncing data
]]

local GamepassManager = {}

-- Services
local MarketplaceService = game:GetService("MarketplaceService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

-- References
local DataManager = require(script.Parent.SavedDataManager)
local GamepassList = require(script.GamepassList)

local function GetOrCreateGamepassEntry(profile, passId: string)
	local gamepasses = profile.Data.Gamepasses
	if typeof(gamepasses) ~= "table" then
		gamepasses = {}
		profile.Data.Gamepasses = gamepasses
	end

	local entry = gamepasses[passId]
	if typeof(entry) ~= "table" then
		entry = {
			owned = false,
			awarded = false,
		}
		gamepasses[passId] = entry
	else
		if typeof(entry.owned) ~= "boolean" then
			entry.owned = false
		end
		if typeof(entry.awarded) ~= "boolean" then
			entry.awarded = false
		end
	end

	return entry
end

local function AwardGamepass(player: Player, passId: string, entry)
	if entry.awarded ~= true then
		local awardFunction = GamepassList.Functions[passId]
		if awardFunction then
			awardFunction(player)
			entry.awarded = true
		else
			warn("No awardFunction for gamepass:", passId)
		end
	end
end

-- Prompts a gamepass purchase with the pass' name
function GamepassManager:PromptPurchase(player: Player, name: string)
	local profile = DataManager.Profiles[player]
	if not profile then return end

	local passId: string = GamepassList.GetGamepassId(name)
	if passId == nil then return end

	-- Check if player owns pass from profile (gifted gamepasses)
	local gamepassEntry = GetOrCreateGamepassEntry(profile, passId)
	local hasPass = gamepassEntry.owned
	print(player.Name, "requests gamepass " .. name, "| owned:", hasPass)

	-- Check marketplace for ownership & update
	if hasPass == false then
		local success, message = pcall(function()
			hasPass = MarketplaceService:UserOwnsGamePassAsync(player.UserId, tonumber(passId))
		end)

		if not success then
			warn("Error while checking if player owns gamepass:", message)
			return
		end

		if hasPass == false then
			-- Prompt gamepass purchase
			MarketplaceService:PromptGamePassPurchase(player, tonumber(passId))
		elseif hasPass == true then
			-- Re-sync all gamepass data
			GamepassManager:UpdateOwnershipData(player)
		end
	end
end

-- Award gamepass if purchase is successful
function GamepassManager:OnPromptPurchaseFinished(player: Player, gamepassId: number, wasPurchased: boolean)
	if wasPurchased == false then return end
	gamepassId = tostring(gamepassId)

	local profile = DataManager.Profiles[player]
	if not profile then return end

	-- Save gamepass ownership
	local gamepassEntry = GetOrCreateGamepassEntry(profile, gamepassId)
	gamepassEntry.owned = true
	AwardGamepass(player, gamepassId, gamepassEntry)
end

-- Checks & updates if player owns each gamepass
function GamepassManager:UpdateOwnershipData(player: Player)
	local profile = DataManager.Profiles[player]
	if not profile then return end

	-- Loop through all gamepasses
	for passId: string, _ in GamepassList.Functions do
		local gamepassEntry = GetOrCreateGamepassEntry(profile, passId)
		local hasPass = gamepassEntry.owned

		if hasPass == false then
			-- Check marketplace service to see if player owns pass
			local success, message = pcall(function()
				hasPass = MarketplaceService:UserOwnsGamePassAsync(player.UserId, tonumber(passId))
			end)

			if not success then
				warn("Error while checking if player owns gamepass:", message)
				continue
			end

			-- If player owns gamepass, save and award it
			if hasPass == true then
				gamepassEntry.owned = true
			end
		end

		if hasPass == true then
			AwardGamepass(player, passId, gamepassEntry)
		end

	end
end

MarketplaceService.PromptGamePassPurchaseFinished:Connect(function(...)
	GamepassManager:OnPromptPurchaseFinished(...)
end)

ReplicatedStorage.RemoteEvents.RequestGamepass.OnServerEvent:Connect(function(player, gamepassName)
	GamepassManager:PromptPurchase(player, gamepassName)
end)

return GamepassManager
