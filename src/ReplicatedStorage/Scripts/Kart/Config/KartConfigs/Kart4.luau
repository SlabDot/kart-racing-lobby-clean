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
cfg.Name = "Kart 4"
cfg.Description = "Kart 4."
cfg.Icon = "🏁"
cfg.Rarity = "Rare"
return cfg
