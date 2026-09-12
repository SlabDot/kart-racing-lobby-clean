--!strict
--@title: KartHealthConfig
--[[@description:
	Kart HP: collisions deal damage scaled by closing speed, a kart at 0 HP explodes and respawns near
	where it was, already moving, with a short immunity window. Every race except the tutorial.
]]

local KartHealthConfig = {}

-- Workspace attribute override: unset falls through to Enabled, set wins (flip it live in Studio).
KartHealthConfig.Attr = "KartHealth"
KartHealthConfig.Enabled = true

KartHealthConfig.MaxHP = 100
KartHealthConfig.HPAttr = "KartHP"
KartHealthConfig.WreckedAttr = "WreckedAt"

-- Closing speed in studs/s (the HUD shows the same number as km/h).
KartHealthConfig.MinClosing = 25
KartHealthConfig.FullClosing = 225
KartHealthConfig.CurveExponent = 1.8
-- The kart that drove into the other takes this share of the damage.
KartHealthConfig.HitterShare = 0.3
KartHealthConfig.PairCooldown = 0.6

KartHealthConfig.RegenDelay = 4
KartHealthConfig.RegenPerSecond = 4

KartHealthConfig.RespawnDelay = 1.5
KartHealthConfig.RespawnSpeed = 110
KartHealthConfig.ImmunitySeconds = 2.5

KartHealthConfig.WreckFlingOut = 30
KartHealthConfig.WreckFlingUp = 60
KartHealthConfig.WreckTumbleRate = 10

function KartHealthConfig.enabled(): boolean
	local attr = workspace:GetAttribute(KartHealthConfig.Attr)
	if typeof(attr) == "boolean" then
		return attr
	end
	return KartHealthConfig.Enabled
end

function KartHealthConfig.damageFor(closing: number): number
	local t = (closing - KartHealthConfig.MinClosing) / (KartHealthConfig.FullClosing - KartHealthConfig.MinClosing)
	if t <= 0 then
		return 0
	end
	return KartHealthConfig.MaxHP * math.min(t, 1) ^ KartHealthConfig.CurveExponent
end

return KartHealthConfig
