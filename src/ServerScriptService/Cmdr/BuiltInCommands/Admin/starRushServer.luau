
return function(context,duration)
	
	--local stars = script.EventAssets.stars:Clone()
	--stars.Parent = workspace
	
	--local sky = script.EventAssets.Sky:Clone()
	--sky.Parent = game.Lighting
	
	--task.delay(duration,function()
	--	stars:Destroy()
	--	sky:Destroy()
	--end)
	
	game:GetService("MessagingService"):PublishAsync("GlobalCommand", {
		command = "starRush",
		duration = duration*60,
	})
	
	return "Started event."
end