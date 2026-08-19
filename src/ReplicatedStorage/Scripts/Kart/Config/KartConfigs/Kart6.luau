--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartConfigs/Kart6
--[[@description:
	Kart6 descriptor. Inherits Default's balanced tuning (table.clone) and overrides
	identity only -- dial per-kart stats here as the roster is balanced. Id matches the
	KartTemplates model name "Kart6" and the DriverAnimations pack "Kart6".
]]

local base = require(script.Parent.Default)

local cfg = table.clone(base)
cfg.Id = "Kart6"
cfg.Name = "Super Car"
cfg.Description = "It's called a SUPER car because it's super cool. And super fast."
cfg.Icon = "🚘"
cfg.Image = "rbxassetid://90336881955794"
cfg.Rarity = "Legendary"

-- Voice: high-strung Formula race car. Falls back to the shared engine until authored.
cfg.Sounds = {
	EngineIdle = "Kart6 EngineIdle", -- high-strung Formula idle
	EngineDrive = "Kart6 EngineDrive", -- very high-RPM Formula race engine
	EngineReverse = "Kart6 EngineReverse", -- Formula engine in reverse
	BoostPop = "Kart6 BoostPop", -- rapid ignition cut + race exhaust pop
}
return cfg
