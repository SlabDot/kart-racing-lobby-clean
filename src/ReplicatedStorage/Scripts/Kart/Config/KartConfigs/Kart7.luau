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
cfg.Description = "A very big and heavy truck. Somehow you can race with it."
cfg.Icon = "🚚"
cfg.Image = "rbxassetid://91519884357856"
-- Epic despite being the dearest kart (6500 Volts). Deliberate: rarity here is the tier the roster
-- table assigns, not a band derived from price. It does mean the shelf weights and stocks the Truck
-- as an Epic (commoner, larger batches) — use KartStockConfig.WeightOverrides if that needs tuning
-- rather than re-tiering it, which would also recolour its garage card.
cfg.Rarity = "Epic"

-- Enclosed cab: the cockpit lens sits behind the Truck's own windscreen, so the reactive FOV
-- stack widened the cabin in and out of frame instead of selling speed. Pinned.
cfg.FirstPersonFov = 74

return cfg
