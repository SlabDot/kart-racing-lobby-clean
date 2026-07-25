--!strict
--@title: Abilities.Invisibility

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local TweenService = game:GetService("TweenService")
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local BodyRestore = require(script.Parent.Util:WaitForChild("BodyRestore"))

local ABILITY_ID = "Invisibility"

local CONFIG = {
	Duration = 12.0,
	SelfTarget = 0.62, -- stay faintly visible so you can still steer
	-- Garage resting idle only: how far the podium kart ghosts on each tease. FULLY gone, not a
	-- part-way ghost — a kart is many nested parts, so any middling transparency lets you see the
	-- chassis, seat and wheel innards through the shell, and the stacked translucent layers read as
	-- mud. Vanishing completely has no inside to show.
	IdleFade = 1.0,
	-- ...and the muddy pass-through is crossed quickly, with most of the beat spent fully cloaked.
	IdleIn = 0.2,
	IdleHold = 0.55,
	IdleOut = 0.26,
	OpponentTarget = 1.0,
	HideTime = 0.35,
	RevealTime = 0.4,
}

local DURATION = CONFIG.Duration
local SELF_TARGET = CONFIG.SelfTarget
local OPPONENT_TARGET = CONFIG.OpponentTarget
local HIDE_TIME = CONFIG.HideTime
local REVEAL_TIME = CONFIG.RevealTime

local ORIG_ATTR = BodyRestore.TRANSPARENCY_ORIG_ATTR
local TOKEN_ATTR = BodyRestore.TRANSPARENCY_TOKEN_ATTR
local CLOAK_ATTR = "Effect_Cloak_Until"

local FADE_OUT = TweenInfo.new(HIDE_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local FADE_IN = TweenInfo.new(REVEAL_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)

local isFadeable = BodyRestore.isFadeable
local isEmitter = BodyRestore.isEmitter

local function fadeInst(inst: Instance, target: number, tween: TweenInfo)
	if not isFadeable(inst) then return end
	BodyRestore.rememberTransparency(inst)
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
		if isEmitter(d) then
			local wasEnabled = d:GetAttribute(BodyRestore.ENABLED_ORIG_ATTR)
			if typeof(wasEnabled) == "boolean" then
				(d :: any).Enabled = wasEnabled
				d:SetAttribute(BodyRestore.ENABLED_ORIG_ATTR, nil)
			end
		end
	end
end

-- Originals go on the emitters themselves rather than into a closure table: a closure dies with the
-- restore task, and a cloak whose restore was skipped (kart despawned, token superseded) then left
-- the emitters off with no way for anything else to put them back.
local function setEmitters(model: Model, enabled: boolean)
	for _, d in model:GetDescendants() do
		if isEmitter(d) then
			BodyRestore.rememberEnabled(d);
			(d :: any).Enabled = enabled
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

	-- Resting piece: the kart cloaks out and back on a loop. Same tease envelope as Mini/Giant, but
	-- the channel is transparency instead of scale — this ability ships no prop model and its only
	-- VFX is a one-shot pop, so the kart is the piece. It vanishes FULLY rather than half-ghosting;
	-- see IdleFade for why a part-way fade looked bad.
	--
	-- LocalTransparencyModifier, NOT Transparency: it is a client-side render override, so it never
	-- touches the authored value and the restore is just setting it back to 0. Writing Transparency
	-- directly would fight BodyRestore, which stores originals in an attribute for the real cast.
	ShowPiece = {
		build = function(kart: Model, kit: any): Instance?
			local marker = Instance.new("Folder")
			marker.Name = "InvisibilityIdle"
			marker.Parent = kart

			-- Collected once: the podium kart's parts don't change while a resting piece is up, and
			-- re-walking the model every frame for a fade would be the expensive way to do this.
			local parts: { BasePart } = {}
			local function collect(m: Instance?)
				if not m then return end
				for _, d in m:GetDescendants() do
					if d:IsA("BasePart") then
						table.insert(parts, d)
					end
				end
			end
			collect(kart)
			collect(kit.driver()) -- the rider ghosts with the kart, as it does in a real cloak
			if #parts == 0 then
				marker:Destroy()
				return nil
			end

			marker.Destroying:Connect(function()
				for _, p in parts do
					if p.Parent then
						p.LocalTransparencyModifier = 0
					end
				end
			end)

			local applied = -1
			kit.idle(marker, function(t: number): CFrame
				local ltm = kit.tease(t, nil, CONFIG.IdleIn, CONFIG.IdleHold, CONFIG.IdleOut) * CONFIG.IdleFade
				if math.abs(ltm - applied) > 0.004 then
					applied = ltm
					for _, p in parts do
						if p.Parent then
							p.LocalTransparencyModifier = ltm
						end
					end
				end
				return CFrame.identity -- a cloak shimmers, it doesn't move
			end)
			return marker
		end,
	},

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

		-- For opponents, kill the emitters so a leftover trail can't reveal the kart.
		if not isSelf then
			task.delay(HIDE_TIME, function()
				if not tokenStillCurrent(kart, kartToken) then return end
				setEmitters(kart, false)
				if character then
					setEmitters(character, false)
				end
			end)
		end

		local addedConn = kart.DescendantAdded:Connect(function(d)
			if not tokenStillCurrent(kart, kartToken) then return end
			if isFadeable(d) then
				fadeInst(d, target, FADE_OUT)
			elseif (not isSelf) and isEmitter(d) then
				BodyRestore.rememberEnabled(d);
				(d :: any).Enabled = false
			end
		end)

		task.delay(cloakRemaining(kart), function()
			addedConn:Disconnect()
			local reappearPos: Vector3? = if body and body.Parent then Karts.getPos(kart) else nil

			if kart.Parent and tokenStillCurrent(kart, kartToken) then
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
