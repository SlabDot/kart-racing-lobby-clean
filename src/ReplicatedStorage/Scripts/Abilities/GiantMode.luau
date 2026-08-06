--!strict
--@title: Abilities.GiantMode

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Scale = require(script.Parent.Util:WaitForChild("Scale"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))

local CONFIG = {
	GiantScale = 1.8,
	-- Garage resting idle only, not the cast: a hint that the kart swells, not the full 1.8.
	IdleScale = 1.22,
	Duration = 6,
	TransitionIn = 0.3,
	TransitionOut = 0.35,
	BoostMagnitude = 14,
	PushRadiusStuds = 13,
	PushOutStudsSec = 115,
	PushUpStudsSec = 46,
	PushIntervalSec = 0.6,
}

local ORIG_ATTR = Scale.ORIG_ATTR
local TOKEN_ATTR = Scale.TOKEN_ATTR

local GIANT_SCALE = CONFIG.GiantScale
local DURATION = CONFIG.Duration
local TRANSITION_IN = CONFIG.TransitionIn
local TRANSITION_OUT = CONFIG.TransitionOut

-- Runs on every NON-giant client; flings its own kart when the giant overlaps it
-- (victim-authoritative, can't be a Runtime primitive). The giant drives through teammates.
local function startPushWatcher(giantOwnerId: number)
	local lp = Players.LocalPlayer
	if not lp or lp.UserId == giantOwnerId then return end
	if Karts.isFriendly(giantOwnerId, Karts.findByOwner(lp.UserId)) then return end

	local scope = Scope.new()
	local t = 0
	local nextPush = 0
	-- Proximity/overlap check rate. Was 4 kart lookups EVERY frame while out of range; 15 Hz still
	-- catches an overlap promptly for a push-on-contact.
	local CHECK_INTERVAL = 1 / 15
	local checkAccum = CHECK_INTERVAL
	scope:Connect(RunService.Heartbeat, function(dt: number)
		t += dt
		if t < nextPush then return end
		checkAccum += dt
		if checkAccum < CHECK_INTERVAL then return end
		checkAccum = 0
		local giant = Karts.findByOwner(giantOwnerId)
		local giantBody = Karts.getBody(giant)
		local myKart = Karts.findByOwner(lp.UserId)
		local myBody = Karts.getBody(myKart)
		if not (giantBody and myKart and myBody) then return end

		local away = (Karts.getPos(myKart) or myBody.Position) - (Karts.getPos(giant) or giantBody.Position)
		local flat = Vector3.new(away.X, 0, away.Z)
		if flat.Magnitude <= CONFIG.PushRadiusStuds * GIANT_SCALE then
			nextPush = t + CONFIG.PushIntervalSec
			local dir = if flat.Magnitude > 1e-3 then flat else Vector3.new(1, 0, 0)
			Effects.fling(myKart :: Model, dir, CONFIG.PushOutStudsSec, CONFIG.PushUpStudsSec)
		end
	end)
	scope:CleanAfter(DURATION + 0.5)
end

return Runtime.compile({
	Id = "GiantMode",
	Name = "Giant Mode",
	Icon = "🦣",
	Image = "rbxassetid://106422684546077",
	Description = "Grow huge. You get faster and bulldoze anything you hit.",
	Cooldown = 20.0,
	Shape = "self",
	-- Bulldozing is the whole ability, so the window is unconditional and runs its full duration.
	RamWindow = { Duration = DURATION },

	-- Resting piece: the mirror of MiniMode's — the kart swells a little, rumbles while big, settles
	-- back, rests, repeats. GiantMode ships no prop model and its only VFX are one-shot pops, so the
	-- kart is the piece. `IdleScale` is a tease well short of the real GiantScale: 1.8 on the podium
	-- would crowd the neighbouring pads.
	--
	-- Slower and heavier than Mini's jitter on purpose — a giant should feel like it has weight.
	ShowPiece = {
		build = function(kart: Model, kit: any): Instance?
			local marker = Instance.new("Folder")
			marker.Name = "GiantModeIdle"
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
				local want = original * (1 + (CONFIG.IdleScale - 1) * tease)
				-- ScaleTo re-lays-out every part, and the cycle rests at full size most of its period.
				if math.abs(want - applied) > 1e-3 then
					applied = want
					kart:ScaleTo(want)
				end
				return CFrame.new(0, math.abs(math.sin(t * 2.6)) * 0.12 * tease, 0)
					* CFrame.Angles(
						math.sin(t * 3.4) * math.rad(1.1) * tease,
						0,
						math.sin(t * 2.9) * math.rad(1.8) * tease
					)
			end)
			return marker
		end,
	},

	Preview = function(kart, kit, ctx)
		-- Mirrors OnActivated: pop + Grow as it swells to giant size, hold, then a SECOND pop + Shrink
		-- as it snaps back to normal (the shrink beat the old preview skipped).
		local GROW, HOLD = 0.3, 1.4
		kit.sound("Grow", 0.85)
		kit.vfx("PopUp", "center")
		kit.scale(GIANT_SCALE, GROW, HOLD)
		kit.shake(3, 0.35)
		-- a small upward surge as it swells so it reads as "growing up", not just inflating in place
		kit.anim(GROW + 0.1, function(_, el)
			local a = math.min(el / (GROW + 0.1), 1)
			return CFrame.new(0, math.sin(a * math.pi) * 2.5, 0)
		end)
		task.delay(GROW + HOLD, function()
			kit.vfx("PopUp", "center")
			kit.sound("Shrink", 0.6)
			kit.shake(2, 0.3)
		end)
	end,

	Steps = {
		{
			prim = "apply",
			on = "driver",
			fn = function(state: Types.KartState)
				state.hitboxScale = GIANT_SCALE
				state.hitboxScaleUntil = os.clock() + DURATION
				-- ramUntil is consumed cross-client, so it uses the SHARED server clock.
				state.ramUntil = workspace:GetServerTimeNow() + DURATION
				state.cameraGiantUntil = os.clock() + DURATION
			end,
		},
		{ prim = "effect", on = "server", kind = "boost", magnitude = CONFIG.BoostMagnitude, duration = DURATION },
	},

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		if not kart or not kart.PrimaryPart then return end

		local body = Karts.getBody(kart)
		local character = Karts.getRiderCharacter(ownerId)
		local skin = Karts.getSkin(kart, "GiantMode")

		local kartOriginal = Scale.captureOriginal(kart, ORIG_ATTR)
		local charOriginal: number? = nil
		if character and character.PrimaryPart then
			charOriginal = Scale.captureOriginal(character, ORIG_ATTR)
		end

		local kartToken = Scale.nextToken(kart, TOKEN_ATTR)
		local charToken: number? = if character then Scale.nextToken(character, TOKEN_ATTR) else nil

		if body then
			Assets.burstVFX("GiantMode", "PopUp", Karts.getCFrame(kart) or body.CFrame, skin)
			Assets.playSound("GiantMode", "Grow", body, 0.8, skin)
		end

		task.spawn(Scale.tween, kart, kart:GetScale(), kartOriginal * GIANT_SCALE, TRANSITION_IN)
		if character and character.PrimaryPart and charOriginal then
			task.spawn(Scale.tween, character, character:GetScale(), charOriginal * GIANT_SCALE, TRANSITION_IN)
		end

		startPushWatcher(ownerId)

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
				Assets.burstVFX("GiantMode", "PopUp", Karts.getCFrame(kart) or now.CFrame, skin)
				Assets.playSound("GiantMode", "Shrink", now, 0.6, skin)
			end)
		end)
	end,
})
