--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartConfigs/Kart7
--[[@description:
	Kart7 descriptor. Inherits Default's balanced tuning (table.clone) and overrides
	identity only -- dial per-kart stats here as the roster is balanced. Id matches the
	KartTemplates model name "Kart7" and the DriverAnimations pack "Kart7".
]]

local base = require(script.Parent.Default)

local cfg = table.clone(base)
cfg.Id = "Kart7"
cfg.Name = "Truck"
cfg.Description = "Heavy, stubborn, and very hard to move off a racing line."
cfg.Icon = "🚚"
cfg.Image = "rbxassetid://91519884357856"
cfg.Rarity = "Epic"
return cfg
