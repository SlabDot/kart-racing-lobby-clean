--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartConfigs/Kart5
--[[@description:
	Kart5 descriptor. Inherits Default's balanced tuning (table.clone) and overrides
	identity only -- dial per-kart stats here as the roster is balanced. Id matches the
	KartTemplates model name "Kart5" and the DriverAnimations pack "Kart5".
]]

local base = require(script.Parent.Default)

local cfg = table.clone(base)
cfg.Id = "Kart5"
cfg.Name = "Octane"
cfg.Description = "Your first ride. Honest grip, no surprises."
cfg.Icon = "🚙"
cfg.Image = "rbxassetid://119398753148470"
cfg.Rarity = "Rare"

-- Voice: exotic Lamborghini. Falls back to the shared engine until authored.
cfg.Sounds = {
	EngineIdle = "Kart5 EngineIdle", -- exotic V10/V12 idle
	EngineDrive = "Kart5 EngineDrive", -- high-RPM Lamborghini scream
	EngineReverse = "Kart5 EngineReverse", -- quiet reverse gear + exotic engine
	BoostPop = "Kart5 BoostPop", -- sharp exhaust crackle + aggressive backfire
}
return cfg
