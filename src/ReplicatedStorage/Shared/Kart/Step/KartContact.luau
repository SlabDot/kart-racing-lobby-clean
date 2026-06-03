--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: KartContact
--[[@description:
	Kart-vs-kart contact resolution, extracted verbatim from the Integrator
	grounded branch. Two-pass and order-independent: pass 1 accumulates each
	contact's separation + impulse against the PRE-tick velocity, pass 2 applies
	the summed impulse to the velocity vector and the summed separation to the
	position. Covers the battering-ram cases (plow through unaffected; a ram
	victim is flung), the rub-vs-bump gate (lean and trade paint without being
	stopped), and the arcade yaw twist on side clips. Mutates `state` in place and
	returns the separation-adjusted (newX, newZ). See Integrator's grounded branch.
]]

local CollectionService = game:GetService("CollectionService")
local MathUtil = require(script.Parent.Parent.MathUtil)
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
	overlapParams: OverlapParams
): (number, number)
	local getKartContact = world.getKartContact
	if getKartContact then
		local hits = world.preTickContacts or Wallcast.overlap(Vector3.new(newX, state.position.Y, newZ), state.yaw, stats, overlapParams, surface.instance)
		local fwdPre = forwardFromYaw(prevVelDirAngle)
		local selfVxPre = fwdPre.X * preTickVel
		local selfVzPre = fwdPre.Z * preTickVel
		local selfMass = stats.Mass
		-- Battering ram (Drift+Nitro): shrug off ALL kart contact -- no impulse,
		-- separation, or stun -- so we plow through. The other kart still gets
		-- knocked away by our high boost speed on its own client.
		local iAmRamming = state.ramUntil ~= nil and os.clock() < (state.ramUntil :: number)
		local fwdSelf = forwardFromYaw(prevYaw)
		local rightSelfX, rightSelfZ = fwdSelf.Z, -fwdSelf.X
		local logBounce = workspace:GetAttribute("Kart_BounceLog") == true
		local seenAnyProbe = false
		local seenAnyInfo = false
		for _, part in hits do
			if not CollectionService:HasTag(part, KART_PROBE_TAG) then continue end
			seenAnyProbe = true
			local info = getKartContact(part)
			if info == nil then
				if logBounce then print(string.format("[Bounce] skip part=%s reason=no-info", part:GetFullName())) end
				continue
			end
			if not info.grounded then
				if logBounce then print(string.format("[Bounce] skip part=%s reason=remote-not-grounded", part.Name)) end
				continue
			end
			seenAnyInfo = true
			-- Ramming: ignore this contact entirely (we plow through unaffected).
			if iAmRamming then continue end
			-- Normal/pen are computed against the POST-motion position (newX,newZ), not prevPosition. At high speed (~1.5+ studs/tick) prevPosition can be outside the contact margin while newX/newZ is already inside the other kart's OBB; using prevPosition there would either miss the impulse (probe not in broad-phase) or compute a negative penetration that math.max-clamps to zero (no separation push), so the kart visibly overshoots the contact point by 1+ studs before bouncing. newX/newZ reflects where the kart actually ends up this tick after the motion sweep.
			-- Project from each kart's OBB center, not its rootPart, so contact distance matches the visual envelope when the body mesh is offset from the bounding box.
			local ownOff = MathUtil.yawRotate(stats.KartCenter, state.yaw)
			local otherOff = MathUtil.yawRotate(info.centerLocal, info.yaw)
			local nxRaw = (newX + ownOff.X) - (info.position.X + otherOff.X)
			local nzRaw = (newZ + ownOff.Z) - (info.position.Z + otherOff.Z)
			local nMag = math.sqrt(nxRaw * nxRaw + nzRaw * nzRaw)
			if nMag < 1e-3 then continue end
			local nx = nxRaw / nMag
			local nz = nzRaw / nMag
			-- Hit by a battering ram: fling away along the normal (nx,nz point
			-- from the rammer toward us) + stun, regardless of closing speed --
			-- skip the normal bump entirely. Gated on not-already-stunned so it
			-- launches once instead of compounding while the rammer passes through.
			if info.ramming and state.bounceStunTicksRemaining == 0 then
				state.pendingSeparation = state.pendingSeparation + Vector3.new(nx * RAM_SEPARATION, 0, nz * RAM_SEPARATION)
				state.pendingImpulse = state.pendingImpulse + Vector3.new(nx * RAM_KNOCKBACK * selfMass, 0, nz * RAM_KNOCKBACK * selfMass)
				state.collidedThisTick = true
				state.bounceStunTicksRemaining = RAM_VICTIM_STUN
				continue
			end
			local fwdOther = forwardFromYaw(info.yaw)
			local rightOtherX, rightOtherZ = fwdOther.Z, -fwdOther.X
			-- Hitbox scale: shrinks the contact OBB so collision matches
			-- the visible chassis rather than the full model bounding
			-- box (decorations / spoilers excluded). Same scale used
			-- by the broad-phase contact list in RemoteContactProvider.
			local hbs = stats.KartHitboxScale or 1.0
			local rSelf = (math.abs(halfL * (fwdSelf.X * nx + fwdSelf.Z * nz))
				+ math.abs(halfW * (rightSelfX * nx + rightSelfZ * nz))) * hbs
			local rOther = (math.abs(info.halfLength * (fwdOther.X * nx + fwdOther.Z * nz))
				+ math.abs(info.halfWidth * (rightOtherX * nx + rightOtherZ * nz))) * hbs
			local vRelN = (selfVxPre - info.velocity.X) * nx + (selfVzPre - info.velocity.Z) * nz
			local pen = math.max(0, rSelf + rOther - nMag)
			-- Skip only true phantoms: no overlap AND no approach. pen > 0 (geometric overlap, e.g. side-by-side parallel motion) still falls through so the separation push below resolves the interpenetration; whether it also BUMPS is decided later by the KartBumpMinClosing rub gate.
			if pen <= 0 and vRelN >= 0 then continue end
			local sepDist = math.min(pen, stats.MaxSeparationPush) * info.mass / (selfMass + info.mass)
			state.pendingSeparation = state.pendingSeparation + Vector3.new(nx * sepDist, 0, nz * sepDist)
			-- Skip impulse (but keep separation) during post-bounce stun. Prevents the relaxed gate from re-firing the bounce on persistent overlap (e.g. high-speed overshoot that the separation push hasn't fully resolved yet).
			if state.bounceStunTicksRemaining > 0 then continue end
			-- DriftMinSpeed gate filters weak approach jitter, but pen > 0 (actual overlap) overrides it.
			if pen <= 0 and -vRelN < stats.DriftMinSpeed then continue end
			-- RUB vs BUMP: a contact whose normal-direction closing speed is
			-- below KartBumpMinClosing is treated as a rub -- it already took
			-- the separation push above, so bail here before the rebound
			-- impulse (and before collidedThisTick is set, so it never
			-- reaches the apply block). This is what lets karts lean on each
			-- other and trade paint side-by-side without getting stopped or
			-- knocked off line; only real rams bump.
			if -vRelN < stats.KartBumpMinClosing then continue end
			-- Momentum-conserving elastic normal impulse. KartRestitution
			-- (kart-only; wall uses Restitution) sets how much closing speed
			-- bounces back vs. is absorbed. No BounceFloorSpeed floor and no
			-- velocity-zeroing: the rub gate above already routes low-closing
			-- contact to pure separation, so anything here is a real ram the
			-- elastic term separates cleanly, and the apply block adds j/mass
			-- straight to the velocity vector (tangential preserved).
			local invMassSum = 1 / selfMass + 1 / info.mass
			local jMax = stats.ImpulseMagnitudeCap * math.min(selfMass, info.mass)
			local j = math.clamp(-(1 + stats.KartRestitution) * vRelN / invMassSum, -jMax, jMax)
			state.pendingImpulse = state.pendingImpulse + Vector3.new(nx * j, 0, nz * j)
			state.collidedThisTick = true
			state.bounceStunTicksRemaining = math.max(state.bounceStunTicksRemaining, stats.KartBounceStunTicks)
		end
		if state.collidedThisTick then
			-- Apply the accumulated contact impulse STRAIGHT to velocity
			-- (Δv = impulse / mass). It changes only the component along the
			-- contact normal and leaves the tangential component intact, so
			-- you keep your speed in glancing / side-by-side contact and only
			-- get redirected by a real head-on or angled ram. Momentum is
			-- conserved across the pair: a rear-end PUNTS the kart ahead
			-- forward and bleeds the rammer (each kart's own integrator adds
			-- the matching impulse from its side). No velocity zeroing, no
			-- tangent scrub, no throttle/drift freeze, and drift is NOT
			-- cancelled -- a bump costs you line, not your momentum or slide.
			-- Pure separation-only rubs never set collidedThisTick, so they
			-- never reach here.
			local impulseMag = state.pendingImpulse.Magnitude
			if impulseMag > 1e-3 then
				local nx = state.pendingImpulse.X / impulseMag
				local nz = state.pendingImpulse.Z / impulseMag
				local preFwd = forwardFromYaw(state.velDirAngle)
				local vBeforeSpeed = state.velocity
				local vx = preFwd.X * state.velocity + state.pendingImpulse.X / stats.Mass
				local vz = preFwd.Z * state.velocity + state.pendingImpulse.Z / stats.Mass

				-- Mild arcade yaw twist on side clips (contact normal
				-- perpendicular to forward). Head-on hits don't spin
				-- (sideness ~ 0). Scaled by the impulse so a harder clip
				-- turns you more -- a heading nudge, not a spin-out.
				-- KartBounceYawSpinFactor is kart-only (wall uses
				-- BounceYawSpinFactor).
				local dvMag = impulseMag / stats.Mass
				local sideness = 1 - math.abs(fwdSelf.X * nx + fwdSelf.Z * nz)
				local spinSign = fwdSelf.X * nz - fwdSelf.Z * nx
				if spinSign > 0 then spinSign = 1
				elseif spinSign < 0 then spinSign = -1
				else spinSign = 0 end
				state.yaw = state.yaw + dvMag * sideness * (stats.KartBounceYawSpinFactor or 0) * spinSign

				local newSpeed = math.sqrt(vx * vx + vz * vz)
				if newSpeed > 1e-3 then
					state.velocity = newSpeed
					state.velDirAngle = math.atan2(vz, -vx)
				else
					state.velocity = 0
				end
				if workspace:GetAttribute("Kart_BounceLog") == true then
					print(string.format(
						"[KartBump] impulseMag=%7.1f dv=%6.1f sideness=%.2f vBefore=%6.1f vAfter=%6.1f  (Rk=%.2f stun=%d mass=%.1f)",
						impulseMag, dvMag, sideness, vBeforeSpeed, state.velocity,
						stats.KartRestitution, stats.KartBounceStunTicks, stats.Mass))
				end
			end
		end
		newX = newX + state.pendingSeparation.X
		newZ = newZ + state.pendingSeparation.Z
	end
	return newX, newZ
end

return KartContact
