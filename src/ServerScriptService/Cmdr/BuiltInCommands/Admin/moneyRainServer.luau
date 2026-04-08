local moneyrain = require(game.ServerScriptService.MoneyRain)
local MessagingService = game:GetService("MessagingService")

return function (_, timee)
	

	MessagingService:PublishAsync("GlobalCommand", {
		command = "moneyRain",
		length  = timee
	})
	

	return "Rained"
end