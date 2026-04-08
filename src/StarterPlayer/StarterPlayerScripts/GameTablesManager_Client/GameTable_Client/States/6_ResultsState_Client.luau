local State = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local GameTableStateEnum = Enums.GameTableStateEnum
local PlayerResultsEnum = Enums.PlayerResultsEnum

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- GameTable Utils
local GameTableConfig = require(game.ReplicatedStorage.Services.Configs.GameTableConfig)
local GameTableService_Client = require(script.Parent.Parent.GameTableService_Client)

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- Constants
local COUNT_DOWN_CONNECTION_KEY = "Results_CountDown_Connection"

local PLAYER1_RESULTS_ATTRIBUTE = "Player1_Results"
local PLAYER2_RESULTS_ATTRIBUTE = "Player2_Results"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function GetPlayer1_Results(GameTable_Client)
	return GameTable_Client.Model:GetAttribute(PLAYER1_RESULTS_ATTRIBUTE)
end

local function GetPlayer2_Results(GameTable_Client)
	return GameTable_Client.Model:GetAttribute(PLAYER2_RESULTS_ATTRIBUTE)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function FlashCharacterColor(player_UserId, player_results)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return end
	
	local character = player.Character
	if not character then return end
	
	if player_results == PlayerResultsEnum.SUCCESSFUL_SPLIT or player_results == PlayerResultsEnum.SUCCESSFUL_STEAL then
		Utils.FlashCharacterHighlight(character, Color3.fromRGB(0, 255, 0), GameTableConfig.FLASH_DURATION)
	elseif player_results == PlayerResultsEnum.FAILED_SPLIT or player_results == PlayerResultsEnum.FAILED_STEAL then
		Utils.FlashCharacterHighlight(character, Color3.fromRGB(255, 0, 0), GameTableConfig.FLASH_DURATION)
	end
end

local function ExplodeCharacter(player_UserId, player_results)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return end

	local character = player.Character
	if not character then return end
	
	local humanoidRootPart = character:FindFirstChild("HumanoidRootPart")
	if not humanoidRootPart then return end
	
	if player_results == PlayerResultsEnum.FAILED_SPLIT or player_results == PlayerResultsEnum.FAILED_STEAL then
		UISounds.PlaySound_CharacterExplosion(character)
		
		-- Create Explosion Visual
		local explosion = Instance.new("Explosion")
		explosion.Parent = workspace
		explosion.Name = "Explosion"
		explosion.Position = humanoidRootPart.Position

		explosion.Visible = true                               -- Explosion still renders visual

		explosion.BlastRadius = 0                              -- No damage or force area
		explosion.BlastPressure = 0                            -- No physical push
		explosion.DestroyJointRadiusPercent = 0                -- No joint breaking

		explosion.ExplosionType = Enum.ExplosionType.NoCraters -- Prevent terrain craters (if applicable)
	end
end

local function HandleResultEffects(GameTable_Client)
	local player1_userId = GameTable_Client:GetPlayer1_UserId()
	local player2_userId = GameTable_Client:GetPlayer2_UserId()
	
	local player1_results = GetPlayer1_Results(GameTable_Client)
	local player2_results = GetPlayer2_Results(GameTable_Client)
	
	-- Flash Color
	task.delay(GameTableConfig.CAMERA_ZOOM_IN_DURATION, function()
		FlashCharacterColor(player1_userId, player1_results)
		FlashCharacterColor(player2_userId, player2_results)
	end)
	
	-- Explode
	task.delay(GameTableConfig.CAMERA_ZOOM_IN_DURATION + GameTableConfig.CAMERA_ZOOM_OUT_DURATION + GameTableConfig.FLASH_DURATION, function()
		ExplodeCharacter(player1_userId, player1_results)
		ExplodeCharacter(player2_userId, player2_results)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
State.StateEnum = GameTableStateEnum.RESULTS

function State.OnInitialize(GameTable_Client)
	-- Initialize UI
	GameTable_Client.Results_Frame = GameTable_Client.Model.BillboardGui.Results_Frame

	-- Initialize Count Down Connection
	GameTable_Client[COUNT_DOWN_CONNECTION_KEY] = nil
end

function State.OnEnter(GameTable_Client)
	-- Show UI
	-- GameTable_Client.Results_Frame.Visible = true
	
	-- Show Chosen Prize Model
	GameTable_Client:_togglePrizeModelVisible(GameTable_Client:GetChosenPrizeAmount(), true)
	
	-- Handle Result Effects
	HandleResultEffects(GameTable_Client)
	
	-- Count Down Connection
	local onUpdate = function(remainingTime)
		local displayTime = math.ceil(remainingTime)
		GameTable_Client.Results_Frame.TextLabel.Text = "Results In: " .. displayTime .. "s" 
			.. " [P1: " .. GetPlayer1_Results(GameTable_Client) .. "]"
			.. " [P2: " .. GetPlayer2_Results(GameTable_Client) .. "]"
	end
	GameTableService_Client.StartCountdown(GameTable_Client, COUNT_DOWN_CONNECTION_KEY, GameTableConfig.RESULTS_WAIT_TIME, onUpdate)
end

function State.OnExit(GameTable_Client)
	-- Hide UI
	GameTable_Client.Results_Frame.Visible = false
	
	-- Hide Chosen Prize Model
	GameTable_Client:_togglePrizeModelVisible(GameTable_Client:GetChosenPrizeAmount(), false)

	-- Disconnect Count Down Connection
	GameTable_Client:Disconnect(COUNT_DOWN_CONNECTION_KEY)
end
--------------------------------------------------------------------------------------------------------------


return State
