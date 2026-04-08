
local MessagingService = game:GetService("MessagingService")

return function (_, timee)
	
	MessagingService:PublishAsync("GlobalCommand", {
		command = "x10Luck",
		length  = timee
	})

	return "x10 Luck ended"
end