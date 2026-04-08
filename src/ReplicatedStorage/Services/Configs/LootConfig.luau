--------------------------------------------------------------------------------------------------------------
-- Enum
local Enum = require(game.ReplicatedStorage.Services.Enums)
local LootTickSoundEnum = Enum.LootTickSoundEnum

-- Configs
local RarityConfig = require(game.ReplicatedStorage.Services.Configs.RarityConfig)
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local LootConfig = {
	[250] = { 
		Rarity = RarityConfig.Common,
		TickSoundEnum = LootTickSoundEnum.CASH,
	},
	[500] = { 
		Rarity = RarityConfig.Common,
		TickSoundEnum = LootTickSoundEnum.CASH,
	},
	[1_000] = { 
		Rarity = RarityConfig.Common,
		TickSoundEnum = LootTickSoundEnum.CASH,
	},
	[2_500] = { 
		Rarity = RarityConfig.Uncommon,
		TickSoundEnum = LootTickSoundEnum.CASH,
	},
	[5_000] = { 
		Rarity = RarityConfig.Uncommon,
		TickSoundEnum = LootTickSoundEnum.CASH,
	},
	[10_000] = { 
		Rarity = RarityConfig.Uncommon,
		TickSoundEnum = LootTickSoundEnum.CASH,
	},
	[25_000] = { 
		Rarity = RarityConfig.Uncommon,
		TickSoundEnum = LootTickSoundEnum.CASH,
	},

	[100_000] = { 
		Rarity = RarityConfig.Rare,
		TickSoundEnum = LootTickSoundEnum.GOLD,
	},
	[150_000] = { 
		Rarity = RarityConfig.Rare,
		TickSoundEnum = LootTickSoundEnum.GOLD,
	},
	[200_000] = { 
		Rarity = RarityConfig.Epic,
		TickSoundEnum = LootTickSoundEnum.GOLD,
	},
	[250_000] = { 
		Rarity = RarityConfig.Legendary,
		TickSoundEnum = LootTickSoundEnum.GOLD,
	},

	[1_000_000] = { 
		Rarity = RarityConfig.Mythic,
		TickSoundEnum = LootTickSoundEnum.DIAMOND,
	},
	[2_500_000] = { 
		Rarity = RarityConfig.Cosmic,
		TickSoundEnum = LootTickSoundEnum.DIAMOND,
	},
	[5_000_000] = { 
		Rarity = RarityConfig.Secret,
		TickSoundEnum = LootTickSoundEnum.DIAMOND,
	},
	[10_000_000] = { 
		Rarity = RarityConfig.Divine,
		TickSoundEnum = LootTickSoundEnum.DIAMOND,
	},
	[25_000_000] = { 
		Rarity = RarityConfig.Godly,
		TickSoundEnum = LootTickSoundEnum.FIVE_MILLION_DIAMOND,
	},
}

return LootConfig
