--!strict

--@title: GamepassAwards
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Per-gamepass award, keyed by GamepassList name. Runs once per player the first time ownership is
	confirmed (purchase / gift / join-time SyncAll); the awarded flag in
	profile.Data.OwnedGamepasses[name] prevents re-runs. For gifts, player is the recipient.

	Derived from each ShopConfig.Gamepasses row's `grant`. A PERK -- something a pass keeps giving,
	rather than a one-off payout -- belongs in the gameplay code that reads
	MonetizationService:HasGamepass, not here.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local ShopConfig = require(Config.ShopConfig)
local AnalyticsConfig = require(Config.AnalyticsConfig)
local Grants = require(script.Parent.Grants)

local awards: { [string]: (player: Player) -> () } = {}

for _, pass in ShopConfig.Gamepasses do
	local grant = pass.grant
	if grant then
		awards[pass.name] = function(player: Player)
			Grants.apply(player, grant, pass.name, AnalyticsConfig.Transaction.GamepassAward)
		end
	end
end

return awards
