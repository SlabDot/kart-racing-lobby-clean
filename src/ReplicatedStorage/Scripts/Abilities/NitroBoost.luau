--!strict
--@title: Abilities.NitroBoost

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))
local KartAnim = require(script.Parent.Parent.Kart:WaitForChild("KartAnim"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Scale = require(script.Parent.Util:WaitForChild("Scale"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))

local BOOST_MAGNITUDE = 52
local BOOST_DURATION = 2.0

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
	Description = "A long surge of acceleration + top speed, flames building red to blue.",
	Cooldown = 14.0,
	Shape = "self",

	Preview = function(kart, kit, ctx)
		-- ANTICIPATION: rev up — squat back on the rear, engine whining to ignite.
		kit.lean(-7, 0, 0.08, 0.02)
		kit.sound("Ignite", 0.9)

		-- ACTION: real nitro flames light off BOTH exhaust pipes (exactly like NitroFlames in-game)
		-- and the kart LURCHES forward, vibrating from the speed.
		task.delay(0.18, function()
			if not kit.mount("DefaultNitro", { "PipeLeft", "PipeRight" }, 2.0) then
				kit.burst(Color3.fromRGB(255, 90, 30), 16, { spread = Vector2.new(20, 20) })
			end
			kit.anim(0.9, function(a)
				local fwd = math.rad(8) * math.sin(a * math.pi)
				local vib = (1 - a) * 0.35
				return CFrame.Angles(fwd, 0, 0) * CFrame.new((math.random() - 0.5) * vib, 0, 0)
			end)
		end)

		-- REACTION: surge spends out — flames sputter, kart settles back level.
		task.delay(BOOST_DURATION, function()
			kit.sound("Fizzle", 0.4)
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

		Assets.spawnVFX("NitroBoost", "Burst", workspace, body.CFrame, 1.0, skin)
		Assets.playSound("NitroBoost", "Ignite", body, if isSelf then 0.9 else 0.6, skin)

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
})
