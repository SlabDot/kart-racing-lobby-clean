local State = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local StarterGui = game:GetService("StarterGui")
local LocalPlayer = Players.LocalPlayer

-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local PlayerStateEnum = Enums.PlayerStateEnum
local PlayerResultsEnum = Enums.PlayerResultsEnum

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Config
local GameTableConfig = require(game.ReplicatedStorage.Services.Configs.GameTableConfig)

-- Player State Utils
local PlayerStateService = require(script.Parent.Parent.PlayerStateService)

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- Remote Events
local RequestRevenge_RemoteEvent = game.ReplicatedStorage.RemoteEvents.DeveloperProducts.RequestRevenge

-- UI References
local ButtonAnimations = require(game.ReplicatedStorage.Framework.UI.ButtonAnimations)
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

-- GUI References
local PlayerStateGui = PlayerGui:WaitForChild("PlayerStateGui")
local PlayerResultGui = PlayerGui:WaitForChild("PlayerResultGui")


-- Specific UI References
local Friend_Frame = PlayerResultGui:WaitForChild("Friend_Frame")
local FriendButton = Friend_Frame:WaitForChild("FriendButton")
local PlayAgainButton = Friend_Frame:WaitForChild("PlayAgainButton")

local StealBack_Frame = PlayerResultGui:WaitForChild("StealBack_Frame")
local StealButton = StealBack_Frame:WaitForChild("StealButton")
local StealCountDownTextLabel = StealButton:WaitForChild("StealCountDownTextLabel")
local PlayAgainButton2 = StealBack_Frame:WaitForChild("PlayAgainButton")

-- Constants
local COUNT_DOWN_CONNECTION_KEY = "Results_CountDown_Connection"
local REVENGE_COUNT_DOWN_CONNECTION_KEY = "Revenge_CountDown_Connection"

local PLAYER1_RESULTS_ATTRIBUTE = "Player1_Results"
local PLAYER2_RESULTS_ATTRIBUTE = "Player2_Results"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function CameraTween(PlayerStateManager)
	local camera = workspace.CurrentCamera
	camera.CameraType = Enum.CameraType.Scriptable
	
	local gameTableModel = PlayerStateManager.CurrentGameTableModel
	
	-- Initialize lock in
	Utils.TweenCameraToModel(gameTableModel, GameTableConfig.CAMERA_OFFSET, GameTableConfig.CAMERA_TILT_DEGREES, 0)
	
	-- Drumroll In
	UISounds:PlaySound_Drumroll()
	
	-- Zoom In
	Utils.TweenCameraAroundModel(gameTableModel, GameTableConfig.CAMERA_OFFSET, GameTableConfig.CAMERA_ZOOM_IN_OFFSET, GameTableConfig.CAMERA_ZOOM_IN_DURATION)

	-- Zoom Out
	task.delay(GameTableConfig.CAMERA_ZOOM_IN_DURATION, function()
		Utils.TweenCameraAroundModel(gameTableModel, GameTableConfig.CAMERA_ZOOM_IN_OFFSET, GameTableConfig.CAMERA_OFFSET, GameTableConfig.CAMERA_ZOOM_OUT_DURATION)
		--task.wait(GameTableConfig.CAMERA_ZOOM_IN_DURATION)
		LocalPlayer:SetAttribute("Stealer",true)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function GetPlayer1_Results(PlayerStateManager)
	return PlayerStateManager.CurrentGameTableModel:GetAttribute(PLAYER1_RESULTS_ATTRIBUTE)
end

local function GetPlayer2_Results(PlayerStateManager)
	return PlayerStateManager.CurrentGameTableModel:GetAttribute(PLAYER2_RESULTS_ATTRIBUTE)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function InitializeButtonAnimations()

	-- Friend Button Animation
	ButtonAnimations.OnHover_Expand(FriendButton)
	ButtonAnimations.OnHover_StrokeThickness(FriendButton)
	ButtonAnimations.OnClick_Shrink(FriendButton)
	
	-- Play Again Button Animation
	ButtonAnimations.OnHover_Expand(PlayAgainButton)
	ButtonAnimations.OnHover_StrokeThickness(PlayAgainButton)
	ButtonAnimations.OnClick_Shrink(PlayAgainButton)

	-- Steal Button Animation
	ButtonAnimations.ApplyEffect_Shine(StealButton)
	ButtonAnimations.OnHover_Expand(StealButton)
	ButtonAnimations.OnHover_StrokeThickness(StealButton)
	ButtonAnimations.OnClick_Shrink(StealButton)
end

local function InitializeButtonLogic(PlayerStateManager)
	
	-- Friend Button Logic
	FriendButton.Activated:Connect(function()
		UISounds:PlaySound_ButtonTick()
		
		local opponentPlayer = Players:GetPlayerByUserId(PlayerStateManager.LastRound_Opponent_UserId)
		if not opponentPlayer then return end
		StarterGui:SetCore("PromptSendFriendRequest", opponentPlayer)
	end)
	
	-- Play Again Button Logic
	
	local function PlayAgainButtonClicked()
		UISounds:PlaySound_ButtonTick()

		local character = LocalPlayer.Character
		if not character then return end                                    -- No character

		local humanoid = character:FindFirstChild("Humanoid")
		if not humanoid then return end                                     -- No humanoid

		local seat = PlayerStateManager.LastRound_Seat
		if not seat then return end                                         -- No last seat

		if PlayerStateService.GetSeat(PlayerStateManager) then return end   -- Already at the seat

		if not PlayerStateManager.CanPlayAgain then return end              -- Can't play again yet

		-- Sit On The Last Seat
		PlayerStateManager.LastRound_Seat:Sit(humanoid)

		-- Enable Player State GUI
		PlayerStateGui.Enabled = true

		Friend_Frame.Visible = false
		StealBack_Frame.Visible = false
		
	end
	PlayAgainButton.Activated:Connect(PlayAgainButtonClicked)
	PlayAgainButton2.Activated:Connect(PlayAgainButtonClicked)
	LocalPlayer.PlayerGui.PlayerStateGui.IdleStateFrame.Frame.PlayAgainButton.MouseButton1Click:Connect(PlayAgainButtonClicked)
	-- Steal Button Logic
	StealButton.Activated:Connect(function()
		UISounds:PlaySound_ButtonTick()
		
		-- Send request to server
		RequestRevenge_RemoteEvent:FireServer()
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function UpdateLastRoundVariables(PlayerStateManager)
	local localPlayer_UserId = LocalPlayer.UserId
	
	-- Local player is player1
	if localPlayer_UserId == PlayerStateManager:GetPlayer1_UserId() then
		PlayerStateManager.LastRound_Results = GetPlayer1_Results(PlayerStateManager)
		PlayerStateManager.LastRound_Opponent_UserId = PlayerStateManager:GetPlayer2_UserId()
		
	-- Local player is player2
	elseif localPlayer_UserId == PlayerStateManager:GetPlayer2_UserId() then
		PlayerStateManager.LastRound_Results = GetPlayer2_Results(PlayerStateManager)
		PlayerStateManager.LastRound_Opponent_UserId = PlayerStateManager:GetPlayer1_UserId()
	end
	
	PlayerStateManager.LastRound_ChosenPrize = PlayerStateManager:GetChosenPrizeAmount()
	PlayerStateManager.LastRound_Seat = PlayerStateService.GetSeat(PlayerStateManager)
end

local function PlaySound_Result(PlayerStateManager)
	task.delay(GameTableConfig.CAMERA_ZOOM_IN_DURATION, function()
		if PlayerStateManager.LastRound_Results == PlayerResultsEnum.SUCCESSFUL_SPLIT or PlayerStateManager.LastRound_Results == PlayerResultsEnum.SUCCESSFUL_STEAL then
			UISounds.PlaySound_Win()
		elseif PlayerStateManager.LastRound_Results == PlayerResultsEnum.FAILED_SPLIT or PlayerStateManager.LastRound_Results == PlayerResultsEnum.FAILED_STEAL then
			UISounds.PlaySound_Lose()
		end
	end)
end

local function ShowPlayerResultGui(PlayerStateManager)
	-- Cache variables in case opponent leaves early
	local lastChangedGameTableState = PlayerStateManager:GetLastChangedGameTableState()
	
	--warn(lastChangedGameTableState)
	--warn(PlayerStateManager.LastRound_Results)
	
	task.delay(GameTableConfig.CAMERA_ZOOM_IN_DURATION + GameTableConfig.CAMERA_ZOOM_OUT_DURATION, function()
		
		local showDuration = 0
		
		-- Successfuly split
		if PlayerStateManager.LastRound_Results == PlayerResultsEnum.SUCCESSFUL_SPLIT then
			Friend_Frame.Visible = true
			showDuration = GameTableConfig.PLAYER_RESULT_FRIEND_DURATION
			
		-- Stolen from
		elseif PlayerStateManager.LastRound_Results == PlayerResultsEnum.FAILED_SPLIT or PlayerStateManager.LastRound_Results == PlayerResultsEnum.FAILED_STEAL then
			StealBack_Frame.Visible = true
			showDuration = GameTableConfig.PLAYER_RESULT_REVENGE_DURATION
			
			local OnUpdate = function(remainingTime)
				-- Update Count Down Text
				local displayTime = math.ceil(remainingTime)
				StealCountDownTextLabel.Text = "" .. displayTime .. "s"
			end
			
			-- The PlayerStateService.StartCountDown always starts at the start of the current state
			-- Calculate the time that has passed since the start of the current state.
			local timeOffset = Utils.Now() - lastChangedGameTableState
			
			PlayerStateService.StartCountDown(PlayerStateManager, REVENGE_COUNT_DOWN_CONNECTION_KEY, showDuration + timeOffset, OnUpdate)
			
		-- Successful Steal
		else 
			-- No prompt
			return
		end
		
		-- Disable Player State GUI
		PlayerStateGui.Enabled = false
		
		task.wait(showDuration)
		
		-- Enable Player State GUI
		PlayerStateGui.Enabled = true

		Friend_Frame.Visible = false
		StealBack_Frame.Visible = false	
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
State.StateEnum = PlayerStateEnum.RESULTS

function State.OnInitialize(PlayerStateManager)
		
	-- Initialize Last Round Variables
	PlayerStateManager.LastRound_Results = nil
	PlayerStateManager.LastRound_Opponent_UserId = nil
	PlayerStateManager.LastRound_ChosenPrize = nil
	PlayerStateManager.LastRound_Seat = nil
	
	-- Initialize UI
	InitializeButtonAnimations()
	InitializeButtonLogic(PlayerStateManager)

	-- Initialize Count Down Connection
	PlayerStateManager[COUNT_DOWN_CONNECTION_KEY] = nil
end

function State.OnEnter(PlayerStateManager)
	
	PlayerStateManager.CanPlayAgain = false
	
	-- Last Round Variables
	UpdateLastRoundVariables(PlayerStateManager)
	
	-- Play Result Sound
	PlaySound_Result(PlayerStateManager)
	
	-- Show Player Result Gui
	ShowPlayerResultGui(PlayerStateManager)
	
	-- Camera
	CameraTween(PlayerStateManager)
	
	-- Count Down Connection
	local onComplete = function()

	end
	PlayerStateService.StartCountDown(PlayerStateManager, COUNT_DOWN_CONNECTION_KEY, GameTableConfig.RESULTS_WAIT_TIME, nil, onComplete)
end

function State.OnExit(PlayerStateManager)
			
	-- Camera
	PlayerStateService.ExitCameraLock()
	
	-- Teleport Player out
	PlayerStateService.TeleportPlayerFromGameTable(PlayerStateManager)
	
	-- Disconnect Count Down Connection
	PlayerStateManager:Disconnect(COUNT_DOWN_CONNECTION_KEY)
end
--------------------------------------------------------------------------------------------------------------


return State
