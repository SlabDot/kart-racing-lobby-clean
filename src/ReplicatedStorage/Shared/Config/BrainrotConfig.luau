-- Single source of truth for brainrot tiers, incomes, and roll tables.
-- Shared between server (spawner/economy) and client (UI previews).

local BrainrotConfig = {}

BrainrotConfig.Incomes = {
	["Boneca Ambalabu"] = 450, ["Brr Brr Patapim"] = 475, ["Chimpanzini Bananini"] = 500,
	["Frigo Camelo"] = 520, ["Garamararam"] = 540, ["Lirili Larila"] = 550,
	["Madung"] = 575, ["Trippi Troppi Troppa Trippa"] = 590, ["Tung Tung Sahur"] = 600,
	["Balerina Capucina"] = 950, ["Burbaloni Loliloli"] = 1000, ["Cappuccino Assassino"] = 1050,
	["Mateo"] = 1100, ["Svinina Bombardino"] = 1150, ["Tatatata Sahur"] = 1200,
	["Bombardiro Crocodilo"] = 5000, ["Elefanto Cocofanto"] = 5200, ["Odin Din Din Dun"] = 5400,
	["Pot Hotspot"] = 5600, ["Tralalero Tralala"] = 5800, ["Trulimero Trulicina"] = 6000,
	["Bandito Bobrito"] = 25000, ["Bombombini Gusini"] = 26500, ["Cacto Hipopotamo"] = 28000,
	["Fluri Flura"] = 29500, ["Girafa Celestre"] = 31000, ["Orangutini Ananassini"] = 32500,
	["Orcalero Orcala"] = 34000, ["Rhino Toasterino"] = 35000,
	["Blueberrinni Octopusini"] = 825000,
	["Brr Bicus Dicus"] = 125000, ["Cavallo Virtuoso"] = 130000, ["Chef Crabracadabra"] = 135000,
	["Gangster Footera"] = 140000, ["Glorbo Fruttodrillo"] = 145000, ["Karkerkar Kurkur"] = 155000,
	["Pandaccini Bananini"] = 160000, ["Strawberrelli Flamingelli"] = 165000, ["Zibra Zubra Zibralini"] = 175000,
	["Chicleteira Bicicleteira"] = 3500000, ["Chicleteirina Bicicleteirina"] = 3600000, ["Espresso Signora"] = 3750000,
	["Pakrahmatmamat"] = 3900000, ["Pakrahmatmatina"] = 4000000, ["Swag Soda"] = 4150000,
	["Tigroligre Frutonni"] = 4300000, ["Torrtuginni Dragonfrutini"] = 4400000, ["Tralalita Tralala"] = 4500000,
	["Avocadini Antilopini"] = 18000000, ["Cachorrito Melonito"] = 18500000, ["Ganganzelli Trulala"] = 19000000,
	["Lionelo Cactuseli"] = 19500000, ["Salamino Pinguino"] = 20000000, ["Sigma Boy"] = 20500000,
	["Tirilikalika Tirilikalako"] = 21000000, ["Tric Trac Barabum"] = 22000000,
	["Alessio"] = 2000000000, ["Graipussi Medussi"] = 2100000000, ["Ketchuru And Musturu"] = 2200000000,
	["Ketupat Kepat"] = 2300000000, ["Noo My Examine"] = 2500000000,
	["Nuclearo Dinosauro"] = 2600000000, ["Quesadilla Crocodila"] = 2750000000,
	["Tik Tak Sahur"] = 2900000000, ["Yes My Examine"] = 3000000000,
	["67"] = 15000000000, ["Dragon Cannelloni"] = 15500000000, ["Esok Sekolah"] = 16000000000,
	["Illuminati"] = 16500000000, ["La Grande Combinasion"] = 17000000000, ["La Vacca Saturno Saturnita"] = 18000000000,
	["Strawberry Elephant"] = 19000000000, ["Tralaledon"] = 20000000000, ["Triplito Tralaleritos"] = 25000000000,
}

-- Stage → rarity prefix (strict tier locking; no cross-tier leakage)
BrainrotConfig.StageRarity = {
	[1] = "Common", [2] = "Rare", [3] = "Epic", [4] = "Legendary", [5] = "Mythic",
	[6] = "Exotic", [7] = "Celestial", [8] = "Eternal", [9] = "Meme", [10] = "Primordial",
}

-- Fallback income per rarity tier when a brainrot name isn't in Incomes
BrainrotConfig.FallbackIncome = {
	Common = 500, Rare = 1000, Epic = 5500, Legendary = 30000, Mythic = 150000,
	Exotic = 825000, Celestial = 4000000, Eternal = 20000000, Meme = 100000000,
	Primordial = 2500000000, Secret = 15000000000,
}

-- Mutation roll thresholds (cumulative percent on a 0-100 roll).
-- Ordered most-rare → most-common; first match wins.
BrainrotConfig.Mutations = {
	{ name = "Rainbow", threshold = 0.5,  multiplier = 5    },
	{ name = "Galaxy",  threshold = 1.5,  multiplier = 3    },
	{ name = "Magma",   threshold = 3.0,  multiplier = 2.5  },
	{ name = "Diamond", threshold = 5.5,  multiplier = 2    },
	{ name = "Gold",    threshold = 10.5, multiplier = 1.5  },
}

BrainrotConfig.LuckyBlockChance = 15   -- percent
BrainrotConfig.MemeJackpotChance = 10  -- meme lucky-block → Secret upgrade odds

-- Stage-tinted ice-shell color
BrainrotConfig.BiomeColors = {
	[1] = Color3.fromRGB(170, 220, 255),
	[2] = Color3.fromRGB(255, 120, 120),
	[3] = Color3.fromRGB(160, 32, 240),
	[4] = Color3.fromRGB(255, 215, 0),
	[5] = Color3.fromRGB(255, 20, 20),
	[6] = Color3.fromRGB(0, 20, 150),
	[7] = Color3.fromRGB(245, 245, 255),
	[8] = Color3.fromRGB(150, 180, 140),
	[9] = Color3.fromRGB(255, 110, 10),
	[10] = Color3.fromRGB(60, 60, 65),
}

-- Spawn / despawn tuning
BrainrotConfig.MinDespawnTime = 60
BrainrotConfig.MaxDespawnTime = 180
BrainrotConfig.RespawnTime = 10
BrainrotConfig.SpawnZoneSize = 160
BrainrotConfig.WorldScalePercent = 125
BrainrotConfig.StandScalePercent = 90
BrainrotConfig.IceShellScale = 1.15
BrainrotConfig.SecretIntervalSeconds = 480

-- Upgrade-level roll on world spawn
BrainrotConfig.LevelRoll = {
	{ chance = 70, min = 1, max = 2 },
	{ chance = 95, min = 3, max = 5 }, -- cumulative
	{ chance = 100, min = 6, max = 10 },
}

function BrainrotConfig.GetMutationMultiplier(sourceFolderName)
	if string.find(sourceFolderName, "Exclusive") then return 1 end
	for _, mut in ipairs(BrainrotConfig.Mutations) do
		if string.find(sourceFolderName, mut.name) then return mut.multiplier end
	end
	return 1
end

function BrainrotConfig.GetIncome(brainrotName, rarity)
	return BrainrotConfig.Incomes[brainrotName]
		or BrainrotConfig.FallbackIncome[rarity or "Common"]
		or 500
end

function BrainrotConfig.RollUpgradeLevel()
	local r = math.random(1, 100)
	for _, tier in ipairs(BrainrotConfig.LevelRoll) do
		if r <= tier.chance then return math.random(tier.min, tier.max) end
	end
	return 1
end

return BrainrotConfig
