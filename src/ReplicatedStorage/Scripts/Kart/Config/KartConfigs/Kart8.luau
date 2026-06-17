--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartConfigs/Kart8
--[[@description:
	Kart8 descriptor. Inherits Default's balanced tuning (table.clone) and overrides
	identity only -- dial per-kart stats here as the roster is balanced. Id matches the
	KartTemplates model name "Kart8" and the DriverAnimations pack "Kart8".
]]

local base = require(script.Parent.Default)

local cfg = table.clone(base)
cfg.Id = "Kart8"
cfg.Name = "Kart 8"
cfg.Description = "Kart 8."
cfg.Icon = "🦾"
cfg.Rarity = "Legendary"
return cfg
