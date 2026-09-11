--!strict
--@title: ChatGateController
--[[@description:
	Turns the chat window and its input bar off while the player is in a match, and puts them back
	exactly as they were on the way out. Zone-scoped (Transitions), so every route out of a race
	releases it.
]]

local TextChatService = game:GetService("TextChatService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Transitions = Import("Transitions")

local ChatGateController = {}

-- RESTORED, not switched back on. Chat is already off for some accounts (policy, an under-13 player),
-- and handing one of those a working chat bar at the end of a race is worse than the mis-click this
-- prevents.
local wasEnabled: { [Instance]: boolean } = {}
local suppressed = false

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

function ChatGateController:Init() end

function ChatGateController:Start()
	if TextChatService.ChatVersion ~= Enum.ChatVersion.TextChatService then
		return -- legacy chat draws none of these; there is nothing here to turn off
	end

	-- Spectate is deliberately NOT here: a watcher has both hands free and talking is most of the point.
	Transitions.register("ChatGate", {
		zones = { Transitions.Zone.Match },
		enter = function()
			setSuppressed(true)
		end,
		exit = function()
			setSuppressed(false)
		end,
		audit = function()
			return if suppressed then "chat still disabled outside a match" else nil
		end,
	})
end

return ChatGateController
