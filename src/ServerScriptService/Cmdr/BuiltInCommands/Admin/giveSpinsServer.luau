local EventSpinnerTicketService = require(game.ServerScriptService.Services.PlayerServices.Event.EventSpinnerTicketService)

return function(context,amount)

	local jobId = game.JobId
	game:GetService("MessagingService"):PublishAsync("GlobalCommand", {
		command = "giveSpins",
		amount = amount,
	})
	
	return "Successfully gave "..amount.." spins to all players"
end