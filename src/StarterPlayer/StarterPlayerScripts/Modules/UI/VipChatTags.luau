local TextChatService = game:GetService("TextChatService")
local Players = game:GetService("Players")

local VipChatTags = {}

function VipChatTags.Init()
	TextChatService.OnIncomingMessage = function(message)
		local props = Instance.new("TextChatMessageProperties")
		if message.TextSource then
			local player = Players:GetPlayerByUserId(message.TextSource.UserId)
			if player and player:GetAttribute("IsVIP") then
				props.PrefixText = "<font color='#FFD700'><b>[👑 VIP]</b></font> " .. message.PrefixText
			end
		end
		return props
	end
end

function VipChatTags.Start() end

return VipChatTags
