local module = {}

--------------------------------------------------------------------------------------------------------------
-- Config
local ColorConfig = require(game.ReplicatedStorage.Services.Configs.ColorConfig)
local EventConfig = require(game.ReplicatedStorage.Services.Configs.EventConfig)

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- Bindable Events
local ServerMessage_BindableEvent = game.ReplicatedStorage.BindableEvents.ServerMessage.ServerMessage

-- References
local EventState = game.ReplicatedStorage.EventState
local JackpotEventFolder = game.ReplicatedStorage.Models.JackpotEvent

-- Sky References
local Lighting = game.Lighting
local EventSky = JackpotEventFolder.EventSky
local DefaultSky = EventSky.DefaultSky
local GoldSky = EventSky.GoldSky

-- Music Reference
local EventMusic = nil

-- VFX
local RainMoneyVFXPart_Template = JackpotEventFolder.RainMoneyVFXPart
local ActiveRainMoneyVFX = nil
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Helper Functions

local function IsEventActive()
	return EventState:GetAttribute(EventConfig.Attributes.IS_EVENT_ACTIVE)
end

local function ApplySky(skyTemplate: Sky)
	-- Remove existing sky
	local existingSky = Lighting:FindFirstChildOfClass("Sky")
	if existingSky then
		existingSky:Destroy()
	end

	-- Clone new sky
	local newSky = skyTemplate:Clone()
	newSky.Parent = Lighting
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function StartMoneyRain()
	if ActiveRainMoneyVFX then return end

	local vfx = RainMoneyVFXPart_Template:Clone()
	vfx.Parent = workspace
	ActiveRainMoneyVFX = vfx
end

local function StopMoneyRain()
	if ActiveRainMoneyVFX then
		ActiveRainMoneyVFX:Destroy()
		ActiveRainMoneyVFX = nil
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function OnEnter_Event()
	
	-- Sound
	UISounds.PlaySound_EnterJackpotEvent()
	
	-- Server Message
	ServerMessage_BindableEvent:Fire(ColorConfig.ColorText("Gamer Event Started", ColorConfig.JACKPOT_EVENT_COLOR3))
	
	-- Update Sky
	ApplySky(GoldSky)
	
	-- Start Event Music
	EventMusic = UISounds.PlayMusic_JackpotEventMusic()
	
	-- Start Rain Money VFX
	StartMoneyRain()
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function OnExit_Event()
	
	-- Sound
	UISounds.PlaySound_ExitJackpotEvent()
	
	-- Server Message
	ServerMessage_BindableEvent:Fire(ColorConfig.ColorText("Gamer Event Ended", ColorConfig.JACKPOT_EVENT_COLOR3))
	
	-- Update Sky
	ApplySky(DefaultSky)
	
	-- End Event Music
	if EventMusic then
		EventMusic:Destroy()
	end
	
	-- Stop Rain Money VFX
	StopMoneyRain()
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
function module.Initialize()	
	--OnEventActiveChanged()
end
--------------------------------------------------------------------------------------------------------------

return module
