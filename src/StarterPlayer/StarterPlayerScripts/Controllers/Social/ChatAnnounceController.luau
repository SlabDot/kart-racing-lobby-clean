--!strict
--@title: ChatAnnounceController
--[[@description:
	Prints the server's economy news (unboxes, buys, gifts) into the chat window. The line arrives
	already composed, rich text and all, so the wording lives on the server where the grant happened
	and this only picks a channel.

	RBXGeneral is the channel every player is already in, and a system message carries no TextSource --
	which is also why ChatTagController's role-tag hook passes these through untouched. Lines that land
	before the channel exists are held rather than dropped: the first crate can be opened before chat
	has finished setting itself up.
]]

local TextChatService = game:GetService("TextChatService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Network = Import("Scripts/Network")
local SafeWait = Import("SafeWait")

local ChatAnnounceController = {}

local CHANNEL_TIMEOUT = 20
local PENDING_CAP = 20

local channel: TextChannel? = nil
local pending: { string } = {}

local function display(text: string)
	local target = channel
	if target then
		target:DisplaySystemMessage(text)
	elseif #pending < PENDING_CAP then
		table.insert(pending, text)
	end
end

function ChatAnnounceController:Init() end

function ChatAnnounceController:Start()
	if TextChatService.ChatVersion ~= Enum.ChatVersion.TextChatService then
		warn("[ChatAnnounce] legacy chat is active — economy lines need TextChatService")
		return
	end

	Network.OnClientEvent("ChatAnnounce"):Connect(function(text)
		if type(text) == "string" and text ~= "" then
			display(text)
		end
	end)

	-- Off the Start thread: the channels folder is replicated, and no controller's boot should sit
	-- behind it.
	task.spawn(function()
		local channels = SafeWait.child(TextChatService, "TextChannels", CHANNEL_TIMEOUT)
		local general = SafeWait.child(channels, "RBXGeneral", CHANNEL_TIMEOUT)
		if not (general and general:IsA("TextChannel")) then
			warn("[ChatAnnounce] no RBXGeneral channel; economy lines have nowhere to print")
			return
		end
		channel = general :: TextChannel
		for _, text in pending do
			(general :: TextChannel):DisplaySystemMessage(text)
		end
		table.clear(pending)
	end)
end

return ChatAnnounceController
