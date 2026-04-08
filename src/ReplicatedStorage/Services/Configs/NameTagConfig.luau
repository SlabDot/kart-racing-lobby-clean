--------------------------------------------------------------------------------------------------------------
-- Configs
local RarityConfig = require(game.ReplicatedStorage.Services.Configs.RarityConfig)
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local NameTagConfig = {
	{
		Name = "Common",
		Price = 100,
		LuckBoost = 0.75,
		Rarity = RarityConfig.Common,
	},

	{
		Name = "Uncommon",
		Price = 1_000,
		LuckBoost = 1.5,
		Rarity = RarityConfig.Uncommon,
	},

	{
		Name = "Rare",
		Price = 2_500,
		LuckBoost = 2.25,
		Rarity = RarityConfig.Rare,
	},

	{
		Name = "Epic",
		Price = 10_000,
		LuckBoost = 3,
		Rarity = RarityConfig.Epic,
		
		LuckyRolls = 1,
	},

	{
		Name = "Legendary",
		Price = 50_000,
		LuckBoost = 5,
		Rarity = RarityConfig.Legendary,
		
		SuperRolls = 1,
	},

	{
		Name = "Mythic",
		Price = 250_000,
		LuckBoost = 8,
		Rarity = RarityConfig.Mythic,
		
		LuckyRolls = 1,
		SuperRolls = 1,
	},

	{
		Name = "Cosmic",
		Price = 1_000_000,
		LuckBoost = 10,
		Rarity = RarityConfig.Cosmic,
		
		LuckyRolls = 2,
		SuperRolls = 1,
	},

	{
		Name = "Secret",
		Price = 10_000_000,
		LuckBoost = 25,
		Rarity = RarityConfig.Secret,
		
		SuperRolls = 2,
	},
	
	{
		Name = "Divine",
		Price = 50_000_000,
		LuckBoost = 50,
		Rarity = RarityConfig.Divine,
		
		GuaranteedJackpots = 1,
	},
	
	{
		Name = "Godly",
		Price = 250_000_000,
		LuckBoost = 100,
		Rarity = RarityConfig.Godly,

		GuaranteedJackpots = 1,
	},
	
	{
		Name = "Bubblegum",
		Price = 500_000_000,
		LuckBoost = 150,
		Rarity = RarityConfig.Bubblegum,

		GuaranteedJackpots = 2,
	},
}
--------------------------------------------------------------------------------------------------------------


return NameTagConfig