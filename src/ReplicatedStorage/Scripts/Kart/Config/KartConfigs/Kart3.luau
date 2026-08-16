--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartConfigs/Kart3
--[[@description:
	Kart3 descriptor. Inherits Default's balanced tuning (table.clone) and overrides
	identity only -- dial per-kart stats here as the roster is balanced. Id matches the
	KartTemplates model name "Kart3" and the DriverAnimations pack "Kart3".
]]

local base = require(script.Parent.Default)

local cfg = table.clone(base)
cfg.Id = "Kart3"
cfg.Name = "Golf Kart"
cfg.Description = "A clean golf kart with a wide roof, open sides, and a sporty look made for the track."
cfg.Icon = "⛳"
cfg.Image = "rbxassetid://91524551660199"
cfg.Rarity = "Epic"

-- Voice: heavy diesel van. Falls back to the shared engine until authored.
cfg.Sounds = {
	EngineIdle = "Kart3 EngineIdle", -- heavy diesel van idle
	EngineDrive = "Kart3 EngineDrive", -- diesel accel + transmission shifts
	EngineReverse = "Kart3 EngineReverse", -- reverse beeper + diesel
	-- AmbientLoop = "Kart3 SirenLoop", -- optional siren; uncomment once authored
	BoostPop = "Kart3 BoostPop", -- compressed-air burst + subtle turbo spool
}
return cfg
