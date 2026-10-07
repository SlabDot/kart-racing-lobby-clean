--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartConfigs/ShoppingKart
--[[@description:
	Shopping cart: a SPECIAL kart, not a numbered one. Admin-only (KartShopConfig.SpecialKarts),
	handed out the same way the Skateboard is.

	Handles like the Skate and is quicker than anything else on the grid. Same reasoning as the
	board: it steers by being thrown around rather than through a steering rack, so it gets the
	board's yaw authority, its camera rig and its Space hop -- and then more top end and more punch
	off the line, because a trolley with nobody in it is the lightest thing here.
]]

local base = require(script.Parent.Default)

local cfg = table.clone(base)
cfg.Id = "ShoppingKart"
cfg.Name = "Shopping Cart"
cfg.Description = "Someone left the trolley bay unlocked."
cfg.Icon = "🛒" -- emoji fallback for wherever Image isn't used
-- Verified an Image asset (AssetTypeId 1), not a Decal — a Decal id renders blank here.
cfg.Image = "rbxassetid://115060127083791"
cfg.Rarity = "Admin"

-- Silent parked, like the Skate: `false` says this kart HAS no idle layer, where unset would fall
-- back to the shared car idle.
cfg.Sounds = {
	EngineIdle = false,
	EngineDrive = "ShoppingKart EngineDrive",
	EngineReverse = "ShoppingKart EngineReverse",
	BoostPop = "ShoppingKart BoostPop",
}

-- THE FAST PART. Everything below this is the Skate's; these three are what make it the quickest
-- thing on the grid, and they are the only numbers to touch when it needs reining in.
-- The whole numbered roster sits on Default's 138 -- the karts differ by handling and mass, not top
-- end -- so this is 14% clear of every one of them, the Super Car included. Admin-only, so it is not
-- in anybody's race.
cfg.BaseTopSpeed = 158
cfg.BaseAccel = 31 -- 23: nothing to haul, so it is away before anyone else has moved
cfg.Mass = 0.5 -- 1.0: and it loses every single contact it has, which is the trade

-- The Skate's steering, for the Skate's reason: this turns by being thrown at a corner, not by a
-- steering rack, so it keeps its authority where a kart washes out. Verbatim from KartConfigs/Skate
-- -- if one of these is retuned there, retune it here.
cfg.LowSpeedYawRate = 1.95 -- 1.65
cfg.HighSpeedYawRate = 1.55 -- 1.2: the big one -- it no longer washes out in fast corners
cfg.YawRateRampSpeed = 20 -- 14: keeps the wide low-speed authority up to a higher speed
cfg.SteerCurveExp = 0.72 -- 0.85; < 1 bows toward the low-speed rate, so mids bite harder
cfg.AirYawRateMultiplier = 0.7 -- 0.4: you are airborne a lot on this thing
cfg.BrakeAccel = 145 -- 120: stopping is control too, and it is carrying more speed into everything
cfg.RollingFriction = 34 -- 45: casters coast

-- Camera: the Skate's rig. It measures half a kart in every axis (2.04 half-width against ~4.3), so
-- the size reframe pulls the lens in close enough to lose the road, and the Space hop
-- (KartController/Views/Own/SkateHop) means it leaves the ground often enough that the shared vertical follow
-- lags behind it in Y.
cfg.CameraHalfHeight = 4.5
-- An ANGLE, not a height, over a PER-KART arm (see Skate). This is the shortest arm on the grid --
-- lookAhead 6.4 studs -- so it takes the smallest number of any kart to reach the same angle.
-- Tuned to 16 degrees at rest, matching the Skate.
cfg.CameraLookDown = 1.34
cfg.CameraDistBonus = 5
cfg.CameraHeightBonus = 3
cfg.CameraYTauScale = 0.3
cfg.CameraLandDipScale = 0.2
-- Wall probe height, which is what caps Wallcast's step-climb band. On a 0.42-stud caster a kerb lip
-- is otherwise a wall.
cfg.HitboxHeight = 6
-- That caster rolls at three times a tyre's rate and strobes at the honest one.
cfg.WheelSpinScale = 0.4

return cfg
