--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartConfigs/Kart1
--[[@description:
	Kart1 descriptor. Inherits Default's balanced tuning (table.clone) and overrides
	identity only -- dial per-kart stats here as the roster is balanced. Id matches the
	KartTemplates model name "Kart1" and the DriverAnimations pack "Kart1".
]]

local base = require(script.Parent.Default)

local cfg = table.clone(base)
cfg.Id = "Kart1"
cfg.Name = "Toy Car"
cfg.Description = "Pocket-sized and nippy. Small enough to slip through a pile-up."
cfg.Icon = "🚗"
-- Rendered tile art. `Icon` stays as the emoji fallback for anywhere the image can't load; the UI
-- prefers this (GarageRefresh.kartTileImage), which is what stops a kart borrowing a SKIN's icon.
cfg.Image = "rbxassetid://103934466971197"
cfg.Rarity = "Rare"

-- Voice: off-road ATV / dirt bike. Names resolve from the SoundLibrary; each falls
-- back to the shared engine (see AbilityAssetManager/SoundManifest) until authored.
cfg.Sounds = {
	EngineIdle = "Kart1 EngineIdle", -- low-RPM 2-cylinder / ATV idle
	EngineDrive = "Kart1 EngineDrive", -- aggressive off-road, dirt-bike influence
	EngineReverse = "Kart1 EngineReverse", -- reverse beep + rough idle
	BoostPop = "Kart1 BoostPop", -- short exhaust backfire + turbo whoosh
}
return cfg
