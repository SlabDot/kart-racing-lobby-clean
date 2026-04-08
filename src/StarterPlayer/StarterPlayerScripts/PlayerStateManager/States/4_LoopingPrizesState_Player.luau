local State = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Player = game:GetService("Players")
local LocalPlayer = Player.LocalPlayer

-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local PlayerStateEnum = Enums.PlayerStateEnum

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Config
local GameTableConfig = require(game.ReplicatedStorage.Services.Configs.GameTableConfig)

-- Player State Utils
local PlayerStateService = require(script.Parent.Parent.PlayerStateService)

-- Game Services
local SuperRollService_Client = require(game.ReplicatedStorage.Services.PlayerServices.SpecialRoll.SuperRollService_Client)

-- UI References
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")
local PlayerStateGui = PlayerGui:WaitForChild("PlayerStateGui")

-- Specific UI References
local WaitingStateFrame = PlayerStateGui:WaitForChild("WaitingStateFrame")
local InviteButton = WaitingStateFrame:WaitForChild("TopHalf"):WaitForChild("InviteButton")
local LuckButton = WaitingStateFrame:WaitForChild("TopHalf"):WaitForChild("LuckButton")
local LuckButton_NameTextLabel = LuckButton:WaitForChild("Name")
local LuckCountDownTextLabel = LuckButton:WaitForChild("LuckCountDownTextLabel")
local JackpotButton = WaitingStateFrame:WaitForChild("TopHalf"):WaitForChild("JackpotButton")
local JackpotCountDownTextLabel = JackpotButton:WaitForChild("JackpotCountDownTextLabel")
local LeaveButton = WaitingStateFrame:WaitForChild("LeaveButton")

-- Constants
local COUNT_DOWN_CONNECTION_KEY = "LoopingPrizes_CountDown_Connection"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
State.StateEnum = PlayerStateEnum.LOOPING_PRIZES

function State.OnInitialize(PlayerStateManager)

	-- Initialize Count Down Connection
	PlayerStateManager[COUNT_DOWN_CONNECTION_KEY] = nil
end

function State.OnEnter(PlayerStateManager)

	-- UI
	WaitingStateFrame.Visible = true
	InviteButton.Visible = false
	LuckButton.Visible = true
	LuckCountDownTextLabel.Visible = true
	JackpotButton.Visible = SuperRollService_Client.BoughtSuperRollBefore(LocalPlayer)
	JackpotCountDownTextLabel.Visible = true
	LeaveButton.Visible = false

	-- Camera
	local camera = workspace.CurrentCamera
	camera.CameraType = Enum.CameraType.Scriptable
	Utils.TweenCameraToModel(PlayerStateManager.CurrentGameTableModel, GameTableConfig.CAMERA_OFFSET, GameTableConfig.CAMERA_TILT_DEGREES, GameTableConfig.CAMERA_LOCK_ANIMATION_DURATION)

	-- Count Down Connection
	local onUpdate = function(remainingTime)
		local displayTime = math.ceil(remainingTime)
		local passedTime = GameTableConfig.LOOPING_PRIZES_ANIMATION_TIME - remainingTime
		if passedTime >= GameTableConfig.LOOPING_PRIZES_SPECIAL_ROLL_AVAILABLE_TIME then

			-- Hide Special Roll buttons
			LuckButton.Visible = false
			JackpotButton.Visible = false
		else

			-- Show Special Roll buttons
			LuckButton.Visible = true
			JackpotButton.Visible = SuperRollService_Client.BoughtSuperRollBefore(LocalPlayer)


			local opponentUsedSuperRoll = false

			-- Local Player is Player1
			if LocalPlayer.UserId == PlayerStateManager:GetPlayer1_UserId() then
				opponentUsedSuperRoll = PlayerStateManager:GetPlayer2_AppliedSuperRoll()

				-- Local Player is Player2
			elseif LocalPlayer.UserId == PlayerStateManager:GetPlayer2_UserId() then
				opponentUsedSuperRoll = PlayerStateManager:GetPlayer1_AppliedSuperRoll()
			end

			-- Update Super Roll Button Text		
			if opponentUsedSuperRoll then
				LuckButton_NameTextLabel.Text = "2x Super Roll"
			else
				LuckButton_NameTextLabel.Text = "Super Roll"
			end

			-- Button Count Downs
			local rawCountdown = math.ceil(GameTableConfig.LOOPING_PRIZES_SPECIAL_ROLL_AVAILABLE_TIME - passedTime)
			local confirmDisplayTime = math.max(rawCountdown, 0)
			LuckCountDownTextLabel.Text = tostring(confirmDisplayTime) .. "s"
			JackpotCountDownTextLabel.Text = tostring(confirmDisplayTime) .. "s"
		end

	end
	PlayerStateService.StartCountDown(PlayerStateManager, COUNT_DOWN_CONNECTION_KEY, GameTableConfig.LOOPING_PRIZES_ANIMATION_TIME, onUpdate)
end

function State.OnExit(PlayerStateManager)

	-- UI
	WaitingStateFrame.Visible = false
	InviteButton.Visible = true
	LuckButton.Visible = true
	LuckButton_NameTextLabel.Text = "Super Roll"
	LuckCountDownTextLabel.Visible = false
	JackpotButton.Visible = true
	JackpotCountDownTextLabel.Visible = false
	LeaveButton.Visible = true

	-- Camera
	PlayerStateService.ExitCameraLock()

	-- Disconnect Count Down Connection
	PlayerStateManager:Disconnect(COUNT_DOWN_CONNECTION_KEY)
end
--------------------------------------------------------------------------------------------------------------


return State
