--!strict
--@title: KartHealthConfig
--[[@description:
	Kart HP: collisions deal damage scaled by closing speed, a kart at 0 HP explodes and respawns near
	where it was, already moving, with a short immunity window. Every race, the tutorial and training (InTutorial / InTraining).
]]

local KartHealthConfig = {}

-- Workspace attribute override: unset falls through to Enabled, set wins (flip it live in Studio).
KartHealthConfig.Attr = "KartHealth"
KartHealthConfig.Enabled = true

-- Workspace test switch (/kh anywhere): HP also counts in the lobby.
KartHealthConfig.AnywhereAttr = "KartHealthAnywhere"
KartHealthConfig.InTutorial = true
KartHealthConfig.InTraining = true

KartHealthConfig.MaxHP = 100
KartHealthConfig.HPAttr = "KartHP"
-- On every kart HP currently counts for; Catchup and the HP bar read it.
KartHealthConfig.ActiveAttr = "KartHealthOn"
KartHealthConfig.WreckedAttr = "WreckedAt"
KartHealthConfig.RespawnedAttr = "RespawnedAt"
-- Server-clock window a kart is hidden (wreck, physical roll); every contact path skips it. Read by name.
KartHealthConfig.NoContactAttr = "NoContactUntil"
KartHealthConfig.HitAttr = "HitAt"
KartHealthConfig.HitDirAttr = "HitDir"
KartHealthConfig.HitAmountAttr = "HitAmount"

KartHealthConfig.SmokeBelow = 60
KartHealthConfig.FireBelow = 35
KartHealthConfig.CrippledBelow = 15

-- Pack racing (Round/Catchup), measured against the MIDDLE of the field: a little behind gets nothing, only a
-- dropped kart is pulled up, slowly; the front is eased back so it reads as the kart, not as a brake.
KartHealthConfig.PackMaxBonus = 35
KartHealthConfig.PackTailBonus = 10
KartHealthConfig.PackMaxPenalty = 18
KartHealthConfig.PackDeadzoneLaps = 0.013
KartHealthConfig.PackFullGapLaps = 0.06
KartHealthConfig.PackPenaltySlew = 3

-- One hit = HitFloorDamage + HitDamage x (closing / HitRefSpeed)^HitClosingExponent x (hitter speed / HitRefSpeed)^HitSpeedExponent.
-- Closing alone read race-pace bumps as ~0 (a 160 kart into a 140 one closes at 20); the hitter's speed carries them.
KartHealthConfig.HitFloorDamage = 10
KartHealthConfig.HitDamage = 45
KartHealthConfig.HitRefSpeed = 160
KartHealthConfig.HitClosingExponent = 0.8
KartHealthConfig.HitSpeedExponent = 2.5
-- The kart that drove into the other takes this share of the damage.
KartHealthConfig.HitterShare = 0.3
-- Sideways shove on the victim's flank, landed by its own sim (Effects.shove), x side-on and drive-in share.
KartHealthConfig.KnockStudsPerClosing = 0.1
KartHealthConfig.KnockMaxStuds = 6
KartHealthConfig.KnockMinStuds = 0.3
KartHealthConfig.KnockSeconds = 0.25
KartHealthConfig.HitterKnockShare = 0.35
-- The same pair touching again this soon drops the floor: rubbing along a kart is one hit, not ten.
KartHealthConfig.RehitFloorSeconds = 1.5
-- Stuck/off-road rescues ignore a kart this long past its last hit or roll, so a knock never ends in a teleport.
KartHealthConfig.KnockedGraceSeconds = 2.5
-- One hit per contact: a pair re-arms only after staying PairReleaseMargin studs clear for PairReleaseSeconds.
KartHealthConfig.PairReleaseSeconds = 0.3
KartHealthConfig.PairReleaseMargin = 1.5
-- How far out a closing pair is watched, so the hit is judged on the approach speed, not the push after.
KartHealthConfig.PairApproachStuds = 6

KartHealthConfig.RegenDelay = 7
KartHealthConfig.RegenPerSecond = 1.5

-- Wreck to respawn. The whole beat (+ DropInSeconds + the camera hand-back) must stay under KartCamera's
-- 5s STALE_HOLD, or it evicts the wreck camera mid-flight.
KartHealthConfig.RespawnDelay = 3
KartHealthConfig.RespawnSpeed = 110
-- A wreck ON the road respawns where it happened, this far back down the racing line so it never buys a place.
KartHealthConfig.WreckRespawnBackStuds = 10
-- Further off the line (flat) or below it than these counts as off the road: the rescue anchor takes over.
KartHealthConfig.WreckRespawnRoadStuds = 35
KartHealthConfig.WreckRespawnDropStuds = 20
-- Side offset from the line it keeps, and the gap to another kart before it steps over a lane.
KartHealthConfig.WreckRespawnLateralMax = 12
KartHealthConfig.WreckRespawnClearStuds = 7
KartHealthConfig.ImmunitySeconds = 3
-- Immunity after a roll hands back; every immune kart wears a faint Shield bubble (KartDamageController).
KartHealthConfig.RollShieldSeconds = 4
KartHealthConfig.ShieldBubbleTransparency = 0.82

KartHealthConfig.WreckFlingOut = 30
KartHealthConfig.WreckFlingUp = 60
KartHealthConfig.WreckTumbleRate = 10
KartHealthConfig.DropInSeconds = 0.9
-- The client's wreck show (KartWreckController): rider launch, flailing, and the kart bursting apart.
KartHealthConfig.WreckEjectUp = 95
KartHealthConfig.WreckEjectOut = 30
KartHealthConfig.WreckEjectSpin = 14
KartHealthConfig.WreckBounce = 0.6
KartHealthConfig.WreckFlailImpulse = 40
KartHealthConfig.WreckFlailInterval = 0.18
KartHealthConfig.WreckHatPop = 45
KartHealthConfig.WreckDropArc = 8
KartHealthConfig.WreckDebrisMax = 14
KartHealthConfig.WreckDebrisSpeed = 55
KartHealthConfig.WreckDebrisLife = 4.5

-- Side shoves tip the shoved kart onto two wheels (KartTiltController); TiltMinClosing is also where damage starts.
KartHealthConfig.TiltAttr = "TiltAt"
KartHealthConfig.TiltDirAttr = "TiltDir"
KartHealthConfig.TiltAmountAttr = "TiltAmount"
KartHealthConfig.TiltMinClosing = 5
KartHealthConfig.TiltFullClosing = 50
KartHealthConfig.TiltMinAmount = 0.15

-- One hit at least this big rolls the victim for real (KartRollController); a real hit picks a random variant.
KartHealthConfig.RollDamage = 65
-- A roll that leaves the kart alive under this HP is the explosive Inferno variant instead of a random one.
KartHealthConfig.ExplosiveRollBelow = 25
-- Impact rolls: closing the attacker drove in with, RollImpactRear (rear ram) to RollImpactSide (T-bone) at RollRefSpeed,
-- scaled by sqrt(RollRefSpeed / attacker speed): faster arrivals need a little less, never so little nitro rolls everyone.
KartHealthConfig.RollImpactSide = 70
KartHealthConfig.RollImpactRear = 90
KartHealthConfig.RollRefSpeed = 160
KartHealthConfig.RollMinAttackerSpeed = 120
-- A roll tumbles the real kart where it is: its sim keeps driving it (dazed), so it never teleports.
-- Share of its speed the kart still has when the roll ends; the ceiling eases down to it across `seconds`.
KartHealthConfig.RollKeepSpeed = 0.6
KartHealthConfig.RollAttr = "RollAt"
-- Server time the roll hands control back; KartGhostService keeps the kart untouchable just past it.
KartHealthConfig.RollEndsAttr = "RollEndsAt"
KartHealthConfig.RollVariantAttr = "RollVariant"
-- Speed it rolled at and the side it tips toward (+1 = its right): every viewer derives the same tumble.
KartHealthConfig.RollSpeedAttr = "RollSpeed"
KartHealthConfig.RollSideAttr = "RollSide"
-- A roll at this speed turns `turns` times; slower or faster scales that, never under one full turn.
KartHealthConfig.RollTurnSpeed = 140

export type RollVariant = {
	name: string,
	-- The whole downtime; the tumble eases in and settles back upright inside it.
	seconds: number,
	-- "roll" barrels over sideways, "flip" end over end, "flat" spins like a top, "tumble" all three.
	axis: string,
	-- Full turns at RollTurnSpeed.
	turns: number,
	-- Hops while it turns; `hop` is the first one's height in studs, each after is `bounce` x the one before.
	hops: number,
	hop: number,
	bounce: number,
	-- Never picked at random: only a kart left under ExplosiveRollBelow, or /kh roll with its number.
	explosive: boolean?,
}

KartHealthConfig.RollVariants = {
	{ name = "Tumble", seconds = 2.5, axis = "roll", turns = 2, hops = 3, hop = 5, bounce = 0.5 },
	{ name = "Cartwheel", seconds = 2.6, axis = "flip", turns = 2, hops = 3, hop = 6, bounce = 0.5 },
	{ name = "Pinball", seconds = 2.4, axis = "tumble", turns = 2, hops = 4, hop = 5, bounce = 0.6 },
	{ name = "Helicopter", seconds = 2.6, axis = "flat", turns = 3, hops = 2, hop = 7, bounce = 0.45 },
	{ name = "Pancake", seconds = 2.5, axis = "roll", turns = 1, hops = 2, hop = 3.5, bounce = 0.4 },
	{ name = "Inferno", seconds = 2.6, axis = "tumble", turns = 2, hops = 3, hop = 9, bounce = 0.5, explosive = true },
} :: { RollVariant }

KartHealthConfig.ExplosiveRollVariant = 0
local randomPool: { number } = {}
for i, variant in KartHealthConfig.RollVariants do
	if variant.explosive then
		KartHealthConfig.ExplosiveRollVariant = i
	else
		table.insert(randomPool, i)
	end
end

function KartHealthConfig.enabled(): boolean
	local attr = workspace:GetAttribute(KartHealthConfig.Attr)
	if typeof(attr) == "boolean" then
		return attr
	end
	return KartHealthConfig.Enabled
end

-- `share`: how side-on the hit is to the victim x how much of the closing the other kart drove in (0..1).
function KartHealthConfig.knockStuds(closing: number, share: number): number
	return math.min(closing * KartHealthConfig.KnockStudsPerClosing, KartHealthConfig.KnockMaxStuds) * math.clamp(share, 0, 1)
end

-- Any contact that tips a kart (closing >= TiltMinClosing) takes at least the floor: a hit you can see always hurts.
function KartHealthConfig.damageFor(closing: number, hitterSpeed: number): number
	if closing < KartHealthConfig.TiltMinClosing then
		return 0
	end
	local ref = KartHealthConfig.HitRefSpeed
	local close = math.min(closing / ref, 1.5) ^ KartHealthConfig.HitClosingExponent
	local speed = math.clamp(hitterSpeed / ref, 0, 1.5) ^ KartHealthConfig.HitSpeedExponent
	return math.min(KartHealthConfig.MaxHP, KartHealthConfig.HitFloorDamage + KartHealthConfig.HitDamage * close * speed)
end

local KNOCK_ATTRS = { KartHealthConfig.HitAttr, KartHealthConfig.RollEndsAttr, KartHealthConfig.NoContactAttr }

function KartHealthConfig.recentlyKnocked(kart: Instance, serverNow: number): boolean
	local grace = KartHealthConfig.KnockedGraceSeconds
	for _, attr in KNOCK_ATTRS do
		local at = kart:GetAttribute(attr)
		if typeof(at) == "number" and serverNow < at + grace then
			return true
		end
	end
	return false
end

-- sideShare: 0 for a hit along the victim's heading, 1 for square on its flank. The server decides; clients predict.
function KartHealthConfig.rollsOnImpact(attackerSpeed: number, drove: number, sideShare: number): boolean
	if attackerSpeed < KartHealthConfig.RollMinAttackerSpeed or drove <= 0 then
		return false
	end
	local rear = KartHealthConfig.RollImpactRear
	local needed = (rear + (KartHealthConfig.RollImpactSide - rear) * sideShare) * math.sqrt(KartHealthConfig.RollRefSpeed / attackerSpeed)
	return drove >= needed
end

-- Shared so the attacker's prediction turns the kart exactly as the server's stamp will.
function KartHealthConfig.rollTurns(variant: RollVariant, speed: number): number
	return math.max(1, math.floor(variant.turns * math.clamp(speed / KartHealthConfig.RollTurnSpeed, 0.5, 1.5) + 0.5))
end

-- +1 when `away` pushes toward the kart's right (forward is -X, so right is (-forward.Z, 0, forward.X)).
function KartHealthConfig.rollSide(yaw: number, away: Vector3): number
	return if away.X * -math.sin(yaw) + away.Z * -math.cos(yaw) >= 0 then 1 else -1
end

function KartHealthConfig.randomRollVariant(rng: Random): number
	return randomPool[rng:NextInteger(1, #randomPool)]
end

function KartHealthConfig.rollVariant(index: any): RollVariant
	local variants = KartHealthConfig.RollVariants
	local i = if typeof(index) == "number" then math.clamp(math.floor(index), 1, #variants) else 1
	return variants[i]
end

return KartHealthConfig
