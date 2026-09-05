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

-- The drift combo already rides the drift top-speed bonus and keeps its earned sustain, so its
-- magnitude stacks on top of both, and stays UNDER a plain nitro to pay for that.
local DRIFT_NITRO_MAG_BASE = 40
local DRIFT_NITRO_MAG_PER_TIER = 5
local DRIFT_NITRO_DURATION = 2.6
-- Kept just under DRIFT_NITRO_DURATION so the pirouette lands before the boost/ram window
-- closes. Turns scale with it, so a longer spin is MORE rotation, not slower rotation.
local SPIN_DURATION = 2.4
local SPIN_TURNS_BY_TIER: { [number]: number } = { [0] = 8, [1] = 9, [2] = 12, [3] = 15 }

local TOKEN_ATTR = "NitroBoost_Token"

-- FLAME COLOUR SCHEMES. The authored pack is a single flat colour across all 23 emitters, so a skin
-- is just a colour — `to` adds a ramp across each particle's life for the sweeping ones. Recolouring
-- one shared pack beats storing a near-identical copy per skin: retuning is an RGB edit here, it
-- diffs in review, and there are no baked duplicates to regenerate.
--
-- An AUTHORED pack still wins: NitroFlames looks for VFX/<SkinId> first and only falls back to
-- tinting DefaultNitro, so a hand-made pack (NitroBoost_Blue) is untouched by any of this.
-- Each entry is a RAMP spread across the particle's life: core -> mid -> tip, the way real flame
-- grades from its hottest point out to the smoke. Two stops or three, whatever the look needs.
--
-- STAGED, NOT OFFERED: only NitroBoost_Blue is currently listed in AbilitySkinConfig, so none of
-- these can be equipped today — the ramps are kept ready so re-listing a skin is a one-line config
-- change. A player who equipped one before it was pulled still renders it (the stamp lives in saved
-- data and isn't re-validated); that's deliberate, and it means they get it back cleanly.
local FLAME_PALETTE: { [string]: { Color3 } } = {
	-- hot core                          mid                                 tip
	NitroBoost_Toxic = {
		Color3.fromRGB(214, 255, 92), Color3.fromRGB(78, 224, 46), Color3.fromRGB(12, 110, 58),
	},
	-- No yellow at all, and it chars to near-black: a pale-into-orange ramp just reads as the stock
	-- flame, since DefaultNitro is already (249,83,27).
	NitroBoost_Inferno = {
		Color3.fromRGB(255, 36, 28), Color3.fromRGB(158, 0, 22), Color3.fromRGB(34, 0, 6),
	},
	NitroBoost_Frost = {
		Color3.fromRGB(236, 253, 255), Color3.fromRGB(122, 221, 255), Color3.fromRGB(36, 108, 222),
	},
	NitroBoost_Plasma = {
		Color3.fromRGB(255, 186, 252), Color3.fromRGB(226, 0, 240), Color3.fromRGB(88, 0, 176),
	},
	NitroBoost_Gold = {
		Color3.fromRGB(255, 246, 194), Color3.fromRGB(255, 182, 0), Color3.fromRGB(176, 88, 0),
	},
	NitroBoost_Void = {
		Color3.fromRGB(166, 64, 255), Color3.fromRGB(72, 0, 142), Color3.fromRGB(16, 0, 32),
	},
	NitroBoost_Aurora = {
		Color3.fromRGB(64, 255, 142), Color3.fromRGB(0, 220, 255), Color3.fromRGB(222, 62, 255),
	},
	-- The full band, not a 3-stop approximation: every particle runs the whole rainbow across its
	-- life, so the trail reads as bands of colour rather than one shifting wash. Stops short of
	-- wrapping back to red on purpose — a full 360 turn would end where it started and read as static.
	NitroBoost_Spectrum = {
		Color3.fromRGB(255, 0, 0), -- red
		Color3.fromRGB(255, 132, 0), -- orange
		Color3.fromRGB(255, 238, 0), -- yellow
		Color3.fromRGB(38, 255, 0), -- green
		Color3.fromRGB(0, 229, 255), -- cyan
		Color3.fromRGB(0, 76, 255), -- blue
		Color3.fromRGB(160, 0, 255), -- violet
		Color3.fromRGB(255, 0, 187), -- magenta
	},
}

-- PlaybackSpeed per skin, applied to Turbo + Turbo Fizz. A skin with no authored Sounds folder
-- inherits the stock turbo (see docs/ability-sounds.md); pitching it is what makes a colder flame
-- sound colder without a second asset. Also shortens the clip, which is harmless -- the boost
-- Stop()s it at BOOST_DURATION anyway.
local SKIN_PITCH: { [string]: number } = {
	NitroBoost_Blue = 1.18,
}

local function skinPitch(skinId: string?): number?
	return if skinId then SKIN_PITCH[skinId] else nil
end

local function pitchSound(sound: Sound?, pitch: number?)
	if sound and pitch then
		sound.PlaybackSpeed = pitch
	end
end

-- Which VFX part to mount and how to tint it, for an equipped skin. Shared by the in-game
-- NitroFlames controller and the garage Preview so the two can never drift apart.
local function resolveFlames(skinId: string?): (string, { Color3 }?)
	if skinId and #skinId > 0 and Assets.has("NitroBoost", "VFX/" .. skinId) then
		return skinId, nil -- authored pack: use it as-is
	end
	return "DefaultNitro", if skinId then FLAME_PALETTE[skinId] else nil
end

return Runtime.compile({
	Id = "NitroBoost",
	Name = "Nitro",
	Icon = "🚀",
	Image = "rbxassetid://117480413760370",
	Description = "Activates a nitro boost that greatly increases your speed for a few seconds, helping you catch up or pull ahead.",
	Cooldown = 23.0,
	-- The ram only comes with the drift combo, so the server grants it only when its own copy of the
	-- kart's drift state agrees -- matching the `state.drift` branch in the apply step below.
	RamWindow = { Duration = DRIFT_NITRO_DURATION, RequiresDrift = true },
	-- Exposed so the in-game NitroFlames controller reads the same schemes the Preview does.
	-- `Config` is the one field Runtime.compile carries through to the compiled ability.
	Config = { FlamePalette = FLAME_PALETTE },
	Shape = "self",

	-- Resting piece: idle flames burning at both exhausts. NitroBoost ships no prop model — its whole
	-- identity, and every one of its skins, is the flame COLOUR — so the flames themselves are the
	-- piece, and browsing the roster answers "what do mine look like?" without pressing PREVIEW.
	-- Resolved through the same resolveFlames the in-game NitroFlames and the Preview use, so an
	-- authored pack (NitroBoost_Blue) and a palette tint both land here for free.
	-- Scaled well down: at full size this is a 3-second turbo, and a resting kart should idle, not launch.
	ShowPiece = {
		build = function(kart: Model, kit: any): Instance?
			local vfxName, tint = resolveFlames(Karts.getSkin(kart, "NitroBoost"))
			return kit.mountPiece(vfxName, { "PipeLeft", "PipeRight" }, true, tint, 0.45)
		end,
	},

	Preview = function(kart, kit, ctx)
		local DUR = BOOST_DURATION -- full turbo lasts the length of the Turbo sound (3s)

		local pitch = skinPitch(Karts.getSkin(kart, "NitroBoost"))

		-- ANTICIPATION: rev up — squat back on the rear, engine whining to ignite.
		kit.lean(-7, 0, 0.08, 0.02)
		kit.sound("Turbo", 0.9, pitch)

		-- ACTION: nitro flames light off BOTH exhaust pipes (like NitroFlames in-game); the kart lunges
		-- forward and holds a vibrating high-speed pose for the whole turbo.
		-- Same resolution the in-game NitroFlames uses: authored pack if the skin has one, else the
		-- shared pack tinted by the skin's palette. Hardcoding "DefaultNitro" here meant the garage
		-- always previewed orange no matter what was equipped.
		local vfxName, tint = resolveFlames(Karts.getSkin(kart, "NitroBoost"))

		task.delay(0.18, function()
			local d = DUR - 0.18
			kit.mount(vfxName, { "PipeLeft", "PipeRight" }, d, true, tint) -- aimRear: fire out the exhaust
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
			kit.sound("Turbo Fizz", 0.5, pitch)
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
					local tier = math.clamp(state.driftTier or 0, 0, 4)
					local mag = DRIFT_NITRO_MAG_BASE + DRIFT_NITRO_MAG_PER_TIER * tier
					if mag > state.boostMagnitude then
						state.boostMagnitude = mag
						state.boostCapOnly = false
					end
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
					if BOOST_MAGNITUDE > state.boostMagnitude then
						state.boostMagnitude = BOOST_MAGNITUDE
						state.boostCapOnly = false
					end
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
		local pitch = skinPitch(skin)
		local turboSound = Assets.playSound("NitroBoost", "Turbo", body, if isSelf then 0.5 else 0.35, skin)
		pitchSound(turboSound, pitch)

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
				local fizz = Assets.playSound("NitroBoost", "Turbo Fizz", body, 0.18, skin)
				pitchSound(fizz, pitch)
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
