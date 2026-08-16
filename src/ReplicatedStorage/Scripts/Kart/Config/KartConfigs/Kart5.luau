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
cfg.Description = "The default kart everyone starts with. Simple, classic, and ready to go."
cfg.Icon = "🚙"
cfg.Image = "rbxassetid://119398753148470"
cfg.Rarity = "Rare"

-- Voice: exotic Lamborghini. Falls back to the shared engine until authored.
-- Borrowing Kart1's voice until Kart5 gets one worth keeping. Only EngineDrive actually differed
-- (rbxassetid://104100891614495 — the harsh one); idle, reverse and boost were already the same
-- assets under both names. The "Kart5 *" set is untouched in SoundLibrary/Karts/Kart5 and its
-- SoundManifest rows, so putting those names back here is the whole undo.
-- The Kart5_HotShot skin is unaffected — a skin's own Sounds win (SKIN_SOUNDS_BY_MODEL).
cfg.Sounds = {
	EngineIdle = "Kart1 EngineIdle",
	EngineDrive = "Kart1 EngineDrive",
	EngineReverse = "Kart1 EngineReverse",
	BoostPop = "Kart1 BoostPop",
}
return cfg
