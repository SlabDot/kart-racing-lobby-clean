--!strict
--@title: Abilities.MiniMode

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Scale = require(script.Parent.Util:WaitForChild("Scale"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))

local CONFIG = {
	ShrinkScale = 0.55,
	-- Garage resting idle only, not the cast: a hint that the kart shrinks, not the full effect.
	IdleScale = 0.86,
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
	Description = "Shrink down. Harder to hit, easier to slip through gaps.",
	-- Must outlast the shrink (CONFIG.Duration) so you can't recast while still mini and refresh it
	-- forever; the extra buffer is the real post-effect cooldown. Mirrors GiantMode (dur 6 / cd 20).
	Cooldown = CONFIG.Duration + 6,
	Shape = "self",

	-- Resting piece: the kart itself sits a little smaller and jiggles on the spot — the ability
	-- previewing itself at idle. MiniMode ships no prop model and its only VFX are one-shot pop
	-- bursts, so there is nothing to rest on the podium; the kart IS the piece.
	--
	-- It TEASES: shrinks down, wobbles while small, pops back, rests, repeats (kit.tease). The wobble
	-- rides the tease amplitude, so at full size the kart is still and only comes alive as it shrinks.
	-- `IdleScale` is the tease depth, well short of the full ShrinkScale the real cast applies.
	-- The marker Folder carries the piece's lifetime: clearShowpiece destroys it, which both ends the
	-- idle loop and restores the scale.
	ShowPiece = {
		build = function(kart: Model, kit: any): Instance?
			local marker = Instance.new("Folder")
			marker.Name = "MiniModeIdle"
			marker.Parent = kart

			-- The SHARED store, not the live scale: this piece is rebuilt on every garage refresh, and
			-- one landing while a preview still had the kart shrunk captured that as full size — so the
			-- next tease started from it and each press left the kart a little smaller again.
			local original = Scale.captureOriginal(kart, Scale.ORIG_ATTR)
			local applied = original
			marker.Destroying:Connect(function()
				if kart.Parent then
					kart:ScaleTo(original)
				end
			end)

			kit.idle(marker, function(t: number): CFrame
				local tease = kit.tease(t)
				local want = original * (1 - (1 - CONFIG.IdleScale) * tease)
				-- Only touch the model when the scale actually moves: ScaleTo re-lays-out every part of
				-- the kart, and the cycle spends most of its period parked at full size.
				if math.abs(want - applied) > 1e-3 then
					applied = want
					kart:ScaleTo(want)
				end
				return CFrame.new(0, math.abs(math.sin(t * 9.0)) * 0.10 * tease, 0)
					* CFrame.Angles(
						math.sin(t * 11.0) * math.rad(1.6) * tease,
						0,
						math.sin(t * 8.5) * math.rad(2.6) * tease
					)
			end)
			return marker
		end,
	},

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
