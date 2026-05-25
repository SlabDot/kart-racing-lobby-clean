--!strict

--@title: GamepassAwards
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Per gamepass award function. Called once per player the first
	time the service confirms they own the pass (on purchase, on
	gift receipt, or on join time SyncAll). The awarded flag is
	persisted in profile.Data.OwnedGamepasses[name].awarded, so this
	function never runs twice for the same player unless that flag
	is reset.

	Keyed by the name from GamepassList. For gifts, the
	player argument is the recipient, not the gifter.
]]

local ServerScriptService = game:GetService("ServerScriptService")

local DataService = require(ServerScriptService.Services.DataService)

return {

	-- VIP = function(player: Player)
	-- end,
	
	["VIP"] = function(player: Player)
		print(`{player.Name} is now VIP!`)
		
		DataService:Increment(player, "Coins", 250)
	end,
} :: { [string]: (player: Player) -> () }
