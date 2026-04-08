--[[
		Store gamepass names, productIds, and award functions
]]

local ChairCollectionService = require(game.ServerScriptService.Services.PlayerServices.Chair.ChairCollectionService)

local GamepassList = {}

-- Assign a gamepass name to its ID
GamepassList.Names = {
	VIP       = "1735908769",
	x2Cash    = "1735782821",
	x2Luck    = "1737909554",
	x2Wins    = "1736978662",
	AutoSpin  = "1752444862",
}

function GamepassList.GetGamepassId(name: string)
	return GamepassList.Names[name]
end

-- Award functions for gamepasses (called once when bought, and once per
-- rejoin via GamepassManager:UpdateOwnershipData until entry.awarded = true).
--
-- NOTE: x2Cash / x2Luck / x2Wins have no "award" action because their
-- multipliers are checked live at the point of use via
-- MarketplaceService:UserOwnsGamePassAsync (see SavedDataManager, CashService,
-- LuckService). We still need these entries so:
--   1. The "No awardFunction" warning goes away
--   2. UpdateOwnershipData refreshes their profile.owned flag on rejoin
GamepassList.Functions = {
	-- VIP -> grants a VIPChair
	["1735908769"] = function(player)
		ChairCollectionService.IncrementCollectionAmount(player, "VIPChair", 1)
	end,

	-- x2 Cash (live-checked; no one-time action)
	["1735782821"] = function(player)
		print("[Gamepass] x2Cash awarded to", player.Name)
	end,

	-- x2 Luck (live-checked; no one-time action)
	["1737909554"] = function(player)
		print("[Gamepass] x2Luck awarded to", player.Name)
	end,

	-- x2 Wins (live-checked; no one-time action)
	["1736978662"] = function(player)
		print("[Gamepass] x2Wins awarded to", player.Name)
	end,

	-- Auto Spin (sets an attribute the rest of the game reads)
	["1752444862"] = function(player)
		player:SetAttribute("CanUseAutoSpin", true)
		print("[Gamepass] AutoSpin awarded to", player.Name)
	end,
}

return GamepassList
