--!strict
--@title: Abilities.Invisibility

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local TweenService = game:GetService("TweenService")
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))

local ABILITY_ID = "Invisibility"

local CONFIG = {
	Duration = 12.0,
	SelfTarget = 0.62, -- stay faintly visible so you can still steer
	OpponentTarget = 1.0,
	HideTime = 0.35,
	RevealTime = 0.4,
}

local DURATION = CONFIG.Duration
local SELF_TARGET = CONFIG.SelfTarget
local OPPONENT_TARGET = CONFIG.OpponentTarget
local HIDE_TIME = CONFIG.HideTime
local REVEAL_TIME = CONFIG.RevealTime

local ORIG_ATTR = "Invisibility_Orig"
local TOKEN_ATTR = "Invisibility_Token"
local CLOAK_ATTR = "Effect_Cloak_Until"

local FADE_OUT = TweenInfo.new(HIDE_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local FADE_IN = TweenInfo.new(REVEAL_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)

local function isFadeable(inst: Instance): boolean
	return inst:IsA("BasePart") or inst:IsA("Decal") or inst:IsA("Texture")
end

local function isEmitter(inst: Instance): boolean
	return inst:IsA("ParticleEmitter") or inst:IsA("Beam") or inst:IsA("Trail") or inst:IsA("Light")
end

local function fadeInst(inst: Instance, target: number, tween: TweenInfo)
	if not isFadeable(inst) then return end
	if inst:GetAttribute(ORIG_ATTR) == nil then
		inst:SetAttribute(ORIG_ATTR, (inst :: any).Transparency)
	end
	local goal = math.max((inst :: any).Transparency, target)
	TweenService:Create(inst, tween, { Transparency = goal }):Play()
end

local function restoreInst(inst: Instance, tween: TweenInfo)
	local orig = inst:GetAttribute(ORIG_ATTR)
	if typeof(orig) == "number" then
		TweenService:Create(inst, tween, { Transparency = orig }):Play()
		inst:SetAttribute(ORIG_ATTR, nil)
	end
end

local function fadeModel(model: Model, target: number, tween: TweenInfo)
	for _, d in model:GetDescendants() do
		fadeInst(d, target, tween)
	end
end

local function restoreModel(model: Model, tween: TweenInfo)
	for _, d in model:GetDescendants() do
		restoreInst(d, tween)
	end
end

local function setEmitters(model: Model, enabled: boolean, store: { [Instance]: boolean })
	for _, d in model:GetDescendants() do
		if isEmitter(d) then
			if store[d] == nil then
				store[d] = (d :: any).Enabled
			end
			(d :: any).Enabled = enabled
		end
	end
end

local function restoreEmitters(store: { [Instance]: boolean })
	for inst, wasEnabled in store do
		if inst.Parent then
			(inst :: any).Enabled = wasEnabled
		end
	end
end

local function nextToken(inst: Instance): number
	local cur = inst:GetAttribute(TOKEN_ATTR)
	local n = (if typeof(cur) == "number" then cur else 0) + 1
	inst:SetAttribute(TOKEN_ATTR, n)
	return n
end

local function tokenStillCurrent(inst: Instance, token: number): boolean
	return inst:GetAttribute(TOKEN_ATTR) == token
end

local function cloakRemaining(kart: Model): number
	local until_ = kart:GetAttribute(CLOAK_ATTR)
	if typeof(until_) == "number" then
		return math.max(0, until_ - workspace:GetServerTimeNow())
	end
	return DURATION
end

return Runtime.compile({
	Id = "Invisibility",
	Name = "Invisibility",
	Icon = "👻",
	Image = "rbxassetid://127092592467910",
	Description = "Cloak for 12s: opponents can't see OR target you. You stay faintly visible so you can still steer.",
	Cooldown = 22.0,
	Shape = "self",

	Preview = function(kart, kit, ctx)
		-- Mirrors OnActivated: a PopUp burst + Vanish sound as it cloaks (fades to a ghost), holds
		-- cloaked, then a PopUp burst + Reappear sound as it fades back. The old preview fired a
		-- non-existent "PopDown" VFX on the vanish — the in-game cloak uses PopUp for BOTH beats.
		local FADE, HOLD = 0.4, 1.2
		kit.wobble(4, 0.35)
		kit.sound("Vanish", 0.6)
		kit.vfx("PopUp", "center")
		kit.fade(0.95, FADE, HOLD)
		task.delay(FADE + HOLD, function()
			kit.sound("Reappear", 0.7)
			kit.vfx("PopUp", "center")
			kit.hop(3, 0.3)
		end)
	end,

	Steps = {
		-- Replicates so opponents' targeting skips the kart and CollisionFX stays silent.
		{ prim = "effect", on = "server", kind = "cloak", duration = DURATION },
	},

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		if not kart then return end
		local body = Karts.getBody(kart)
		local isSelf = Karts.isLocalActivator(ownerId)
		local character = Karts.getRiderCharacter(ownerId)
		local skinId = Karts.getSkin(kart, ABILITY_ID)

		if body then
			Assets.burstVFX(ABILITY_ID, "PopUp", Karts.getCFrame(kart) or body.CFrame, skinId)
			Assets.playSound(ABILITY_ID, "Vanish", body, 0.6, skinId)
		end

		local target = if isSelf then SELF_TARGET else OPPONENT_TARGET

		fadeModel(kart, target, FADE_OUT)
		local kartToken = nextToken(kart)
		if character then
			fadeModel(character, target, FADE_OUT)
		end
		local charToken: number? = if character then nextToken(character) else nil

		local emitterStore: { [Instance]: boolean } = {}

		-- For opponents, kill the emitters so a leftover trail can't reveal the kart.
		if not isSelf then
			task.delay(HIDE_TIME, function()
				if not tokenStillCurrent(kart, kartToken) then return end
				setEmitters(kart, false, emitterStore)
				if character then
					setEmitters(character, false, emitterStore)
				end
			end)
		end

		local addedConn = kart.DescendantAdded:Connect(function(d)
			if not tokenStillCurrent(kart, kartToken) then return end
			if isFadeable(d) then
				fadeInst(d, target, FADE_OUT)
			elseif (not isSelf) and isEmitter(d) then
				if emitterStore[d] == nil then
					emitterStore[d] = (d :: any).Enabled
				end
				(d :: any).Enabled = false
			end
		end)

		task.delay(cloakRemaining(kart), function()
			addedConn:Disconnect()
			local reappearPos: Vector3? = if body and body.Parent then Karts.getPos(kart) else nil

			if kart.Parent and tokenStillCurrent(kart, kartToken) then
				restoreEmitters(emitterStore)
				restoreModel(kart, FADE_IN)
			end
			if character and character.Parent and charToken and tokenStillCurrent(character, charToken) then
				restoreModel(character, FADE_IN)
			end

			if reappearPos then
				Assets.burstVFX(ABILITY_ID, "PopUp", CFrame.new(reappearPos), skinId)
				if body and body.Parent then
					Assets.playSound(ABILITY_ID, "Reappear", body, 0.7, skinId)
				end
			end
		end)
	end,
})
