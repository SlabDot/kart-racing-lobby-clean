--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Scale = require(script.Parent.Util:WaitForChild("Scale"))

local SHRINK_SCALE = 0.55
local DURATION = 12
local TRANSITION_IN = 0.35
local TRANSITION_OUT = 0.35

-- Persisted on the model so a second activation (fired while still
-- shrunk) doesn't capture the already-shrunk scale as "original".
local ORIG_ATTR = "MiniMode_OrigScale"
-- Bumped per activation. Older restore tasks compare against this and
-- skip themselves when superseded.
local TOKEN_ATTR = "MiniMode_Token"

return {
	Id = "MiniMode",
	Name = "Mini Mode",
	Icon = "🤏",
	Description = "Shrinks the kart, rider, and hitbox — harder to hit, easier to slip through gaps.",
	Cooldown = 1.0,
	Apply = function(state: Types.KartState)
		-- Server confirmed: tell the driver's integrator to use a
		-- shrunk hitbox + RestingYOffset for DURATION seconds. The Until
		-- timestamp lets Integrator.step auto-clear without a restore RPC.
		state.hitboxScale = SHRINK_SCALE
		state.hitboxScaleUntil = os.clock() + DURATION
	end,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		if not kart or not kart.PrimaryPart then return end

		local character = Karts.getRiderCharacter(ownerId)

		local kartOriginal = Scale.captureOriginal(kart, ORIG_ATTR)
		local charOriginal: number? = nil
		if character and character.PrimaryPart then
			charOriginal = Scale.captureOriginal(character, ORIG_ATTR)
		end

		local kartToken = Scale.nextToken(kart, TOKEN_ATTR)
		local charToken: number? = if character then Scale.nextToken(character, TOKEN_ATTR) else nil

		-- Animated shrink in parallel for kart + character.
		task.spawn(Scale.tween, kart, kart:GetScale(), kartOriginal * SHRINK_SCALE, TRANSITION_IN)
		if character and character.PrimaryPart and charOriginal then
			task.spawn(Scale.tween, character, character:GetScale(), charOriginal * SHRINK_SCALE, TRANSITION_IN)
		end

		-- Begin un-shrink slightly before the hitbox auto-clears so the
		-- visual finishes at full size right as the integrator resets.
		task.delay(DURATION - TRANSITION_OUT, function()
			if kart.Parent and Scale.tokenStillCurrent(kart, TOKEN_ATTR, kartToken) then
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
		end)
	end,
}
