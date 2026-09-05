--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartConfigs/Skate
--[[@description:
	Skateboard: a SPECIAL kart, not a numbered one. Admin-only (KartShopConfig.SpecialKarts). Not
	really a kart at all -- the driver STANDS on a board, which is why it carries its own geometry
	dials: measured off the deck the camera frames at ground level and the wall probe can't climb a
	kerb, because the RIDER is the silhouette, not the board.

	Was a Kart1 skin (Kart1_Skate) until it earned its own id; its Play and geometry blocks moved
	here verbatim. Its DriverAnims pack is the only one carrying drift/jump/pull-away clips and its
	own SeatFix, since the shared sit pose would bury the skater in the deck.
]]

local base = require(script.Parent.Default)

local cfg = table.clone(base)
cfg.Id = "Skate"
cfg.Name = "Skateboard"
cfg.Description = "Seriously? You brought a skateboard to a car race?"
cfg.Icon = "🛹" -- emoji fallback for wherever Image isn't used
-- Verified an Image asset (AssetTypeId 1, "skateboard"), not a Decal — a Decal id renders blank here.
cfg.Image = "rbxassetid://125158082063213"
cfg.Rarity = "Admin"

-- Voice: wheels on pavement, not an engine. Names resolve from the SoundLibrary (see
-- AbilityAssetManager/SoundManifest). `false` rather than unset on the idle: a parked board is
-- SILENT, where leaving it unset would fall back to the shared car idle.
cfg.Sounds = {
	EngineIdle = false,
	EngineDrive = "Skate EngineDrive",
	EngineReverse = "Skate EngineReverse",
	BoostPop = "Skate BoostPop",
}

-- A board turns on the rider leaning, not on a steering rack, so it gets more authority than the
-- ATV it used to sit on -- especially at speed and in the air, where the hop and double jump leave
-- you committed far more often than on a kart.
cfg.LowSpeedYawRate = 1.95 -- 1.65
cfg.HighSpeedYawRate = 1.55 -- 1.2; the big one — it no longer washes out in fast corners
cfg.YawRateRampSpeed = 20 -- 14; keeps the wide low-speed authority up to a higher speed
cfg.SteerCurveExp = 0.72 -- 0.85; < 1 bows toward the low-speed rate, so mids bite harder
cfg.AirYawRateMultiplier = 0.7 -- 0.4; you are airborne a lot on this thing
cfg.BrakeAccel = 145 -- 120; stopping is control too

-- The board measures 0.54 half-height and its wall probe 0.45, which framed the camera at deck
-- level and left it unable to climb anything at all.
cfg.CameraHalfHeight = 4.5
-- An ANGLE, not a height, and the arm it works over is PER-KART: the aim point drops
-- LOOK_DOWN_OFFSET + this + speedNorm * SPEED_LOOK_DOWN over `lookAhead`, which is
-- KartHalfLength + 4.7 * sizeMul -- only 7.3 studs on a board against a normal kart's ~11. The same
-- number is therefore a much steeper angle here than on the roster. Tuned to 16 degrees at rest.
cfg.CameraLookDown = 1.58
cfg.CameraDistBonus = 5
cfg.CameraHeightBonus = 3
cfg.CameraYTauScale = 0.3
-- The touchdown dip is a fixed drop per landing: weight on a kart that lands occasionally, a twitch
-- on something that ollies every few seconds.
cfg.CameraLandDipScale = 0.2
cfg.HitboxHeight = 6
cfg.WheelSpinScale = 0.35

return cfg
