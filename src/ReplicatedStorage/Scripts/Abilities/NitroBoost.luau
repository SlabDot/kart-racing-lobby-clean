--!strict
--@title: Abilities.NitroBoost

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))
local KartAnim = require(script.Parent.Parent.Kart:WaitForChild("KartAnim"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Scale = require(script.Parent.Util:WaitForChild("Scale"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))

local BOOST_MAGNITUDE = 52
local BOOST_DURATION = 3.0 -- matches the Turbo sound length so flames + boost + sound end together

local DRIFT_NITRO_MAG_BASE = 66
local DRIFT_NITRO_MAG_PER_TIER = 18
local DRIFT_NITRO_DURATION = 2.6
local SPIN_DURATION = 1.6
local SPIN_TURNS_BY_TIER: { [number]: number } = { [0] = 5, [1] = 6, [2] = 8, [3] = 10 }

local TOKEN_ATTR = "NitroBoost_Token"

return Runtime.compile({
	Id = "NitroBoost",
	Name = "Nitro Boost",
	Icon = "🚀",
	Image = "rbxassetid://117480413760370",
	Description = "A long surge of acceleration + top speed, flames building red to blue.",
	Cooldown = 16.0,
	Shape = "self",

	Preview = function(kart, kit, ctx)
		local DUR = BOOST_DURATION -- full turbo lasts the length of the Turbo sound (3s)

		-- ANTICIPATION: rev up — squat back on the rear, engine whining to ignite.
		kit.lean(-7, 0, 0.08, 0.02)
		kit.sound("Turbo", 0.9)

		-- ACTION: nitro flames light off BOTH exhaust pipes (like NitroFlames in-game); the kart lunges
		-- forward and holds a vibrating high-speed pose for the whole turbo.
		task.delay(0.18, function()
			local d = DUR - 0.18
			kit.mount("DefaultNitro", { "PipeLeft", "PipeRight" }, d, true) -- aimRear: fire out the exhaust
			kit.anim(d, function(_, el)
				-- ease the forward lunge IN, hold the leaned + vibrating pose through the turbo, ease OUT.
				local up
				if el < 0.3 then
					up = el / 0.3
				elseif el < d - 0.4 then
					up = 1
				else
					up = math.max(0, 1 - (el - (d - 0.4)) / 0.4)
				end
				up = up * up * (3 - 2 * up)
				local lunge = -3 * up -- forward along the FORE-AFT axis (Z), not lateral
				local nose = math.rad(7) * up
				local vib = (math.random() - 0.5) * 0.3 * up
				return CFrame.Angles(nose, 0, 0) * CFrame.new(0, 0, lunge + vib)
			end)
		end)

		-- REACTION: turbo spends out — fizzle + settle back level.
		task.delay(DUR, function()
			kit.sound("Turbo Fizz", 0.5)
			kit.lean(2, 0, 0.25, 0)
		end)
	end,

	Steps = {
		-- must go through predicted KartState so NitroFlames lights off boostTimer
		{
			prim = "apply",
			on = "driver",
			fn = function(state: Types.KartState)
				if state.drift and state.driftDir ~= 0 then
					local tier = math.clamp(state.driftTier or 0, 0, 3)
					local mag = DRIFT_NITRO_MAG_BASE + DRIFT_NITRO_MAG_PER_TIER * tier
					if mag > state.boostMagnitude then state.boostMagnitude = mag end
					if DRIFT_NITRO_DURATION > state.boostTimer then state.boostTimer = DRIFT_NITRO_DURATION end
					KartAnim.stage(state, {
						name = "DriftSpin",
						duration = SPIN_DURATION,
						turns = SPIN_TURNS_BY_TIER[tier] or 5,
						dir = state.driftDir,
					})
					-- cross-client: use shared server clock
					state.ramUntil = workspace:GetServerTimeNow() + DRIFT_NITRO_DURATION
				else
					if BOOST_MAGNITUDE > state.boostMagnitude then state.boostMagnitude = BOOST_MAGNITUDE end
					if BOOST_DURATION > state.boostTimer then state.boostTimer = BOOST_DURATION end
				end
			end,
		},
	},

	-- drift-nitro immunity gates on the replicated "Drifting" attribute, so it can't be a plain step
	OnServerActivated = function(ownerId: number)
		local kart = Karts.findByOwner(ownerId)
		if not kart then return end
		if kart:GetAttribute("Drifting") == true then
			Effects.grantImmunity(kart, DRIFT_NITRO_DURATION)
		end
	end,

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		local isSelf = Karts.isLocalActivator(ownerId)
		local skin = Karts.getSkin(kart, "NitroBoost")

		Assets.spawnVFX("NitroBoost", "Burst", MatchScene.localVfxParent(), Karts.getCFrame(kart) or body.CFrame, 1.0, skin)
		local turboSound = Assets.playSound("NitroBoost", "Turbo", body, if isSelf then 0.9 else 0.6, skin)

		local fizzleDelay = if kart:GetAttribute("Drifting") == true
			then DRIFT_NITRO_DURATION
			else BOOST_DURATION
		local token = Scale.nextToken(kart, TOKEN_ATTR)
		task.delay(fizzleDelay, function()
			-- Cut the turbo loop when the boost ends: the Turbo sound is longer than the boost (and a
			-- drift-nitro is shorter still), so left alone it'd drone on after the ability finishes.
			if turboSound and turboSound.Parent then
				turboSound:Stop()
				turboSound:Destroy()
			end
			if kart.Parent and Scale.tokenStillCurrent(kart, TOKEN_ATTR, token) and body.Parent then
				-- Quiet + clipped fizzle: a brief spend-out cue, not a second of tail after the boost ends.
				local fizz = Assets.playSound("NitroBoost", "Turbo Fizz", body, 0.3, skin)
				if fizz then
					task.delay(0.45, function()
						if fizz.Parent then
							fizz:Stop()
							fizz:Destroy()
						end
					end)
				end
			end
		end)
	end,
})
