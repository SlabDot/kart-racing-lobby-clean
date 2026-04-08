local State = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Player = game:GetService("Players")
local LocalPlayer = Player.LocalPlayer

-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local PlayerStateEnum = Enums.PlayerStateEnum

-- Config
local GameTableConfig = require(game.ReplicatedStorage.Services.Configs.GameTableConfig)

-- Player State Utils
local PlayerStateService = require(script.Parent.Parent.PlayerStateService)

-- Game Services
local SuperRollService_Client = require(game.ReplicatedStorage.Services.PlayerServices.SpecialRoll.SuperRollService_Client)

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- UI References
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")
local PlayerStateGui = PlayerGui:WaitForChild("PlayerStateGui")

-- Specific UI References
local WaitingStateFrame = PlayerStateGui:WaitForChild("WaitingStateFrame")
local InviteButton = WaitingStateFrame:WaitForChild("TopHalf"):WaitForChild("InviteButton")
local LuckButton = WaitingStateFrame:WaitForChild("TopHalf"):WaitForChild("LuckButton")
local JackpotButton = WaitingStateFrame:WaitForChild("TopHalf"):WaitForChild("JackpotButton")
local LeaveButton = WaitingStateFrame:WaitForChild("LeaveButton")

-- Constants
local COUNT_DOWN_CONNECTION_KEY = "Beginning_CountDown_Connection"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
State.StateEnum = PlayerStateEnum.BEGINNING

function State.OnInitialize(PlayerStateManager)
	
	-- Initialize Count Down Connection
	PlayerStateManager[COUNT_DOWN_CONNECTION_KEY] = nil
end

function State.OnEnter(PlayerStateManager)
	
	-- UI
	WaitingStateFrame.Visible = true
	InviteButton.Visible = false
	LuckButton.Visible = true
	JackpotButton.Visible = SuperRollService_Client.BoughtSuperRollBefore(LocalPlayer)
	LeaveButton.Visible = false
	
	-- Count Down Connection
	local lastTickDisplayTime = GameTableConfig.BEGINNING_WAIT_TIME + 1
	local onUpdate = function(remainingTime)
		-- Play clock tick every new second
		local displayTime = math.ceil(remainingTime)
		if lastTickDisplayTime ~= displayTime then
			UISounds.PlaySound_ClockTick()
			lastTickDisplayTime = displayTime
		end
	end
	PlayerStateService.StartCountDown(PlayerStateManager, COUNT_DOWN_CONNECTION_KEY, GameTableConfig.BEGINNING_WAIT_TIME, onUpdate)
end

function State.OnExit(PlayerStateManager)
	
	-- UI
	WaitingStateFrame.Visible = false
	InviteButton.Visible = true
	LuckButton.Visible = true
	JackpotButton.Visible = true
	LeaveButton.Visible = true

	-- Disconnect Count Down Connection
	PlayerStateManager:Disconnect(COUNT_DOWN_CONNECTION_KEY)
end
--------------------------------------------------------------------------------------------------------------


return State
