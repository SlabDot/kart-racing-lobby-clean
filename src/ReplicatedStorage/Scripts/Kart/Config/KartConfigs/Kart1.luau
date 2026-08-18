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
cfg.Description = "Even though it's made entirely out of plastic, it still works!"
cfg.Icon = "🚗"
cfg.Image = "rbxassetid://103934466971197"
cfg.Rarity = "Rare"

cfg.Sounds = {
	EngineIdle = "Kart1 EngineIdle", -- low-RPM 2-cylinder / ATV idle
	EngineDrive = "Kart1 EngineDrive", -- aggressive off-road, dirt-bike influence
	EngineReverse = "Kart1 EngineReverse", -- reverse beep + rough idle
	BoostPop = "Kart1 BoostPop", -- short exhaust backfire + turbo whoosh
}
return cfg
