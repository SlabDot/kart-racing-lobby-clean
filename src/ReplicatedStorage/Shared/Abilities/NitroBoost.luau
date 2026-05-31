--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))

-- Punchy burst: a lot more top speed but a SHORT window (was 30 over 5s). A hard
-- shove rather than a long cruise.
local BOOST_MAGNITUDE = 52
local BOOST_DURATION = 2.0

-- DRIFT NITRO: firing the boost mid-powerslide does a stylish spinning surge,
-- scaled by the drift charge tier (0..3). The harder you'd charged the slide, the
-- bigger the boost AND the more full spins the kart pirouettes through. Cosmetic
-- spin (own-kart) -- you keep travelling forward while the chassis whirls.
local DRIFT_NITRO_MAG_BASE = 66     -- magnitude at tier 0
local DRIFT_NITRO_MAG_PER_TIER = 18 -- + per drift tier (tier 3 -> 66+54 = 120)
local DRIFT_NITRO_DURATION = 2.6    -- a bit more time than the normal nitro burst
local SPIN_DURATION = 1.6           -- how long the pirouette + free-steer control lasts
-- WHOLE turns per drift tier (more tier = more/faster spins over the same window).
-- Must be integers so the spin lands back on the kart's real heading, no snap.
local SPIN_TURNS_BY_TIER: { [number]: number } = { [0] = 5, [1] = 6, [2] = 8, [3] = 10 }

local TOKEN_ATTR = "NitroBoost_Token"

local function nextToken(inst: Instance): number
	local cur = inst:GetAttribute(TOKEN_ATTR)
	local n = (if typeof(cur) == "number" then cur else 0) + 1
	inst:SetAttribute(TOKEN_ATTR, n)
	return n
end

local function tokenStillCurrent(inst: Instance, token: number): boolean
	return inst:GetAttribute(TOKEN_ATTR) == token
end

-- NOTE: the sustained pipe flames are NOT mounted here anymore. They're driven
-- by boost STATE in the per-kart NitroFlames controller (StarterPlayerScripts/
-- Controllers/KartController/NitroFlames.luau), which fires the authored Default
-- nitro flames whenever state.boostTimer > 0 -- so a drift-release boost or a
-- speed panel shows the same flames, not just this ability. This ability just
-- pumps the boost (Apply) and plays the one-shot ignition burst + sound.
return {
	Id = "NitroBoost",
	Name = "Nitro Boost",
	Icon = "🚀",
	Description = "A long surge of acceleration + top speed, flames building red to blue.",
	Cooldown = 14.0,
	Apply = function(state: Types.KartState)
		-- Drift Nitro: if fired mid-powerslide, scale the boost by the drift tier and
		-- launch a cosmetic spinning pirouette (ChassisTilt reads driftSpin*). Else a
		-- normal nitro. Both reuse the boost channel (max-rule) -> NitroFlames light.
		if state.drift and state.driftDir ~= 0 then
			local tier = math.clamp(state.driftTier or 0, 0, 3)
			local mag = DRIFT_NITRO_MAG_BASE + DRIFT_NITRO_MAG_PER_TIER * tier
			if mag > state.boostMagnitude then state.boostMagnitude = mag end
			if DRIFT_NITRO_DURATION > state.boostTimer then state.boostTimer = DRIFT_NITRO_DURATION end
			-- Spin the chassis: more/faster turns at higher tier (it whirls the same
			-- SPIN_DURATION regardless, so more turns = faster spin).
			state.driftSpinUntil = os.clock() + SPIN_DURATION
			state.driftSpinTurns = SPIN_TURNS_BY_TIER[tier] or 5
			state.driftSpinDir = state.driftDir
			-- Battering ram for the whole boost: plow through karts unaffected; they
			-- get knocked off your high boost speed (Integrator skips your contact).
			state.ramUntil = os.clock() + DRIFT_NITRO_DURATION
		else
			-- Reuse the existing panel-boost channel; max-rule so it stacks fairly
			-- with road boost panels. Driving state.boostTimer > 0 also lights flames.
			if BOOST_MAGNITUDE > state.boostMagnitude then state.boostMagnitude = BOOST_MAGNITUDE end
			if BOOST_DURATION > state.boostTimer then state.boostTimer = BOOST_DURATION end
		end
	end,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		if not kart then return end
		local body = Karts.getBody(kart)
		if not body then return end

		local isSelf = Karts.isLocalActivator(ownerId)
		-- Skin overlay: Spawn stamps `Skin_NitroBoost` on the kart Model from
		-- the player's profile; the Assets calls try the skin slot first.
		local skin = Karts.getSkin(kart, "NitroBoost")

		-- One-shot ignition burst ONLY if an authored Burst asset exists -- no
		-- procedural fallback (the boost-driven pipe flames are the ignition).
		Assets.spawnVFX("NitroBoost", "Burst", workspace, body.CFrame, 1.0, skin)
		Assets.playSound("NitroBoost", "Ignite", body, if isSelf then 0.9 else 0.6, skin)

		-- Fizzle sound when the surge ends (guarded against a re-activation
		-- extending the window via the token).
		local token = nextToken(kart)
		task.delay(BOOST_DURATION, function()
			if kart.Parent and tokenStillCurrent(kart, token) and body.Parent then
				Assets.playSound("NitroBoost", "Fizzle", body, 0.4, skin)
			end
		end)
	end,
}
