--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartConfigs/Kart4
--[[@description:
	Kart4 descriptor. Inherits Default's balanced tuning (table.clone) and overrides
	identity only -- dial per-kart stats here as the roster is balanced. Id matches the
	KartTemplates model name "Kart4" and the DriverAnimations pack "Kart4".
]]

local base = require(script.Parent.Default)

local cfg = table.clone(base)
cfg.Id = "Kart4"
cfg.Name = "Formula Car"
cfg.Description = "A Formula-style kart with open wheels, a long body, and a design made for pure speed"
cfg.Icon = "🏎️"
cfg.Image = "rbxassetid://113333390587468"
cfg.Rarity = "Legendary"

-- Voice: big V8 truck. Falls back to the shared engine until authored.
cfg.Sounds = {
	EngineIdle = "Kart4 EngineIdle", -- deep V8 truck idle
	EngineDrive = "Kart4 EngineDrive", -- powerful V8 truck accel
	EngineReverse = "Kart4 EngineReverse", -- truck reverse beeper + V8 idle
	BoostPop = "Kart4 BoostPop", -- loud exhaust pop + supercharger/turbo whoosh
}
return cfg
