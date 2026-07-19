--!strict
--@title: Abilities.MiniMode

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Scale = require(script.Parent.Util:WaitForChild("Scale"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))

local CONFIG = {
	ShrinkScale = 0.55,
	Duration = 12,
	TransitionIn = 0.35,
	TransitionOut = 0.35,
}

local SHRINK_SCALE = CONFIG.ShrinkScale
local DURATION = CONFIG.Duration
local TRANSITION_IN = CONFIG.TransitionIn
local TRANSITION_OUT = CONFIG.TransitionOut

local ORIG_ATTR = Scale.ORIG_ATTR
local TOKEN_ATTR = Scale.TOKEN_ATTR

return Runtime.compile({
	Id = "MiniMode",
	Name = "Mini Mode",
	Icon = "🤏",
	Image = "rbxassetid://115180367627456",
	Description = "Shrinks the kart, rider, and hitbox — harder to hit, easier to slip through gaps.",
	-- Must outlast the shrink (CONFIG.Duration) so you can't recast while still mini and refresh it
	-- forever; the extra buffer is the real post-effect cooldown. Mirrors GiantMode (dur 6 / cd 20).
	Cooldown = CONFIG.Duration + 6,
	Shape = "self",

	Preview = function(kart, kit, ctx)
		kit.hop(2, 0.16)
		task.delay(0.1, function()
			kit.scale(SHRINK_SCALE, 0.16, 1.6)
			kit.sound("Shrink", 0.7)
			kit.vfx("PopUp", "center")
		end)
		task.delay(0.18, function()
			kit.wobble(16, 1.2)
		end)
	end,

	Steps = {
		-- The Until timestamp lets Integrator.step auto-clear without a restore RPC.
		{
			prim = "apply",
			on = "driver",
			fn = function(state: Types.KartState)
				state.hitboxScale = SHRINK_SCALE
				state.hitboxScaleUntil = os.clock() + DURATION
			end,
		},
	},

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		if not kart or not kart.PrimaryPart then return end

		local body = Karts.getBody(kart)
		local character = Karts.getRiderCharacter(ownerId)
		local skin = Karts.getSkin(kart, "MiniMode")

		local kartOriginal = Scale.captureOriginal(kart, ORIG_ATTR)
		local charOriginal: number? = nil
		if character and character.PrimaryPart then
			charOriginal = Scale.captureOriginal(character, ORIG_ATTR)
		end

		local kartToken = Scale.nextToken(kart, TOKEN_ATTR)
		local charToken: number? = if character then Scale.nextToken(character, TOKEN_ATTR) else nil

		if body then
			Assets.burstVFX("MiniMode", "PopUp", Karts.getCFrame(kart) or body.CFrame, skin)
			Assets.playSound("MiniMode", "Shrink", body, 0.7, skin)
		end

		task.spawn(Scale.tween, kart, kart:GetScale(), kartOriginal * SHRINK_SCALE, TRANSITION_IN)
		if character and character.PrimaryPart and charOriginal then
			task.spawn(Scale.tween, character, character:GetScale(), charOriginal * SHRINK_SCALE, TRANSITION_IN)
		end

		task.delay(DURATION - TRANSITION_OUT, function()
			local kartCurrent = kart.Parent and Scale.tokenStillCurrent(kart, TOKEN_ATTR, kartToken)
			if kartCurrent then
				task.spawn(Scale.tween, kart, kart:GetScale(), kartOriginal, TRANSITION_OUT)
			end
			local nowChar = Karts.getRiderCharacter(ownerId)
			if nowChar == character
				and character
				and character.Parent
				and character.PrimaryPart
				and charOriginal
				and charToken
				and Scale.tokenStillCurrent(character, TOKEN_ATTR, charToken)
			then
				task.spawn(Scale.tween, character, character:GetScale(), charOriginal, TRANSITION_OUT)
			end

			task.delay(TRANSITION_OUT, function()
				local now = Karts.getBody(kart)
				if not now then return end
				Assets.burstVFX("MiniMode", "PopUp", Karts.getCFrame(kart) or now.CFrame, skin)
				Assets.playSound("MiniMode", "Grow", now, 0.7, skin)
			end)
		end)
	end,
})
