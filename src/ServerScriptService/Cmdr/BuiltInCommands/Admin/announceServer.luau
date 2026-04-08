local Players = game:GetService("Players")
local MessagingService = game:GetService("MessagingService")

return function (context, txto)
	
	MessagingService:PublishAsync("GlobalCommand", {
		command = "announce",
		length  = 2,
		txt = txto,
		player =  context.Executor.Name
		
	})
	
	

	return "Messaged"
end
