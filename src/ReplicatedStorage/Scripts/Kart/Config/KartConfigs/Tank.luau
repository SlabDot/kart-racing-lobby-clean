--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartConfigs/Tank
--[[@description:
	Tank: a SPECIAL kart, not a numbered one. Admin-only (KartShopConfig.SpecialKarts), six road
	wheels, a 360-traverse turret and a cannon on F (TankCannonService). Heavy without being slow --
	top speed is left at the Truck's, and all the weight is in inertia and in what happens when it
	touches somebody.

	Was a Kart7 skin (Kart7_Tank) until it earned its own id; its Play block moved here verbatim.
]]

local base = require(script.Parent.Default)

local cfg = table.clone(base)
cfg.Id = "Tank"
cfg.Name = "Tank"
cfg.Description = "Six wheels, a live turret, and a gun that actually fires."
cfg.Icon = "🪖" -- emoji fallback for wherever Image isn't used
-- Verified an Image asset (AssetTypeId 1, "tankimage"), not a Decal — a Decal id renders blank here.
cfg.Image = "rbxassetid://135088310151824"
cfg.Rarity = "Admin"

cfg.Sounds = {
	EngineIdle = "Tank EngineIdle",
	EngineDrive = "Tank EngineDrive",
	EngineReverse = "Tank EngineReverse",
	BoostPop = "Tank BoostPop",
}

-- Top speed deliberately inherits Default's 138: heavy should mean effort to get moving and effort
-- to stop, not a punishment to drive.
--
-- Mass is the big one and most of "hits other karts harder" on its own -- KartContact scales the
-- knock impulse, the separation share and the impulse cap by it. Against a stock 1.0 kart the tank
-- absorbs 24% of a shunt and shoves back with 3.2x the impulse.
cfg.Mass = 3.2
cfg.BaseAccel = 19 -- 26: slower to wind up
cfg.BrakeAccel = 78 -- 120: does not stop on a coin
cfg.RollingFriction = 34 -- 45: coasts further once it is rolling
cfg.LowSpeedYawRate = 1.15 -- 1.65
cfg.HighSpeedYawRate = 0.85 -- 1.2: lazy, wide turn-in
cfg.AirYawRateMultiplier = 0.22 -- 0.4: barely steers in the air
cfg.RampLaunchVelocityScale = 0.7 -- 1.0: ramps throw it less far
-- Hostile ability durations and slow factors are scaled by (1 - Toughness) at Runtime.applyEffect.
cfg.Toughness = 0.5

return cfg
