--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartConfigs/Kart2
--[[@description:
	Kart2 descriptor. Inherits Default's balanced tuning (table.clone) and overrides
	identity only -- dial per-kart stats here as the roster is balanced. Id matches the
	KartTemplates model name "Kart2" and the DriverAnimations pack "Kart2".
]]

local base = require(script.Parent.Default)

local cfg = table.clone(base)
cfg.Id = "Kart2"
cfg.Name = "ATV"
cfg.Description = "While this is technically an off-road vehicle, please still drive it on the track!"
cfg.Icon = "🏍️"
cfg.Image = "rbxassetid://89517168151386"
cfg.Rarity = "Epic"

-- Voice: anti-gravity hovercraft — electric/sci-fi, no combustion. AmbientLoop is the
-- always-on levitation hum. Falls back to the shared engine until authored.
cfg.Sounds = {
	EngineIdle = "Kart2 HoverIdle", -- soft anti-gravity hum
	EngineDrive = "Kart2 HoverDrive", -- rising electric turbine + energy whine
	EngineReverse = "Kart2 HoverReverse", -- descending electric hum + reverse beeps
	AmbientLoop = "Kart2 HoverLoop", -- continuous magnetic levitation hum
	BoostPop = "Kart2 BoostPop", -- energy burst + plasma discharge + sci-fi whoosh
}
return cfg
