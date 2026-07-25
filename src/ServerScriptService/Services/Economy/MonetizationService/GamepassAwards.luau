--!strict

--@title: GamepassAwards
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Per-gamepass award function, keyed by GamepassList name. Runs once per
	player the first time ownership is confirmed (purchase / gift / join-time
	SyncAll); the awarded flag in profile.Data.OwnedGamepasses[name] prevents
	re-runs. For gifts, player is the recipient, not the gifter.
]]

local ServerScriptService = game:GetService("ServerScriptService")

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local Analytics = Import("Analytics")
local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)

return {
	["VIP"] = function(player: Player)
		print(`{player.Name} is now VIP!`)

		DataService:Increment(player, "Coins", 250)
		Analytics.earnedVolts(player, 250, AnalyticsConfig.Transaction.GamepassAward, "VIP")
	end,
} :: { [string]: (player: Player) -> () }
