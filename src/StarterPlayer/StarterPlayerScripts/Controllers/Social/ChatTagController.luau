--!strict
--@title: ChatTagController
--[[@description:
	Prefixes staff chat lines with their role tag. TextChatService.OnIncomingMessage is a
	client-side render hook, so this only decorates what the local player sees — the rank itself
	comes from the sender's replicated `Role` attribute (RoleService owns it), never from the
	message text.
]]

local Players = game:GetService("Players")
local TextChatService = game:GetService("TextChatService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local RoleConfig = Import("Config/RoleConfig")

local ChatTagController = {}

local function senderOf(message: TextChatMessage): Player?
	local source = message.TextSource
	if not source then return nil end
	return Players:GetPlayerByUserId(source.UserId)
end

function ChatTagController:Init() end

function ChatTagController:Start()
	if TextChatService.ChatVersion ~= Enum.ChatVersion.TextChatService then
		warn("[ChatTagController] legacy chat is active — role tags need TextChatService")
		return
	end

	TextChatService.OnIncomingMessage = function(message: TextChatMessage)
		local player = senderOf(message)
		if not player then return nil end
		local role = player:GetAttribute("Role")
		local prefix = RoleConfig.chatPrefix(if type(role) == "string" then role else nil)
		if not prefix then return nil end

		local props = Instance.new("TextChatMessageProperties")
		-- PrefixText already carries the name (and any Roblox decoration); we only lead it.
		props.PrefixText = prefix .. " " .. message.PrefixText
		return props
	end
end

return ChatTagController
