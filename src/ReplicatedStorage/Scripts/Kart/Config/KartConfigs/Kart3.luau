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
cfg.Name = "Kart 3"
cfg.Description = "Kart 3."
cfg.Icon = "🌀"
cfg.Rarity = "Rare"
return cfg
