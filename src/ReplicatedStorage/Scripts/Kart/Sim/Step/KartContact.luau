--!strict
--!native
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartContact
--[[@description:
	Kart-vs-kart contact, one model. Overlap relaxes away over KartContactRelaxTau, only the CLOSING normal
	velocity is removed (tangential untouched, so sliding along someone costs nothing), a kart that steers in
	shoves the other sideways, and each touch is an EPISODE whose hit fires once. The battering ram still
	flings. Each client resolves only itself, off the same masses, so the pair agrees without talking.
]]

local CollectionService = game:GetService("CollectionService")
local KartConfigs = require(script.Parent.Parent.Parent.Config.KartConfigs)
local MathUtil = require(script.Parent.Parent.Parent.Util.MathUtil)
local HitLog = require(script.Parent.Parent.Parent.Util.HitLog)
local Wallcast = require(script.Parent.Parent.Wall.Wallcast)
local WallClassify = require(script.Parent.Parent.Wall.WallClassify)
local forwardFromYaw = MathUtil.forwardFromYaw
local KART_PROBE_TAG = WallClassify.KART_PROBE_TAG

-- Hit by a battering ram: flung along the normal and briefly stunned. v2 (Kart_WallV2) scales the fling
-- with the rammer's closing speed.
local RAM_KNOCKBACK = 95
local RAM_SEPARATION = 1.2
local RAM_VICTIM_STUN = 14
local RAM_KNOCKBACK_PER_CLOSING = 1.4
local RAM_KNOCKBACK_MIN = 35
local RAM_KNOCKBACK_MAX = 110
local RAM_VICTIM_STUN_V2 = 3
-- A ram taken from behind points its fling down the road; this caps the free speed one may pay.
local RAM_MAX_SPEED_GAIN = 15
-- One fling per window, not a train of them while the rammer sits on us.
local RAM_REFRACTORY = 1.2
-- A held lean with no closing left still scrapes, by how deep the hulls sit in each other.
local RUB_PER_STUD = 0.5

local KartContact = {}

-- Adds (dvx, dvz) to the motion vector. Unless `redirect`, a change that would swing the motion past 90deg
-- off its heading stops the kart instead: the throttle branch would read it as reversing and brake anyway.
local function addVelocity(state: any, dvx: number, dvz: number, redirect: boolean, gainCap: number?)
	local v = state.velocity
	local fwd = forwardFromYaw(state.velDirAngle)
	local vx = fwd.X * v + dvx
	local vz = fwd.Z * v + dvz
	local speed = math.sqrt(vx * vx + vz * vz)
	if speed < 1e-3 or (not redirect and (vx * fwd.X + vz * fwd.Z) * (if v < 0 then -1 else 1) < 0) then
		state.velocity = 0
		return
	end
	if gainCap then
		speed = math.min(speed, math.abs(v) + gainCap)
	end
	if v < 0 and not redirect then
		state.velDirAngle = math.atan2(-vz, vx)
		state.velocity = -speed
	else
		state.velDirAngle = math.atan2(vz, -vx)
		state.velocity = speed
	end
end

-- Resolve every kart contact this tick. Mutates state; returns (newX, newZ) after the swept separation.
function KartContact.resolve(
	state: any,
	newX: number,
	newZ: number,
	prevVelDirAngle: number,
	preTickVel: number,
	prevYaw: number,
	halfL: number,
	halfW: number,
	stats: any,
	world: any,
	surface: any,
	overlapParams: OverlapParams,
	rcParams: RaycastParams?,
	driveNormal: Vector3?
): (number, number)
	local getKartContact = world.getKartContact
	if not getKartContact then
		-- A bot with contact switched off still owes a hit's shove, swept like any other push.
		local carry = state.shoveCarry
		if carry and rcParams then
			state.shoveCarry = nil
			local solved = Wallcast.moveAndSlide(
				Vector3.new(newX, state.position.Y, newZ), state.yaw, carry, stats, rcParams, driveNormal)
			return solved.X, solved.Z
		end
		return newX, newZ
	end
	local episodes = state.contactEpisodes
	if not episodes then
		episodes = {}
		state.contactEpisodes = episodes
	end
	local hits = world.preTickContacts
		or Wallcast.overlap(Vector3.new(newX, state.position.Y, newZ), state.yaw, stats, overlapParams, surface.instance)
	local now = workspace:GetServerTimeNow()
	local dt = stats.FixedDt
	local fwdPre = forwardFromYaw(prevVelDirAngle)
	local selfVx = fwdPre.X * preTickVel
	local selfVz = fwdPre.Z * preTickVel
	-- The hitboxScale that grew our OBB also makes us heavier, so a giant wins the split.
	local selfMass = stats.Mass * KartConfigs.massScaleFor(state.hitboxScale)
	-- Battering ram: we plow through; the other kart is flung on its own client.
	local iAmRamming = state.ramUntil ~= nil and now < (state.ramUntil :: number)
	-- Start-line grace: overlap still relaxes, nothing else, or the whole grid chain-reacts into turn 1.
	local grace = state.noBumpUntil ~= nil and now < (state.noBumpUntil :: number)
	local fwdSelf = forwardFromYaw(prevYaw)
	local rightSelfX, rightSelfZ = fwdSelf.Z, -fwdSelf.X
	local hbs = stats.KartHitboxScale or 1.0
	local relax = 1 - math.exp(-dt / stats.KartContactRelaxTau)
	local velRelax = 1 - math.exp(-dt / stats.KartContactVelTau)
	local ownOff = MathUtil.yawRotate(stats.KartCenter, state.yaw)

	local sepX, sepZ, dvX, dvZ, rub = 0, 0, 0, 0, 0
	for _, part in hits do
		if iAmRamming or not CollectionService:HasTag(part, KART_PROBE_TAG) then continue end
		local info = getKartContact(part)
		if info == nil or not info.grounded then continue end
		local otherOff = MathUtil.yawRotate(info.centerLocal, info.yaw)
		local nxRaw = (newX + ownOff.X) - (info.position.X + otherOff.X)
		local nzRaw = (newZ + ownOff.Z) - (info.position.Z + otherOff.Z)
		local dist = math.sqrt(nxRaw * nxRaw + nzRaw * nzRaw)
		if dist < 1e-3 then continue end
		local nx = nxRaw / dist
		local nz = nzRaw / dist
		local fwdOther = forwardFromYaw(info.yaw)
		local rightOtherX, rightOtherZ = fwdOther.Z, -fwdOther.X
		local rSelf = (math.abs(halfL * (fwdSelf.X * nx + fwdSelf.Z * nz))
			+ math.abs(halfW * (rightSelfX * nx + rightSelfZ * nz))) * hbs
		local rOther = (math.abs(info.halfLength * (fwdOther.X * nx + fwdOther.Z * nz))
			+ math.abs(info.halfWidth * (rightOtherX * nx + rightOtherZ * nz))) * hbs
		local pen = rSelf + rOther - dist
		-- Real overlap only: anticipating an approaching kart pushes across a visible gap.
		if pen <= 0 then continue end
		local closing = -((selfVx - info.velocity.X) * nx + (selfVz - info.velocity.Z) * nz)

		if info.ramming and not grace and state.bounceStunTicksRemaining == 0 and now >= (state.ramHitUntil or 0) then
			local knock = RAM_KNOCKBACK
			local stun = RAM_VICTIM_STUN
			if state.wallV2 then
				knock = math.clamp(closing * RAM_KNOCKBACK_PER_CLOSING, RAM_KNOCKBACK_MIN, RAM_KNOCKBACK_MAX)
				stun = RAM_VICTIM_STUN_V2
			end
			sepX += nx * RAM_SEPARATION
			sepZ += nz * RAM_SEPARATION
			addVelocity(state, nx * knock, nz * knock, true, RAM_MAX_SPEED_GAIN)
			state.collidedThisTick = true
			state.collisionImpactSpeed = math.max(state.collisionImpactSpeed or 0, closing)
			state.collisionPushDir = Vector3.new(nx, 0, nz)
			state.bounceStunTicksRemaining = stun
			state.ramHitUntil = now + RAM_REFRACTORY
			HitLog.report("ram", part.Parent, string.format("closing=%.1f knock=%.1f", closing, knock))
			continue
		end

		local massShare = info.mass / (selfMass + info.mass)
		local episode = episodes[part]
		if episode then
			episode.lastTouch = now
		else
			episodes[part] = { lastTouch = now }
			if not grace and closing > 0 then
				if closing >= stats.KartImpactClosing then
					state.collidedThisTick = true
					state.collisionImpactSpeed = math.max(state.collisionImpactSpeed or 0, closing)
					state.collisionPushDir = Vector3.new(nx, 0, nz)
					HitLog.report("kart", part.Parent, string.format("closing=%.1f", closing))
				end
				-- The kart we hit reacts a round trip late on this screen; a client view predicts it once, now.
				local onPush = world.onContactPush
				if onPush then
					local selfIn = math.clamp(-(selfVx * nx + selfVz * nz) / closing, 0, 1)
					local side = math.abs(rightOtherX * nx + rightOtherZ * nz)
					onPush(part, -nx, -nz, closing, selfIn * side)
				end
			end
		end

		-- The other side's share of the overlap arrives a round trip late, so each client takes most of it.
		local sep = math.min(pen, stats.MaxSeparationPush) * math.max(massShare, stats.KartContactSelfShare) * relax
		sepX += nx * sep
		sepZ += nz * sep
		if grace then continue end
		if closing > 0 then
			local dv = closing * massShare * velRelax
			dvX += nx * dv
			dvZ += nz * dv
			-- Only what the OTHER kart drove in with shoves us, and only sideways: the pusher wins.
			local otherIn = info.velocity.X * nx + info.velocity.Z * nz
			if otherIn > 0 then
				local along = nx * fwdSelf.X + nz * fwdSelf.Z
				local shove = math.min(otherIn, closing) * massShare * 2 * stats.KartShoveGain * dt
				sepX += (nx - fwdSelf.X * along) * shove
				sepZ += (nz - fwdSelf.Z * along) * shove
			end
		end
		rub = math.max(rub, math.clamp(math.max(closing, 0) / stats.KartRubFullClosing + pen * RUB_PER_STUD, 0, 1))
	end

	for part, episode in episodes do
		if now - episode.lastTouch > stats.KartContactReleaseSeconds or not part.Parent then
			episodes[part] = nil
		end
	end

	if rub > 0 then
		state.rubIntensity = rub
	end
	if dvX ~= 0 or dvZ ~= 0 then
		addVelocity(state, dvX, dvZ, false, nil)
	end

	state.pendingSeparation = state.pendingSeparation + Vector3.new(sepX, 0, sepZ)
	local carry = state.shoveCarry
	if carry then
		state.pendingSeparation += carry
		state.shoveCarry = nil
	end
	local sepVec = state.pendingSeparation
	local sepMag = sepVec.Magnitude
	if sepMag > 1e-4 then
		local maxStep = stats.KartSlidePushPerSec * dt
		if sepMag > maxStep then
			sepVec = sepVec * (maxStep / sepMag)
		end
		-- Swept, because the push lands after collide-and-slide: unswept, two karts leaning on a barrier go through it.
		if rcParams then
			local solved = Wallcast.moveAndSlide(
				Vector3.new(newX, state.position.Y, newZ), state.yaw, sepVec, stats, rcParams, driveNormal)
			newX, newZ = solved.X, solved.Z
		else
			newX = newX + sepVec.X
			newZ = newZ + sepVec.Z
		end
	end
	return newX, newZ
end

return KartContact
