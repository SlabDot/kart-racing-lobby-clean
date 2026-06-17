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
cfg.Name = "Kart 1"
cfg.Description = "Kart 1."
cfg.Icon = "🏎️"
cfg.Rarity = "Common"
return cfg
