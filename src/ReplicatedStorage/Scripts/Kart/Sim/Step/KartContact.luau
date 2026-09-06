--!strict
--!native
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartContact
--[[@description:
	Kart-vs-kart contact resolution, two-pass and order-independent: accumulate each
	contact's separation + impulse against pre-tick velocity, then apply. Covers
	battering-ram, the rub-vs-bump gate, and the arcade yaw twist on side clips.
	Mutates `state` in place; returns the separation-adjusted (newX, newZ).
]]

local CollectionService = game:GetService("CollectionService")
local KartConfigs = require(script.Parent.Parent.Parent.Config.KartConfigs)
local MathUtil = require(script.Parent.Parent.Parent.Util.MathUtil)
local LiveAttr = require(script.Parent.Parent.Parent.Util.LiveAttr)
local HitLog = require(script.Parent.Parent.Parent.Util.HitLog)
local Log = require(script.Parent.Parent.Parent.Parent.Log)
local Wallcast = require(script.Parent.Parent.Wall.Wallcast)
local WallClassify = require(script.Parent.Parent.Wall.WallClassify)
local forwardFromYaw = MathUtil.forwardFromYaw
local KART_PROBE_TAG = WallClassify.KART_PROBE_TAG

-- Getting hit by a battering ram (other kart's info.ramming): you're flung away
-- along the contact normal at RAM_KNOCKBACK studs/s, shoved RAM_SEPARATION apart,
-- and stunned RAM_VICTIM_STUN ticks -- a hard launch, not a normal bump.
local RAM_KNOCKBACK = 95
local RAM_SEPARATION = 1.2
local RAM_VICTIM_STUN = 14

-- v2 ram (Kart_WallV2): knockback scales with actual closing speed (a slow ram
-- doesn't fling like a full-speed one) and the victim freeze is a brief redirect.
local RAM_KNOCKBACK_PER_CLOSING = 1.4
local RAM_KNOCKBACK_MIN = 35
local RAM_KNOCKBACK_MAX = 110
local RAM_VICTIM_STUN_V2 = 3

-- A ram opts out of the bump clamps so it can fling and redirect freely, but the knockback still
-- lands as velocity, and a ram taken from BEHIND points it straight down the road: at full
-- RAM_KNOCKBACK_MAX that was +110 studs/s of free speed off one bot contact (130 -> 240 on the HUD),
-- which reads as a boost pad rather than a hit. The heading swing stays unclamped -- only the SPEED
-- one ram may add is ceilinged, a shade over KartBumpMaxSpeedGain: a ram is meant to be felt as a
-- shove off your line, and any real forward payout from it turns into free lap time.
local RAM_MAX_SPEED_GAIN = 15

-- How long after taking a fling before another ram may fling us. RAM_VICTIM_STUN_V2 is the ONLY
-- thing that used to space them, and 3 ticks is 0.05s: a rammer whose window runs 2.6s and who stays
-- overlapping re-flung the victim ~20 times a second, each one adding speed on top of the last. The
-- ceiling above bounds a single hit; this bounds the train. Contacts inside the window aren't
-- ignored -- they fall through to the ordinary bump path and its much tighter clamps.
local RAM_REFRACTORY = 1.2

local KartContact = {}

-- Resolve all kart-vs-kart contacts this tick. Mutates state (pendingImpulse,
-- pendingSeparation, collidedThisTick, bounceStunTicksRemaining, velocity,
-- velDirAngle, yaw); returns (newX, newZ) after the separation push.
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
	if getKartContact then
		local hits = world.preTickContacts or Wallcast.overlap(Vector3.new(newX, state.position.Y, newZ), state.yaw, stats, overlapParams, surface.instance)
		local fwdPre = forwardFromYaw(prevVelDirAngle)
		local selfVxPre = fwdPre.X * preTickVel
		local selfVzPre = fwdPre.Z * preTickVel
		-- Size drives weight: the same hitboxScale that grew our OBB also makes us
		-- heavier, so a giant wins the separation split and barely changes course on a
		-- bump. The remote side scales info.mass off the model scale to match.
		local selfMass = stats.Mass * KartConfigs.massScaleFor(state.hitboxScale)
		-- Battering ram (Drift+Nitro): shrug off ALL kart contact (no impulse,
		-- separation, or stun) so we plow through. The other kart is still knocked
		-- away by our boost speed on its own client.
		local now = workspace:GetServerTimeNow()
			local iAmRamming = state.ramUntil ~= nil and now < (state.ramUntil :: number)
		-- Start-line grace (RoundConfig.StartNoBumpTime): separation still resolves, so nobody drives
		-- through anybody, but no impulse/stun/ram -- the whole grid arriving at turn 1 together would
		-- otherwise chain-react into the walls. collidedThisTick stays false, so no thud/sparks either.
		-- Tuning.KartBumpForce puts EVERY contact on that same path, for the whole race. Read as
		-- opt-IN (`== true`, not `~= false`) so a stats table that never carried the key fails to
		-- "no force" -- the state this is meant to be in -- rather than silently doing nothing.
		local softContact = stats.KartBumpForce ~= true
			or (state.noBumpUntil ~= nil and now < (state.noBumpUntil :: number))
		local fwdSelf = forwardFromYaw(prevYaw)
		local rightSelfX, rightSelfZ = fwdSelf.Z, -fwdSelf.X
		local logBounce = LiveAttr.bool("Kart_BounceLog", false)
		local seenAnyProbe = false
		local seenAnyInfo = false
		-- A ram is meant to fling, so it opts out of the bump clamps below.
		local rammed = false
		-- Accumulated soft-contact velocity change (studs/s along our OWN outward normals) plus the
		-- hardest closing speed, for the push + scrape below.
		local rubDvX, rubDvZ, rubClosing = 0, 0, 0
		for _, part in hits do
			if not CollectionService:HasTag(part, KART_PROBE_TAG) then continue end
			seenAnyProbe = true
			local info = getKartContact(part)
			if info == nil then
				if logBounce then Log.printf("[Bounce] skip part=%s reason=no-info", part:GetFullName()) end
				continue
			end
			if not info.grounded then
				if logBounce then Log.printf("[Bounce] skip part=%s reason=remote-not-grounded", part.Name) end
				continue
			end
			seenAnyInfo = true
			-- Ramming: ignore this contact entirely (we plow through unaffected).
			if iAmRamming then continue end
			-- Normal/pen computed against the POST-motion position (newX,newZ): at high
			-- speed prevPosition can sit outside the contact margin while newX/newZ is
			-- already inside the other OBB, which would miss the impulse or clamp
			-- penetration to zero and overshoot the contact by 1+ studs.
			-- Project from each kart's OBB center (not rootPart) so contact distance
			-- matches the visual envelope when the mesh is offset from the bbox.
			local ownOff = MathUtil.yawRotate(stats.KartCenter, state.yaw)
			local otherOff = MathUtil.yawRotate(info.centerLocal, info.yaw)
			local nxRaw = (newX + ownOff.X) - (info.position.X + otherOff.X)
			local nzRaw = (newZ + ownOff.Z) - (info.position.Z + otherOff.Z)
			local nMag = math.sqrt(nxRaw * nxRaw + nzRaw * nzRaw)
			if nMag < 1e-3 then continue end
			local nx = nxRaw / nMag
			local nz = nzRaw / nMag
			-- Hit by a battering ram: fling away along the normal + stun regardless
			-- of closing speed (skip the normal bump). Gated on not-already-stunned
			-- and on RAM_REFRACTORY, so it launches once instead of compounding while the rammer sits on us.
			if info.ramming and not softContact and state.bounceStunTicksRemaining == 0
					and now >= (state.ramHitUntil or 0) then
				local knock = RAM_KNOCKBACK
				local stun = RAM_VICTIM_STUN
				local closing = -((selfVxPre - info.velocity.X) * nx + (selfVzPre - info.velocity.Z) * nz)
				if state.wallV2 then
					-- Scale the fling by the rammer's actual closing speed (-vRelN);
					-- freeze only for a brief redirect window.
					knock = math.clamp(closing * RAM_KNOCKBACK_PER_CLOSING, RAM_KNOCKBACK_MIN, RAM_KNOCKBACK_MAX)
					stun = RAM_VICTIM_STUN_V2
				end
				state.pendingSeparation = state.pendingSeparation + Vector3.new(nx * RAM_SEPARATION, 0, nz * RAM_SEPARATION)
				state.pendingImpulse = state.pendingImpulse + Vector3.new(nx * knock * selfMass, 0, nz * knock * selfMass)
				state.collidedThisTick = true
				state.collisionImpactSpeed = math.max(state.collisionImpactSpeed or 0, closing)
				state.bounceStunTicksRemaining = stun
				state.ramHitUntil = now + RAM_REFRACTORY
				rammed = true
				HitLog.report("ram", part.Parent, string.format("closing=%.1f knock=%.1f", closing, knock))
				continue
			end
			local fwdOther = forwardFromYaw(info.yaw)
			local rightOtherX, rightOtherZ = fwdOther.Z, -fwdOther.X
			-- Hitbox scale: shrinks the contact OBB so collision matches the visible
			-- chassis, not the full model bbox (decorations/spoilers excluded). Same
			-- scale the broad-phase list in RemoteContactProvider uses.
			local hbs = stats.KartHitboxScale or 1.0
			local rSelf = (math.abs(halfL * (fwdSelf.X * nx + fwdSelf.Z * nz))
				+ math.abs(halfW * (rightSelfX * nx + rightSelfZ * nz))) * hbs
			local rOther = (math.abs(info.halfLength * (fwdOther.X * nx + fwdOther.Z * nz))
				+ math.abs(info.halfWidth * (rightOtherX * nx + rightOtherZ * nz))) * hbs
			local vRelN = (selfVxPre - info.velocity.X) * nx + (selfVzPre - info.velocity.Z) * nz
			local pen = math.max(0, rSelf + rOther - nMag)
			-- Skip only true phantoms (no overlap AND no approach). pen > 0 still falls
			-- through so the separation push resolves the interpenetration; whether it
			-- also BUMPS is decided by the KartBumpMinClosing rub gate below.
			if pen <= 0 and vRelN >= 0 then continue end
			local sepDist = math.min(pen, stats.MaxSeparationPush) * info.mass / (selfMass + info.mass)
			state.pendingSeparation = state.pendingSeparation + Vector3.new(nx * sepDist, 0, nz * sepDist)
			if softContact then
				local closing = -vRelN
				if closing > 0 then
					-- The fully-inelastic share of the closing speed that is OURS to give up: the
					-- heavier the neighbour, the more of it lands on us. Each client runs this same
					-- line on itself with the same two masses, so the pair splits the closing speed
					-- exactly once however late either side sees the other.
					local dv = closing * (info.mass / (selfMass + info.mass))
					rubDvX = rubDvX + nx * dv
					rubDvZ = rubDvZ + nz * dv
					rubClosing = math.max(rubClosing, closing)
				end
				continue
			end
			-- Skip impulse (keep separation) during post-bounce stun so the relaxed
			-- gate can't re-fire the bounce on persistent overlap.
			if state.bounceStunTicksRemaining > 0 then continue end
			-- DriftMinSpeed gate filters weak approach jitter, but pen > 0 overrides it.
			if pen <= 0 and -vRelN < stats.DriftMinSpeed then continue end
			-- RUB vs BUMP: a contact closing slower than KartBumpMinClosing is a rub —
			-- it took the separation push above, so bail before the rebound impulse
			-- (and before collidedThisTick, so it never reaches the apply block). Lets
			-- karts lean and trade paint side-by-side; only real rams bump.
			if -vRelN < stats.KartBumpMinClosing then continue end
			-- Momentum-conserving elastic normal impulse. KartRestitution (kart-only)
			-- sets how much closing speed bounces back. No floor / no velocity-zeroing:
			-- the rub gate already routed low-closing contact to pure separation, so
			-- anything here is a real ram the elastic term separates cleanly.
			local invMassSum = 1 / selfMass + 1 / info.mass
			local jMax = stats.ImpulseMagnitudeCap * math.min(selfMass, info.mass)
			local j = math.clamp(-(1 + stats.KartRestitution) * vRelN / invMassSum, -jMax, jMax)
			state.pendingImpulse = state.pendingImpulse + Vector3.new(nx * j, 0, nz * j)
			state.collidedThisTick = true
			state.collisionImpactSpeed = math.max(state.collisionImpactSpeed or 0, -vRelN)
			state.bounceStunTicksRemaining = math.max(state.bounceStunTicksRemaining, stats.KartBounceStunTicks)
			HitLog.report("kart", part.Parent, string.format("closing=%.1f", -vRelN))
		end
		if state.collidedThisTick then
			-- Apply the accumulated impulse straight to velocity (Δv = impulse / mass).
			-- It changes only the normal component and leaves the tangential intact, so
			-- you keep speed in glancing/side contact and only get redirected by a real
			-- ram. Momentum is conserved across the pair (a rear-end punts the kart
			-- ahead, bleeds the rammer). No velocity-zeroing, tangent scrub, or
			-- throttle/drift freeze — a bump costs line, not momentum or slide.
			local impulseMag = state.pendingImpulse.Magnitude
			if impulseMag > 1e-3 then
				local nx = state.pendingImpulse.X / impulseMag
				local nz = state.pendingImpulse.Z / impulseMag
				local preFwd = forwardFromYaw(state.velDirAngle)
				local vBeforeSpeed = state.velocity
				local vx = preFwd.X * state.velocity + state.pendingImpulse.X / selfMass
				local vz = preFwd.Z * state.velocity + state.pendingImpulse.Z / selfMass

				-- Mild arcade yaw twist on side clips (head-on hits don't spin,
				-- sideness ~ 0), scaled by impulse so a harder clip turns you more —
				-- a heading nudge, not a spin-out. KartBounceYawSpinFactor is kart-only.
				local dvMag = impulseMag / selfMass
				local sideness = 1 - math.abs(fwdSelf.X * nx + fwdSelf.Z * nz)
				local spinSign = fwdSelf.X * nz - fwdSelf.Z * nx
				if spinSign > 0 then spinSign = 1
				elseif spinSign < 0 then spinSign = -1
				else spinSign = 0 end
				state.yaw = state.yaw + dvMag * sideness * (stats.KartBounceYawSpinFactor or 0) * spinSign

				local newSpeed = math.sqrt(vx * vx + vz * vz)
				if newSpeed > 1e-3 then
					-- A bump costs line, not momentum. Two clamps, both about staying in the
					-- race: the heading may only swing KartBumpMaxRedirect (past ~90deg off yaw
					-- the throttle branch reads the kart as reversing and brakes it to a stop),
					-- and the speed may not fall below KartBumpSpeedKeep of what you arrived
					-- with. The push itself still lands -- you get moved off your line, you just
					-- don't get parked.
					local newDir = math.atan2(vz, -vx)
					local maxTurn = if rammed then nil else stats.KartBumpMaxRedirect
					if maxTurn then
						local turn = MathUtil.shortestArcDelta(newDir, state.velDirAngle)
						if math.abs(turn) > maxTurn then
							newDir = state.velDirAngle + (if turn > 0 then maxTurn else -maxTurn)
						end
					end
					local keep = if rammed then 0 else (stats.KartBumpSpeedKeep or 0)
					-- The COMPONENT along the heading we ended up with, not the magnitude of the
					-- post-impulse vector: with the redirect clamped above, taking the magnitude turns
					-- the discarded lateral energy into forward speed. Clip a kart at 140 with a 60
					-- sideways shove and you drove away at 152 — faster than you arrived, still pointed
					-- where you were going. An unclamped bump projects onto its own direction and is
					-- unchanged, so only the clipped case moves.
					local finalFwd = forwardFromYaw(newDir)
					local along = vx * finalFwd.X + vz * finalFwd.Z
					local gainCap = if rammed then RAM_MAX_SPEED_GAIN else (stats.KartBumpMaxSpeedGain or 0)
					along = math.min(along, vBeforeSpeed + gainCap)
					state.velocity = math.max(along, vBeforeSpeed * keep)
					state.velDirAngle = newDir
				else
					state.velocity = if rammed then 0 else vBeforeSpeed * (stats.KartBumpSpeedKeep or 0)
				end
				if LiveAttr.bool("Kart_BounceLog", false) then
					Log.printf(
						"[KartBump] impulseMag=%7.1f dv=%6.1f sideness=%.2f vBefore=%6.1f vAfter=%6.1f  (Rk=%.2f stun=%d mass=%.1f)",
						impulseMag, dvMag, sideness, vBeforeSpeed, state.velocity,
						stats.KartRestitution, stats.KartBounceStunTicks, selfMass)
				end
			end
		end
		-- Not collidedThisTick: that fires the one-shot thud + camera punch, and a lean down
		-- someone's flank lasts seconds. Published even at KartPushRate 0, so tuning the shove out
		-- still leaves the rub audible.
		if rubClosing > 0 then
			state.rubIntensity = math.clamp(rubClosing / (stats.KartRubFullClosing or 1), 0, 1)
		end

		-- SOFT CONTACT IS A SHOVE, and closing speed is the whole of it: run into someone at your
		-- speed and nothing happens, run into them 40 studs/s faster and you move them 40 studs/s
		-- worth. The push always points along our OWN outward normal, which is what makes one rule
		-- serve both roles -- the kart behind reads it as a brake, the kart in front as a punt --
		-- with neither client having to agree with the other about who hit whom.
		--
		-- Applied as a FRACTION per tick rather than as an impulse, so it converges on the shared
		-- velocity over a few ticks instead of landing in one. That is what keeps the two screens
		-- together: closing speed falls as the pair equalises, so a tick either client got wrong
		-- (it sees the other a round trip late) is corrected by the next one rather than kept.
		local pushRate = stats.KartPushRate or 0
		if rubClosing > 0 and pushRate > 0 then
			local fwd = forwardFromYaw(state.velDirAngle)
			-- Negative = the shove opposes our travel, i.e. WE drove into them.
			local along = rubDvX * fwd.X + rubDvZ * fwd.Z
			local scale = pushRate
			if along < 0 then
				-- Hitting someone must not stop you dead -- you lose a little and carry on. The
				-- car you hit still takes its full share, so the pair trades line, not lap time.
				scale = scale * (stats.KartPushSelfBleed or 1)
			else
				-- Being punted is free speed we did not earn, so cap what one second of it can pay.
				local cap = (stats.KartPushMaxGainPerSec or math.huge) * stats.FixedDt
				if along * scale > cap then scale = cap / along end
			end
			local v = state.velocity
			local vx = fwd.X * v + rubDvX * scale
			local vz = fwd.Z * v + rubDvZ * scale
			local newSpeed = math.sqrt(vx * vx + vz * vz)
			if newSpeed > 1e-3 then
				local newDir = math.atan2(vz, -vx)
				-- Same reason as the bump path's clamp: past ~90deg off yaw the throttle branch
				-- reads the kart as reversing and brakes it to a stop, so an unclamped side shove
				-- is a dead stop wearing a nudge's clothes.
				local maxTurn = stats.KartPushMaxRedirect
				if maxTurn then
					local turn = MathUtil.shortestArcDelta(newDir, state.velDirAngle)
					if math.abs(turn) > maxTurn then
						newDir = state.velDirAngle + (if turn > 0 then maxTurn else -maxTurn)
					end
				end
				-- Project onto the heading we actually ended up with: taking the magnitude would
				-- turn the clamped-away lateral energy into forward speed.
				local finalFwd = forwardFromYaw(newDir)
				local speed = vx * finalFwd.X + vz * finalFwd.Z
				state.velDirAngle = newDir
				state.velocity = math.max(speed, v * (stats.KartRubSpeedKeep or 0))
			end
		end

		local sep = state.pendingSeparation
		local sepMag = sep.Magnitude
		if sepMag > 1e-4 then
			local perSec = stats.KartSlidePushPerSec
			local maxStep = if perSec then perSec * stats.FixedDt else math.huge
			if sepMag > maxStep then
				sep = sep * (maxStep / sepMag)
			end
			-- The push lands on the FINAL position -- the step's collide-and-slide already ran further
			-- up -- so an unswept shove puts a kart through the barrier two of them lean on in a corner.
			if rcParams then
				local solved = Wallcast.moveAndSlide(
					Vector3.new(newX, state.position.Y, newZ), state.yaw, sep, stats, rcParams, driveNormal)
				newX, newZ = solved.X, solved.Z
			else
				newX = newX + sep.X
				newZ = newZ + sep.Z
			end
		end
	end
	return newX, newZ
end

return KartContact
