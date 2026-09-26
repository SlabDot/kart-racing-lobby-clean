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

KartHealthConfig.MaxHP = 130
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
-- Server -> the attacking player only: (kind "hit" | "roll" | "wreck", damage dealt). RaceBannerController pops it.
KartHealthConfig.HitFeedbackRemote = "KartHitFeedback"
KartHealthConfig.HitFeedbackGapSeconds = 0.4

KartHealthConfig.SmokeBelow = 78
KartHealthConfig.FireBelow = 46
KartHealthConfig.CrippledBelow = 20

-- Pack racing (Round/Catchup), measured against the MIDDLE of the field: a little behind gets nothing, only a
-- dropped kart is pulled up, slowly; the front is eased back so it reads as the kart, not as a brake.
KartHealthConfig.PackMaxBonus = 35
KartHealthConfig.PackTailBonus = 10
KartHealthConfig.PackMaxPenalty = 18
KartHealthConfig.PackDeadzoneLaps = 0.008
KartHealthConfig.PackFullGapLaps = 0.06
KartHealthConfig.PackPenaltySlew = 3

-- One hit = HitFloorDamage + HitDamage x (closing / HitRefSpeed)^HitClosingExponent x (hitter speed / HitRefSpeed)^HitSpeedExponent.
-- Closing alone read race-pace bumps as ~0 (a 160 kart into a 140 one closes at 20); the hitter's speed carries them.
KartHealthConfig.HitFloorDamage = 10
KartHealthConfig.HitDamage = 45
KartHealthConfig.HitRefSpeed = 160
KartHealthConfig.HitClosingExponent = 0.8
KartHealthConfig.HitSpeedExponent = 2.5
-- The kart that drove into the other takes this share of the damage. 0: the attacker wins the hit --
-- paying for your own ram made hitting someone a loss (docs/kart-collision.md).
KartHealthConfig.HitterShare = 0
-- A human-driven kart (OwnerUserId >= 0) takes this share of every hit; bots take it all.
KartHealthConfig.PlayerDamageTaken = 1
-- Sideways shove on the victim's flank, landed by its own sim (Effects.shove), x side-on and drive-in share.
KartHealthConfig.KnockStudsPerClosing = 0.1
KartHealthConfig.KnockMaxStuds = 6
KartHealthConfig.KnockMinStuds = 0.3
KartHealthConfig.KnockSeconds = 0.25
KartHealthConfig.HitterKnockShare = 0
-- THE PAYOFF for landing a damaging hit: a short top-speed surge on the attacker (Effects.boost), well
-- under Registry's ABILITY_BOOST_MAX so it never trips the pose budget.
KartHealthConfig.RamBoostMagnitude = 15
KartHealthConfig.RamBoostSeconds = 1.2
-- Server-time stamp on a hit kart until which it is ghosted (KartGhostService `bumped`): two karts left
-- overlapping after a hit is what jittered and stuck them together.
KartHealthConfig.BumpGhostAttr = "BumpGhostUntil"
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

-- Driving into a wall: CrashDamage x ((into - Min) / (Full - Min))^CrashExponent, `into` being the speed INTO the face.
KartHealthConfig.CrashMinSpeed = 70
KartHealthConfig.CrashFullSpeed = 230
KartHealthConfig.CrashDamage = 70
KartHealthConfig.CrashExponent = 1.3
KartHealthConfig.CrashCooldown = 0.6
-- Speed lost straight into the wall at or past this wrecks the kart outright, whatever its HP.
KartHealthConfig.CrashWreckSpeed = 150
-- Explosive barrels: BarrelDamage at the centre, falling to BarrelEdgeShare of it at the blast edge.
KartHealthConfig.BarrelDamage = 45
KartHealthConfig.BarrelEdgeShare = 0.33
-- Rocket ability blast. The rocket only exists on clients, so the victim reports its own hit and the server owns the amount.
KartHealthConfig.RocketDamage = 45
KartHealthConfig.RocketHitRemote = "RocketBlastHit"
KartHealthConfig.RocketHitsPerSecond = 4

-- Wreck to respawn. The own camera holds from the blast to the end of WreckAutoDriveSeconds: keep that under
-- KartCamera's 5s STALE_HOLD, or it evicts the wreck camera mid-shot.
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

-- 0 HP: the kart cartwheels on down its own road on fire (WreckTumble), then blows apart where it stops.
KartHealthConfig.WreckBlastSeconds = 1.6
-- Forward speed it tumbles at, never under WreckMinSpeed so a crawling kart still visibly goes, easing to Keep.
KartHealthConfig.WreckMinSpeed = 120
KartHealthConfig.WreckKeepSpeed = 0.9
-- The wreck is thrown on at this x its speed, so it visibly flies ahead down the road.
KartHealthConfig.WreckLaunchScale = 1.15
KartHealthConfig.WreckSpeedAttr = "WreckSpeed"
-- A wreck this soon after a kart hit it is that kart's on the action feed (a shove into a wall counts).
KartHealthConfig.WreckCreditSeconds = 3
KartHealthConfig.DropInSeconds = 0.45
-- Server stamps the road CFrame it will respawn the wreck at when it blows; a delivery kart drives in onto it.
KartHealthConfig.WreckRespawnAttr = "WreckRespawn"
KartHealthConfig.WreckDeliveryStuds = 110
-- The thrown rider leaps back in over this long, peaking this high, landing as the delivery kart arrives.
KartHealthConfig.WreckJumpSeconds = 0.55
KartHealthConfig.WreckJumpApex = 10
-- After the hand-back the driver's own client steers down the road with the throttle held (InputGather.autopilot).
KartHealthConfig.WreckAutoDriveSeconds = 1.5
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
KartHealthConfig.ExplosiveRollBelow = 33
-- Impact rolls: closing the attacker drove in with, RollImpactRear (rear ram) to RollImpactSide (T-bone) at RollRefSpeed,
-- scaled by sqrt(RollRefSpeed / attacker speed): faster arrivals need a little less, never so little nitro rolls everyone.
KartHealthConfig.RollImpactSide = 70
KartHealthConfig.RollImpactRear = 90
KartHealthConfig.RollRefSpeed = 160
KartHealthConfig.RollMinAttackerSpeed = 120
-- A roll tumbles the real kart where it is: its sim keeps driving it (dazed), so it never teleports.
-- Share of its speed the kart still has when the roll ends; the ceiling eases down to it across `seconds`.
KartHealthConfig.RollKeepSpeed = 0.75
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
	{ name = "Tumble", seconds = 1.7, axis = "roll", turns = 2, hops = 3, hop = 5, bounce = 0.5 },
	{ name = "Cartwheel", seconds = 1.75, axis = "flip", turns = 2, hops = 3, hop = 6, bounce = 0.5 },
	{ name = "Pinball", seconds = 1.6, axis = "tumble", turns = 2, hops = 4, hop = 5, bounce = 0.6 },
	{ name = "Helicopter", seconds = 1.75, axis = "flat", turns = 3, hops = 2, hop = 7, bounce = 0.45 },
	{ name = "Pancake", seconds = 1.7, axis = "roll", turns = 1, hops = 2, hop = 3.5, bounce = 0.4 },
	{ name = "Inferno", seconds = 1.75, axis = "tumble", turns = 2, hops = 3, hop = 9, bounce = 0.5, explosive = true },
} :: { RollVariant }

-- Outlasts WreckBlastSeconds a touch, so the kart is already hidden when the tumble sets it upright.
KartHealthConfig.WreckTumble = { name = "Wreck", seconds = 1.75, axis = "flip", turns = 3, hops = 2, hop = 11,
	bounce = 0.45, explosive = true } :: RollVariant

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

function KartHealthConfig.damageTaken(kart: Instance, amount: number): number
	local owner = kart:GetAttribute("OwnerUserId")
	return if typeof(owner) == "number" and owner >= 0 then amount * KartHealthConfig.PlayerDamageTaken else amount
end

function KartHealthConfig.crashDamage(into: number): number
	local t = (into - KartHealthConfig.CrashMinSpeed) / (KartHealthConfig.CrashFullSpeed - KartHealthConfig.CrashMinSpeed)
	if t <= 0 then
		return 0
	end
	return KartHealthConfig.CrashDamage * math.min(t, 1) ^ KartHealthConfig.CrashExponent
end

local KNOCK_ATTRS ={ KartHealthConfig.HitAttr, KartHealthConfig.RollEndsAttr, KartHealthConfig.NoContactAttr }

-- From the wreck until the post-respawn auto-drive ends: both cast gates refuse, so no press is predicted into it.
function KartHealthConfig.wreckCastBlocked(kart: Instance, serverNow: number): boolean
	local wreckedAt = kart:GetAttribute(KartHealthConfig.WreckedAttr)
	if typeof(wreckedAt) ~= "number" then
		return false
	end
	local respawnedAt = kart:GetAttribute(KartHealthConfig.RespawnedAttr)
	if typeof(respawnedAt) ~= "number" or respawnedAt < wreckedAt then
		return true
	end
	return serverNow < respawnedAt + KartHealthConfig.WreckAutoDriveSeconds
end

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
