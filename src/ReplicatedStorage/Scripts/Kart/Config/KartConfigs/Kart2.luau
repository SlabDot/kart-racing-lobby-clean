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
cfg.Name = "Kart 2"
cfg.Description = "Kart 2."
cfg.Icon = "⛳"
cfg.Rarity = "Common"
return cfg
