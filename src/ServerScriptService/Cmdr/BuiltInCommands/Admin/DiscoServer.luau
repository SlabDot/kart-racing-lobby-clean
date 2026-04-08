local moneyrain = require(game.ServerScriptService.MoneyRain)
local LuckyRollService  = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.LuckyRollService)
local MessagingService = game:GetService("MessagingService")



return function (_, timee)
	

	MessagingService:PublishAsync("GlobalCommand", {
		command = "disco",
		length  = timee
	})
	
	
	

	return "Everyone discked"
end

