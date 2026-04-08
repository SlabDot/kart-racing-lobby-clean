local MessagingService = game:GetService("MessagingService")
local LuckyRollService         = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.LuckyRollService)
local Players = game:GetService("Players")
local moneyrain = require(game.ServerScriptService.MoneyRain)

local EventSpinnerTicketService = require(game.ServerScriptService.Services.PlayerServices.Event.EventSpinnerTicketService)

MessagingService:SubscribeAsync("GlobalCommand", function(msg)
	local data = msg.Data
	

	local timee= data.length
	local txt  = data.txt
	local executor  = data.player

	if data.command == "disco" then
		local pinkSky = script.pinkSky:Clone()
		game.Debris:AddItem(pinkSky, timee)
		pinkSky.Parent = game.Lighting

		for _,p in pairs(game.Players:GetChildren()) do
			task.spawn(function()
				local c  = script.DiscoGUI:Clone()
				game.Debris:AddItem(c,math.round(timee))

				c.Parent = p.PlayerGui
			end)

		end
		
	elseif data.command == "luckyroll1" then
		for _,p in pairs(game.Players:GetChildren()) do
			task.spawn(function()
				LuckyRollService.IncrementLuckyRolls(p, 1)

				local c  = game.ServerScriptService.serverMessage:Clone()
				c.t.Text = "An admin gave everyone 1 free lucky roll!"
				game.Debris:AddItem(c,7)

				c.Parent = p.PlayerGui
			end)

		end
		
	elseif data.command == "announce" then
		for _,p in pairs(game.Players:GetChildren()) do
			task.spawn(function()
				local c  = game.ServerScriptService.serverMessage:Clone()
				game.Debris:AddItem(c,5)

				c.t.Text = "[ ADMIN ] " .. txt
				c.img.Image = Players:GetUserThumbnailAsync(Players:GetUserIdFromNameAsync(executor), Enum.ThumbnailType.HeadShot, Enum.ThumbnailSize.Size420x420)


				c.Parent = p.PlayerGui
			end)

		end
	elseif data.command == "moneyRain" then
		for _,p in pairs(game.Players:GetChildren()) do
			local c  = game.ServerScriptService.serverMessage:Clone()
			c.t.Text = "An admin started a money rain for "..timee.." seconds!"
			game.Debris:AddItem(c,7)

			c.Parent = p.PlayerGui
		end


		moneyrain.Rain(math.round(timee))
	
	elseif data.command == "x10Luck" then
		workspace.Configuration.x10Luck.Value = true


		for _,p in pairs(game.Players:GetChildren()) do
			task.spawn(function()
				local c  = game.ServerScriptService.serverMessage:Clone()
				c.t.Text = "An admin gave everyone 10x Luck for "..timee.." minutes!"
				game.Debris:AddItem(c,7)

				c.Parent = p.PlayerGui
			end)

		end



		task.wait(math.round(timee * 60))

		workspace.Configuration.x10Luck.Value = false	
		
	elseif data.command == "giveSpins" then
		local amount = data.amount
		for _,player in pairs(game.Players:GetPlayers()) do
			pcall(function()
				EventSpinnerTicketService.Increment_EventSpinnerTickets(player,10*amount)
				game.ReplicatedStorage.AnnouncementEvent:FireAllClients("You received "..amount.." Event Spins!")
			end)
		end
		
	elseif data.command == "starRush" then
		local duration = data.duration
		local stars = script.EventAssets.stars:Clone()
		stars.Parent = workspace

		local sky = script.EventAssets.Sky:Clone()
		sky.Parent = game.Lighting

		task.delay(duration,function()
			stars:Destroy()
			sky:Destroy()
		end)
		
		for _,p in pairs(game.Players:GetChildren()) do
			task.spawn(function()
				local c  = game.ServerScriptService.serverMessage:Clone()
				c.t.Text = "An admin started Star Rush Event for "..tostring(math.floor(duration/60)).." minutes!"
				game.Debris:AddItem(c,7)

				c.Parent = p.PlayerGui
			end)

		end
	end
end)