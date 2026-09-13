--!strict
--!native
--@title: Slipstream
--[[@description:
	Drafting. Behind a kart travelling your way, a charge builds and pays top speed, weak at the far end of
	the pocket and full tucked in; pull out fully charged and it slingshots you ALONGSIDE, cut the moment
	your nose draws level with the kart that towed you. Runs off world.nearbyKarts. Switch: Kart_Slipstream.
]]

local LiveAttr = require(script.Parent.Parent.Parent.Util.LiveAttr)
local MathUtil = require(script.Parent.Parent.Parent.Util.MathUtil)

local Slipstream = {}

-- The pass is earned on pace and line, so once level the leftover tow bleeds off in well under a second.
local DRAW_LEVEL_FADE_MUL = 4

-- The strongest tow on offer (0 when no kart ahead leaves a pocket) and the identity of the kart giving it.
local function pocketTow(state: any, stats: any, nearby: { any }): (number, any)
	local fwd = MathUtil.forwardFromYaw(state.yaw)
	local px, pz = state.position.X, state.position.Z
	local speed = state.velocity
	local best, bestSource = 0, nil
	for _, info in nearby do
		-- The pocket is behind the kart you SEE, not its contact lead.
		local seen = info.drawnPosition or info.position
		local dx, dz = seen.X - px, seen.Z - pz
		local ahead = dx * fwd.X + dz * fwd.Z
		if ahead >= stats.DraftMinGap and ahead <= stats.DraftRange then
			local side = math.abs(dx * fwd.Z - dz * fwd.X)
			-- Only a kart going your way leaves a pocket; a parked or oncoming one does not.
			local leadSpeed = info.velocity.X * fwd.X + info.velocity.Z * fwd.Z
			if side <= stats.DraftWidth + ahead * stats.DraftSpread and leadSpeed >= speed * stats.DraftLeadSpeedShare then
				local close = 1 - (ahead - stats.DraftMinGap) / (stats.DraftRange - stats.DraftMinGap)
				local tow = stats.DraftFarShare + (1 - stats.DraftFarShare) * close
				if tow > best then
					best, bestSource = tow, info.source
				end
			end
		end
	end
	return best, bestSource
end

-- How far the source kart's front edge is ahead of yours along your heading; nil once it is gone or out of range.
local function sourceLead(state: any, stats: any, nearby: { any }?, source: any): number?
	if nearby == nil then
		return nil
	end
	local ownHalf = stats.KartHalfLength * (state.hitboxScale or 1)
	for _, info in nearby do
		if info.source == source then
			local fwd = MathUtil.forwardFromYaw(state.yaw)
			local seen = info.drawnPosition or info.position
			local ahead = (seen.X - state.position.X) * fwd.X + (seen.Z - state.position.Z) * fwd.Z
			return ahead + (info.halfLength or ownHalf) - ownHalf
		end
	end
	return nil
end

function Slipstream.step(state: any, stats: any, world: any, dt: number)
	local nearby = world.nearbyKarts
	local tow, source = 0, nil
	if nearby ~= nil and LiveAttr.bool("Kart_Slipstream", true) and state.velocity >= stats.DraftMinSpeed then
		tow, source = pocketTow(state, stats, nearby)
	end
	local charge = state.draftCharge or 0
	local bonus = state.draftBonus or 0
	-- What the draft is worth right now; bonus climbs to it at DraftRisePerSec so a slingshot pulls, never kicks.
	local peak = state.draftPeak or 0
	if tow > 0 then
		state.draftGrace = stats.DraftGraceSeconds
		state.draftTow = tow
		state.draftSource = source
		state.draftCut = false
		charge = math.min(1, charge + dt / stats.DraftChargeSeconds)
		local target = stats.DraftMaxBonus * (world.draftScale or 1) * charge * tow
		-- Falling back in the pocket sheds tow at the fade rate rather than in one step.
		peak = if peak < target then target else math.max(target, peak - stats.DraftFadePerSec * dt)
	else
		if peak > 0 and not state.draftCut and state.draftSource ~= nil then
			local lead = sourceLead(state, stats, nearby, state.draftSource)
			if lead == nil then
				state.draftSource = nil
			elseif lead <= 0 then
				-- Drawn level: the tow brought you alongside, it never carries you past.
				state.draftCut = true
				charge = 0
			end
		end
		-- A pocket strobes as the two karts weave; the grace keeps that from firing the slingshot early.
		local grace = (state.draftGrace or 0) - dt
		state.draftGrace = grace
		if grace <= 0 or state.draftCut then
			state.draftTow = 0
			if charge >= 1 then
				peak = math.max(peak, stats.DraftSlingshotBonus * (world.draftScale or 1))
				state.draftSlingshotAt = os.clock()
			end
			charge = math.max(0, charge - dt / stats.DraftLoseSeconds)
			local fade = if state.draftCut then stats.DraftFadePerSec * DRAW_LEVEL_FADE_MUL else stats.DraftFadePerSec
			peak = math.max(0, peak - fade * dt)
		end
	end
	bonus = if bonus < peak then math.min(peak, bonus + stats.DraftRisePerSec * dt) else peak
	if bonus <= 0 and tow <= 0 and (state.draftGrace or 0) <= 0 then
		state.draftSource = nil
		state.draftCut = false
	end
	state.draftPeak = peak
	state.draftCharge = charge
	state.draftBonus = bonus
	state.draftActive = tow > 0
end

return Slipstream
