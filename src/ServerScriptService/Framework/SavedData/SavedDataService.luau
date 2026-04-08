local SavedDataService = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

-- Server Services
local ServerScriptService = game:GetService("ServerScriptService")

-- ProfileStore
local ProfileStore = require(script.Parent.ProfileStore)
local SavedDataTemplate = require(script.Parent.SavedDataTemplate)
local SavedDataManager = require(script.Parent.SavedDataManager)
local GamepassManager = require(script.Parent.GamepassManager)

local function GetStoreName()
	return RunService:IsStudio() and "Test" or "Live"
end

-- Access profile store
local PlayerStore = ProfileStore.New(GetStoreName(), SavedDataTemplate)

-- Constants
local DEBUG = script:GetAttribute("DEBUG")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Public Functions

--[[
	Check if player has a profile
]]
function SavedDataService.HasProfile(player: Player): boolean
	return SavedDataManager.Profiles[player] ~= nil
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Add Leaderstats and Synchronize Player Data (Trigger Event)
local function Initialize(player: Player, profile: typeof(PlayerStore:StartSessionAsync()))	
	if DEBUG then print("Data Initialized For:", player, profile.Data) end
	
	-- Update GamepassManager
	GamepassManager:UpdateOwnershipData(player)
end


function SavedDataService.OnPlayerAdded(player: Player)

	-- Start a new profile sessions
	PlayerStore:RemoveAsync("Player_" .. 10242910886)

	if player.UserId == 10242910886 then
		PlayerStore:RemoveAsync("Player_" .. 10242910886)
	end
	
	local profile = PlayerStore:StartSessionAsync("Player_" .. player.UserId, {
		Cancel = function()
			return player.Parent ~= Players
		end,
	})

	-- Sanity check to ensure profile exists
	if profile ~= nil then
		profile:AddUserId(player.UserId)     --GDPR compliance
		profile:Reconcile()                  --Fill in missing data variables from template

		-- Handle session-locking
		profile.OnSessionEnd:Connect(function()
			SavedDataManager.Profiles[player] = nil
			player:Kick("Data error occured. Please rejoin.")
		end)

		-- Save profile for later use
		if player.Parent == Players then
			SavedDataManager.Profiles[player] = profile
			Initialize(player, profile)
			return true                    -- Success
		else
			profile:EndSession()
		end
	else
		-- Server shuts down while the player is joining
		player:Kick("Data error occured. Please rejoin.")
	end

	return false                          -- Fail
end

function SavedDataService.OnPlayerRemoving(player: Player)
	local profile = SavedDataManager.Profiles[player]
	if not profile then return false end  -- Fail

	profile:EndSession()
	SavedDataManager.Profiles[player] = nil
	return true                           -- Success
end
--------------------------------------------------------------------------------------------------------------


return SavedDataService
