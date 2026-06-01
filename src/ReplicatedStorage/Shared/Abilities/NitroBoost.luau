--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))
local KartAnim = require(script.Parent.Parent.Kart:WaitForChild("KartAnim"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Scale = require(script.Parent.Util:WaitForChild("Scale"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))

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

-- Bumped per activation so a re-fire that extends the boost window doesn't
-- let an older fizzle task fire early. Reuses Scale's shared token helpers
-- (same supersede pattern MiniMode uses) rather than a bespoke copy.
local TOKEN_ATTR = "NitroBoost_Token"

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
	-- A drift-nitro doesn't just plow through karts (ramUntil in Apply) — it
	-- also makes you IMMUNE to abilities for the surge, so a rival can't slow/
	-- knock/stun you out of the play. Gate on the server-replicated "Drifting"
	-- flag so only a mid-powerslide cast grants it (a normal nitro doesn't).
	-- Stamped on the server via Effects.grantImmunity so it replicates to every
	-- client's hostile-effect gate (Effects.isImmune).
	OnServerActivated = function(ownerId: number)
		local kart = Karts.findByOwner(ownerId)
		if not kart then return end
		if kart:GetAttribute("Drifting") == true then
			Effects.grantImmunity(kart, DRIFT_NITRO_DURATION)
		end
	end,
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
			KartAnim.stage(state, {
				name = "DriftSpin",
				duration = SPIN_DURATION,
				turns = SPIN_TURNS_BY_TIER[tier] or 5,
				dir = state.driftDir,
			})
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
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		local isSelf = Karts.isLocalActivator(ownerId)
		-- Skin overlay: Spawn stamps `Skin_NitroBoost` on the kart Model from
		-- the player's profile; the Assets calls try the skin slot first.
		local skin = Karts.getSkin(kart, "NitroBoost")

		-- One-shot ignition burst ONLY if an authored Burst asset exists -- no
		-- procedural fallback (the boost-driven pipe flames are the ignition).
		Assets.spawnVFX("NitroBoost", "Burst", workspace, body.CFrame, 1.0, skin)
		Assets.playSound("NitroBoost", "Ignite", body, if isSelf then 0.9 else 0.6, skin)

		-- Fizzle sound when the surge ends (guarded against a re-activation
		-- extending the window via the token). Match the delay to the actual
		-- boost window: a drift-nitro (fired mid-powerslide) runs the longer
		-- DRIFT_NITRO_DURATION, a normal cast BOOST_DURATION. "Drifting" is the
		-- server-replicated drift state (same signal BalloonBoost reads), so
		-- every client picks the right delay instead of fizzling ~0.6s early.
		local fizzleDelay = if kart:GetAttribute("Drifting") == true
			then DRIFT_NITRO_DURATION
			else BOOST_DURATION
		local token = Scale.nextToken(kart, TOKEN_ATTR)
		task.delay(fizzleDelay, function()
			if kart.Parent and Scale.tokenStillCurrent(kart, TOKEN_ATTR, token) and body.Parent then
				Assets.playSound("NitroBoost", "Fizzle", body, 0.4, skin)
			end
		end)
	end,
}
