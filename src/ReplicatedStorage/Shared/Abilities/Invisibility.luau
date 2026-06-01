--!strict
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))

local ABILITY_ID = "Invisibility"

local CONFIG = {
	Duration = 12.0,
	-- The activator stays faintly visible (so they can steer) with an energy
	-- outline. Everyone else loses the kart entirely. Allies are treated like
	-- opponents here (fully hidden) — the untargetable gate already protects you,
	-- so teammates don't need to see you to avoid friendly fire.
	SelfTarget = 0.62,
	OpponentTarget = 1.0,
	HideTime = 0.35, -- dissolve-out
	RevealTime = 0.4, -- materialize-in

	GhostColor = Color3.fromRGB(150, 215, 255),
	FlashColor = Color3.fromRGB(225, 245, 255),
	OutlineColor = Color3.fromRGB(130, 235, 255),
}

local DURATION = CONFIG.Duration
local SELF_TARGET = CONFIG.SelfTarget
local OPPONENT_TARGET = CONFIG.OpponentTarget
local HIDE_TIME = CONFIG.HideTime
local REVEAL_TIME = CONFIG.RevealTime

local GHOST_COLOR = CONFIG.GhostColor
local FLASH_COLOR = CONFIG.FlashColor

-- Persisted per-instance so a re-activation that lands while a fade is still
-- live doesn't capture the already-faded value as "original".
local ORIG_ATTR = "Invisibility_Orig"
-- Bumped per activation; stale restore tasks compare and skip when superseded.
local TOKEN_ATTR = "Invisibility_Token"
-- Mirrors the server-stamped cloak deadline (Effects.cloak / Effect_Cloak_Until).
local CLOAK_ATTR = "Effect_Cloak_Until"

local FADE_OUT = TweenInfo.new(HIDE_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local FADE_IN = TweenInfo.new(REVEAL_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)

local function isFadeable(inst: Instance): boolean
	return inst:IsA("BasePart") or inst:IsA("Decal") or inst:IsA("Texture")
end

local function isEmitter(inst: Instance): boolean
	return inst:IsA("ParticleEmitter") or inst:IsA("Beam") or inst:IsA("Trail") or inst:IsA("Light")
end

-- Tween one instance toward `target`, recording its original transparency once.
-- We only ever push MORE transparent (math.max) so a part that was already
-- hidden (e.g. balloon props mid-float) is never revealed.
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

-- Disable every emitter/beam/trail/light so a fully-hidden kart leaves no
-- particle / beam / light trail for opponents. Captures the prior Enabled
-- state into `store` for a faithful restore.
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

-- Reveal at the replicated deadline (set by the server) so every client
-- un-cloaks together regardless of activation-broadcast latency. Falls back
-- to DURATION if the attribute hasn't replicated to this client yet.
local function cloakRemaining(kart: Model): number
	local until_ = kart:GetAttribute(CLOAK_ATTR)
	if typeof(until_) == "number" then
		return math.max(0, until_ - workspace:GetServerTimeNow())
	end
	return DURATION
end

-- ===== Juicy vanish / reveal VFX =====

local function wisps(pos: Vector3, color: Color3, count: number, up: boolean)
	for _ = 1, count do
		local s = Instance.new("Part")
		s.Shape = Enum.PartType.Ball
		s.Material = Enum.Material.Neon
		s.Color = color
		s.Size = Vector3.new(0.35, 0.35, 0.35)
		s.Anchored = true
		s.CanCollide = false
		s.CanQuery = false
		s.CanTouch = false
		s.Transparency = 0.1
		local off = Vector3.new(math.random(-30, 30) / 10, math.random(0, 20) / 10, math.random(-30, 30) / 10)
		s.CFrame = CFrame.new(pos + off)
		s.Parent = workspace
		TweenService:Create(s, TweenInfo.new(0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			Transparency = 1,
			Size = Vector3.new(0.05, 0.05, 0.05),
			CFrame = s.CFrame + Vector3.new(0, if up then 4 else -2, 0),
		}):Play()
		Debris:AddItem(s, 0.6)
	end
end

-- Vanish: implode a ring + core inward to a point with rising wisps — reads as
-- "pulled out of reality". Telegraph everyone sees, so cloaking has counterplay.
local function vanishBurst(pos: Vector3, color: Color3, skinId: string?)
	if Assets.spawnVFX(ABILITY_ID, "VanishBurst", workspace, CFrame.new(pos), 1.5, skinId) then
		return
	end
	VFX.burstRing(pos, color, 13, 0.5, 0.30)
	VFX.burstSphere(pos, color, 8, 0.4, 0.28)
	wisps(pos, color, 7, true)
end

-- Reappear: bright flash + expanding ring/core + settling sparks.
local function reappearBurst(pos: Vector3, color: Color3, skinId: string?)
	if Assets.spawnVFX(ABILITY_ID, "ReappearBurst", workspace, CFrame.new(pos), 1.2, skinId) then
		return
	end
	VFX.burstSphere(pos, Color3.fromRGB(235, 250, 255), 0.5, 5, 0.18)
	VFX.burstSphere(pos, color, 0.5, 7, 0.34)
	VFX.burstRing(pos, color, 1, 15, 0.45)
	wisps(pos, color, 6, false)
end

return {
	Id = "Invisibility",
	Name = "Invisibility",
	Icon = "👻",
	Description = "Cloak for 12s: opponents can't see OR target you. You stay faintly visible with an energy outline so you can still steer.",
	Cooldown = 18.0,
	Config = CONFIG,
	-- Authoritative untargetable window. Stamp the Cloak effect on the server so
	-- it replicates: opponents' targeting (Karts.opponents / Targeting) skips a
	-- cloaked kart, and CollisionFX / TeammateMarker read it to stay silent. No
	-- Apply — there's no physics change, only render + targetability.
	OnServerActivated = function(ownerId: number)
		local kart = Karts.findByOwner(ownerId)
		if not kart then return end
		Effects.cloak(kart, DURATION)
	end,
	-- Per-client render. The activator sees a cloaked-with-outline kart; everyone
	-- else loses it entirely (geometry dissolved out + every emitter/beam/light
	-- disabled so nothing leaks the position).
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		if not kart then return end
		local body = Karts.getBody(kart)
		local isSelf = Karts.isLocalActivator(ownerId)
		local character = Karts.getRiderCharacter(ownerId)
		-- Equipped skin (if any) drives every authored-asset lookup below; each
		-- call falls back to the procedural look when the slot is absent.
		local skinId = Karts.getSkin(kart, ABILITY_ID)

		-- Vanish telegraph (everyone): flash the kart white, then dissolve into
		-- the implode burst. This is the tell that lets nearby racers know
		-- someone just cloaked here.
		if body then
			vanishBurst(body.Position, GHOST_COLOR, skinId)
			Assets.playSound(ABILITY_ID, "Vanish", body, 0.6, skinId)
		end
		VFX.kartFlash(kart, FLASH_COLOR, math.min(0.18, HIDE_TIME))

		local target = if isSelf then SELF_TARGET else OPPONENT_TARGET

		-- Dissolve geometry out.
		fadeModel(kart, target, FADE_OUT)
		local kartToken = nextToken(kart)
		if character then
			fadeModel(character, target, FADE_OUT)
		end
		local charToken: number? = if character then nextToken(character) else nil

		local emitterStore: { [Instance]: boolean } = {}
		local selfHolders: { Instance } = {}

		if not isSelf then
			-- Opponent/ally view: after the dissolve, kill every emitter/beam/
			-- trail/light so no particle or glow leaks the kart's position.
			task.delay(HIDE_TIME, function()
				if not tokenStillCurrent(kart, kartToken) then return end
				setEmitters(kart, false, emitterStore)
				if character then
					setEmitters(character, false, emitterStore)
				end
			end)
		elseif body then
			-- Self view: energy outline so you can clearly track your own cloaked
			-- kart (Occluded so it never shows through walls), plus shimmer wisps.
			local hl = Instance.new("Highlight")
			hl.Name = "Invisibility_Outline"
			hl.FillColor = GHOST_COLOR
			hl.FillTransparency = 0.85
			hl.OutlineColor = CONFIG.OutlineColor
			hl.OutlineTransparency = 0.1
			hl.DepthMode = Enum.HighlightDepthMode.Occluded
			hl.Adornee = kart
			hl.Parent = kart
			table.insert(selfHolders, hl)

			local shimmer = Assets.get(ABILITY_ID, "VFX/Shimmer", skinId)
			if shimmer and shimmer:IsA("Attachment") then
				shimmer.Parent = body
				table.insert(selfHolders, shimmer)
			else
				if shimmer then
					shimmer:Destroy()
				end
				local att = Instance.new("Attachment")
				att.Parent = body
				local pe = Instance.new("ParticleEmitter")
				pe.Texture = "rbxasset://textures/particles/sparkles_main.dds"
				pe.Color = ColorSequence.new(GHOST_COLOR)
				pe.Transparency = NumberSequence.new({
					NumberSequenceKeypoint.new(0, 0.5),
					NumberSequenceKeypoint.new(1, 1),
				})
				pe.Lifetime = NumberRange.new(0.4, 0.8)
				pe.Rate = 36
				pe.Size = NumberSequence.new(0.6, 0.05)
				pe.Speed = NumberRange.new(0.4, 1.8)
				pe.SpreadAngle = Vector2.new(180, 180)
				pe.LightEmission = 0.5
				pe.Parent = att
				table.insert(selfHolders, att)
			end
		end

		-- Robustness: parts/effects that stream in or are welded on mid-cloak
		-- (e.g. another ability's props) still get hidden. Dropped at reveal.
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

		-- Reveal at the replicated deadline so all clients un-cloak in sync.
		task.delay(cloakRemaining(kart), function()
			addedConn:Disconnect()
			local reappearPos: Vector3? = if body and body.Parent then body.Position else nil

			if kart.Parent and tokenStillCurrent(kart, kartToken) then
				restoreEmitters(emitterStore)
				restoreModel(kart, FADE_IN)
			end
			if character and character.Parent and charToken and tokenStillCurrent(character, charToken) then
				restoreModel(character, FADE_IN)
			end

			for _, h in selfHolders do
				if h:IsA("Attachment") then
					-- Let in-flight shimmer particles finish naturally.
					for _, pe in h:GetDescendants() do
						if pe:IsA("ParticleEmitter") then
							(pe :: any).Enabled = false
						end
					end
					Debris:AddItem(h, 1)
				elseif h.Parent then
					h:Destroy()
				end
			end

			if reappearPos then
				reappearBurst(reappearPos, GHOST_COLOR, skinId)
				VFX.kartFlash(kart, FLASH_COLOR, 0.2)
				if body and body.Parent then
					Assets.playSound(ABILITY_ID, "Reappear", body, 0.7, skinId)
				end
			end
		end)
	end,
}
