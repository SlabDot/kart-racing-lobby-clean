local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Config
local EventConfig = require(game.ReplicatedStorage.Services.Configs.EventConfig)

-- References
local EventState = game.ReplicatedStorage.EventState

-- Chair Services
local ChairCollectionService   = require(game.ServerScriptService.Services.PlayerServices.Chair.ChairCollectionService)
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS

local function IsEventActive()
	return EventState:GetAttribute(EventConfig.Attributes.IS_EVENT_ACTIVE)
end

local function Get_NumJackpots()	
	return EventState:GetAttribute(EventConfig.Attributes.NUM_JACKPOTS) or 0
end

local function Set_NumJackpots(newAmount)
	EventState:SetAttribute(EventConfig.Attributes.NUM_JACKPOTS, newAmount)
end

local function Increment_NumJackpots(incrementAmount)
	EventState:SetAttribute(EventConfig.Attributes.NUM_JACKPOTS, Get_NumJackpots() + incrementAmount)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function OnEnter_Event()
	Set_NumJackpots(0)

end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function OnExit_Event()
	
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function UpdateEventState()
	if IsEventActive() then
		OnEnter_Event()
	else
		OnExit_Event()
	end
end

local function OnEventActiveChanged()

	-- Initial On Event Enter
	if IsEventActive() then
		OnEnter_Event()
	end

	EventState:GetAttributeChangedSignal(EventConfig.Attributes.IS_EVENT_ACTIVE):Connect(function()
		UpdateEventState()
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Prize Chosen Bindable Event
local PrizeChosen_BindableEvent = game.ReplicatedStorage.BindableEvents.GameTable.PrizeChosen

local function Handle_PrizeChosen_BindableEvent()	
	PrizeChosen_BindableEvent.Event:Connect(function(GameTable)
		local ChosenPrize = GameTable.ChosenPrize
		
		-- Event is not active
		if not IsEventActive() then return end
		
		-- Not Jackpot
		if ChosenPrize ~= 25_000_000 and ChosenPrize ~= 10_000_000 then return end
		
		-- Increment Jackpot
		Increment_NumJackpots(1)
		
		-- If it hits the Server Jackpot Amount, give everyone the angel Chair
		local currentServerJackpots = Get_NumJackpots()
		if currentServerJackpots == EventConfig.SERVER_JACKPOT_MAX then
			
			local allPlayers = Players:GetPlayers()

			for _, currentPlayer in ipairs(allPlayers) do
				ChairCollectionService.IncrementCollectionAmount(currentPlayer, "Angels", 1)
			end
			
			local numberOfPlayers = #allPlayers
			
			game.ReplicatedStorage.RemoteEvents.ServerMessage.EventServerJackpotRewardMessage:FireAllClients(numberOfPlayers)
		end
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	
	-- Initialize Jackpot Amount
	Set_NumJackpots(0)
	
	-- Listen to Event Starting and Ending
	OnEventActiveChanged()
	
	-- Detect when a Jackpot is chosen
	Handle_PrizeChosen_BindableEvent()	
end
--------------------------------------------------------------------------------------------------------------

return module
