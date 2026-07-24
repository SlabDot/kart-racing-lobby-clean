--@title: TrainingController
--[[@description: Client-side training HUD. While the server reports the player is in the
	training area (TrainingState), shows the key-hint bar ([M] Kart / [T] Ability / [L]
	Leave); pressing L fires TrainingLeave and M opens the garage. The on-screen
	exit button is the lobby toggle (TrainingButtonController), not this bar. ]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)

local InteractionController = require(script.Parent.Parent.InteractionController)
local MenuManager = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("MenuManager"))
local UI = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("UI"))

local TrainingController = {}

local player = Players.LocalPlayer
local inTraining = false
local gui: GuiObject? = nil -- SharedUI.TrainingHud frame

local LEAVE_KEY = Enum.KeyCode.L

-- Lobby chrome (hotbar/tasks/etc.) is hidden centrally by the UI module, keyed off the
-- InTraining attribute — see Controllers/UIController + Scripts/UI.

local function setInTraining(state: boolean)
	inTraining = state
	if gui then
		gui.Visible = state
	end
	InteractionController.setContext("trainKart", if state then "Switch Kart" else nil, "kart-switch")
end

function TrainingController:Init()
	-- M sends you to the garage rather than a training-only kart grid, so switching a kart is the same
	-- showroom (skins, stats, buying) everywhere. The server respawns the training kart on equip.
	InteractionController.registerPanel("kart-switch", function()
		MenuManager.open("Garage")
		-- open() raises a manual suppression that only a panel's own close clears, and the garage
		-- closes through MenuManager instead — so hand suppression over to it being an open "panel"
		-- group menu, or M never re-arms after the first visit.
		InteractionController.notifyClosed()
	end)

	-- Authored as a frame inside the SharedUI container (SharedUI.TrainingHud > Hint); resolved by name at
	-- any depth, and toggled via Visible per TrainingState.
	player:WaitForChild("PlayerGui")
	gui = UI.wait("TrainingHud", 10) :: GuiObject?
	if not gui then
		warn("[TrainingController] TrainingHud missing in SharedUI — training hint disabled")
	end
end

function TrainingController:Start()
	Network.OnClientEvent("TrainingState"):Connect(setInTraining)

	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed or not inTraining then
			return
		end
		if input.KeyCode == LEAVE_KEY then
			Network:FireServer("TrainingLeave")
		end
	end)
end

return TrainingController
