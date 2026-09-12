--!strict
--@title: ChatGateController
--[[@description:
	Takes the chat window and its input bar away while a TOUCH player is RACING, and puts them back
	exactly as they were the moment the round ends. A keyboard player keeps chat the whole way through:
	this is for a thumb that has to share the screen with the pedals. Zone-scoped as well (Transitions),
	so every route out of a race releases it.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TextChatService = game:GetService("TextChatService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Transitions = Import("Transitions")
local InputMode = Import("InputMode")
local Network = require(ReplicatedStorage.Scripts.Network)
local Enums = require(ReplicatedStorage.Scripts.Enums)

local ChatGateController = {}

-- RESTORED, not switched back on. Chat is already off for some accounts (policy, an under-13 player),
-- and handing one of those a working chat bar at the end of a race is worse than the mis-click this
-- prevents.
local wasEnabled: { [Instance]: boolean } = {}
local suppressed = false
local racing = false

local function configs(): (Instance?, Instance?)
	return TextChatService:FindFirstChildOfClass("ChatWindowConfiguration"),
		TextChatService:FindFirstChildOfClass("ChatInputBarConfiguration")
end

local function setSuppressed(on: boolean)
	if on == suppressed then
		return
	end
	local window, input = configs()
	if not (window and input) then
		return
	end
	suppressed = on
	for _, cfg in { window :: any, input :: any } do
		if on then
			wasEnabled[cfg] = cfg.Enabled
			cfg.Enabled = false
		elseif wasEnabled[cfg] ~= nil then
			cfg.Enabled = wasEnabled[cfg]
			wasEnabled[cfg] = nil
		end
	end
end

-- isTouchDevice, never isTouch: this asks what they are HOLDING, which cannot change mid-race. `isTouch`
-- follows the last input, so one keypress -- or driving from the keyboard in Studio's emulator -- would
-- hand the chat back over the track.
local function refresh()
	setSuppressed(racing and InputMode.isTouchDevice())
end

function ChatGateController:Init()
	-- Connected in Init, before Start's sync request, so a mid-race join's replayed phase is caught.
	-- Only Racing: the lobby, the picker, the vote and the 3-2-1 all still talk.
	Network.onClient("RoundPhase", function(payload)
		racing = type(payload) == "table" and payload.phase == Enums.Phase.Racing
		refresh()
	end)
end

function ChatGateController:Start()
	if TextChatService.ChatVersion ~= Enum.ChatVersion.TextChatService then
		return -- legacy chat draws none of these; there is nothing here to turn off
	end
	InputMode.bind(refresh) -- now, and again on any device swap mid-session
	pcall(function() Network:FireServer("RoundPhaseSyncRequest") end)

	-- Spectate is deliberately NOT here: a watcher has both hands free and talking is most of the point.
	Transitions.register("ChatGate", {
		zones = { Transitions.Zone.Match },
		enter = refresh,
		exit = function()
			racing = false
			refresh()
		end,
		audit = function()
			return if suppressed then "chat still hidden outside a race" else nil
		end,
	})
end

return ChatGateController
