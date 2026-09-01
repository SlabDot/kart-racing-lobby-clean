--!strict
--@title: ChatTagController
--[[@description:
	Prefixes a chat line with the sender's tags: their staff role AND their world-rank tag
	(BoardStat / BoardPlace, LeaderboardService), in that order. BOTH, unlike the overhead plate,
	which has one authored slot to spend — a rank earned on a board is not something a staff role
	should cost you.

	OnIncomingMessage is a client-side render hook, so this only decorates what the local player sees;
	every tag comes from the sender's replicated attributes, never from the message text.
]]

local Players = game:GetService("Players")
local TextChatService = game:GetService("TextChatService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local RoleConfig = Import("Config/RoleConfig")
local LeaderboardConfig = Import("Config/LeaderboardConfig")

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
		local stat = player:GetAttribute("BoardStat")
		local tags: { string } = {}
		local rolePrefix = RoleConfig.chatPrefix(if type(role) == "string" then role else nil)
		if rolePrefix then
			table.insert(tags, rolePrefix)
		end
		local boardPrefix = LeaderboardConfig.chatPrefix(
			if type(stat) == "string" then stat else nil, tonumber(player:GetAttribute("BoardPlace")))
		if boardPrefix then
			table.insert(tags, boardPrefix)
		end
		if #tags == 0 then return nil end

		local props = Instance.new("TextChatMessageProperties")
		-- PrefixText already carries the name (and any Roblox decoration); we only lead it.
		props.PrefixText = table.concat(tags, " ") .. " " .. message.PrefixText
		return props
	end
end

return ChatTagController
