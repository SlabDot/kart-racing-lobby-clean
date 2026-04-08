local moneyrain = require(game.ServerScriptService.MoneyRain)
local MessagingService = game:GetService("MessagingService")

return function (_, timee)
	
	MessagingService:PublishAsync("GlobalCommand", {
		command = "luckyroll1",
		length  = timee
	})
	

	return "Everyone rewarded"
end