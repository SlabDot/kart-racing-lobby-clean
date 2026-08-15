--!strict
--@title: Abilities.Shield
-- GOTCHA: immunity is the raw `ShieldActive` bool, NOT a StatusTracker status; keep it in OnServerActivated.

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")
local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local ShieldBubble = require(script.Parent.Util:WaitForChild("ShieldBubble"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local Status = require(script.Parent.Util:WaitForChild("StatusTracker"))
local VfxKit = require(script.Parent.Util:WaitForChild("VfxKit"))

local DURATION = 5
-- Garage preview runs its own short beat -- the full 5s in-race duration reads as a stall.
local PREVIEW_DURATION = 2.2
local SHIELD_COLOR = Color3.fromRGB(100, 200, 255)
local CRACK_COLOR = Color3.fromRGB(180, 230, 255)
local FULL_SIZE = Vector3.new(10, 10, 10)

local TOKEN_ATTR = "Shield_Token"

local function nextToken(inst: Instance): number
	local cur = inst:GetAttribute(TOKEN_ATTR)
	local n = (if typeof(cur) == "number" then cur else 0) + 1
	inst:SetAttribute(TOKEN_ATTR, n)
	return n
end

local function tokenStillCurrent(inst: Instance, token: number): boolean
	return inst:GetAttribute(TOKEN_ATTR) == token
end

local function buildProceduralBubble(body: BasePart): BasePart
	local bubble = Instance.new("Part")
	bubble.Name = "ShieldBubble"
	bubble.Shape = Enum.PartType.Ball
	bubble.Size = Vector3.new(1, 1, 1)
	bubble.Material = Enum.Material.ForceField
	bubble.Color = SHIELD_COLOR
	bubble.Transparency = 0.5
	bubble.CanCollide = false
	bubble.CanQuery = false
	bubble.CanTouch = false
	bubble.Massless = true
	bubble.Anchored = false
	bubble.CFrame = body.CFrame

	local weld = Instance.new("WeldConstraint")
	weld.Part0 = body
	weld.Part1 = bubble
	weld.Parent = bubble

	bubble.Parent = body
	return bubble
end

local function emitCrackBurst(pos: Vector3)
	VFX.burstSphere(pos, CRACK_COLOR, 3, 12, 0.5)
	VFX.burstRing(pos, SHIELD_COLOR, 2, 10, 0.45)

	local anchor = Instance.new("Part")
	anchor.Size = Vector3.new(0.1, 0.1, 0.1)
	anchor.Transparency = 1
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.CanTouch = false
	anchor.CFrame = CFrame.new(pos)
	anchor.Parent = MatchScene.localVfxParent()

	local att = Instance.new("Attachment")
	att.Parent = anchor
	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	pe.Color = ColorSequence.new(CRACK_COLOR)
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.1),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(0.4, 0.8)
	pe.Rate = 0
	pe.Size = NumberSequence.new(0.6, 0.05)
	pe.Speed = NumberRange.new(12, 22)
	pe.SpreadAngle = Vector2.new(180, 180)
	pe.LightEmission = 1
	pe.Parent = att
	pe:Emit(30)

	Debris:AddItem(anchor, 1.5)
end

return Runtime.compile({
	Id = "Shield",
	Name = "Shield",
	Icon = "🛡️",
	Image = "rbxassetid://73134935830891",
	Description = "An energy bubble that blocks damage and knockback for a few seconds.",
	Cooldown = 20.0,
	Shape = "self",

	-- Selecting the ability wears the shell at rest, faint and inert (no sweep, no shimmer) so it
	-- reads as "you have a shield" without hiding the kart behind it. Skin-aware via the same
	-- Assets lookup the cast uses.
	ShowPiece = {
		build = function(kart: Model): Instance?
			return ShieldBubble.showpiece(kart, Karts.getSkin(kart, "Shield"))
		end,
	},

	Preview = function(kart, kit, ctx)
		-- Drive the real shell so the garage shows the same tile sweep + scale-in/out as a
		-- live cast. NOT kit.vfx: that spawns authored VFX statically, and playVFX falls back
		-- to EVERY child of the folder on a name miss (which spawned the whole bubble at
		-- authored size). kit.perish hands it to the shared preview cleanup.
		local shell = ShieldBubble.preview(kart, PREVIEW_DURATION, Karts.getSkin(kart, "Shield"))
		if shell then
			kit.perish(shell, PREVIEW_DURATION + 0.6)
		else
			kit.bubble(SHIELD_COLOR, 1.6)
			kit.ring(SHIELD_COLOR, 1, 11, 0.5)
		end
		kit.sound("Raise", 0.7)
		task.delay(PREVIEW_DURATION - 0.3, function()
			kit.burst(CRACK_COLOR, 20, { size = 1.1, speedMin = 12, speedMax = 20, light = 1, lifeMax = 0.6 })
			kit.sound("Break", 0.6)
		end)
	end,

	OnServerActivated = function(ownerId: number)
		local kart = Karts.findByOwner(ownerId)
		if not kart then return end
		local token = nextToken(kart)
		kart:SetAttribute("ShieldActive", true)
		-- Raising the bubble also frees you from what already landed — a UFO lift, a vortex, a
		-- stun, a frost debuff — so the shield reads as "leave me alone" and not just "nothing
		-- new". Flag first: anything re-stamping this tick is refused by the immunity gate.
		Effects.cleanseHostile(kart)
		Status.cleanse(kart, "debuff")
		task.delay(DURATION, function()
			if kart.Parent and tokenStillCurrent(kart, token) then
				kart:SetAttribute("ShieldActive", false)
			end
		end)
	end,

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		local skinId = Karts.getSkin(kart, "Shield")

		if Karts.isLocalActivator(ownerId) then
			VfxKit.clearVictimOverlays()
		end

		local prior = body:FindFirstChild("ShieldBubble")
		if prior then prior:Destroy() end

		Assets.playSound("Shield", "Raise", body, 1.0, skinId)

		-- The authored hexagon shell sizes itself to the kart and fires its own raise /
		-- break bursts off the emitters baked into the model, so it needs no separate
		-- Pulse or CrackBurst asset. The procedural ball below is the fallback.
		if ShieldBubble.spawn(ownerId, kart, body, skinId, DURATION) then
			-- The server stamps this every time the bubble refuses a hostile effect (Effects.isImmune's
			-- internal gate). Watching the attribute rather than a remote means a spectator watching this
			-- kart sees the block too, off the same signal.
			local hitConn: RBXScriptConnection
			hitConn = kart:GetAttributeChangedSignal("ShieldHitClock"):Connect(function()
				ShieldBubble.impact(ownerId, nil)
				Assets.playSound("Shield", "Block", body, 0.55, skinId)
			end)
			task.delay(DURATION, function()
				hitConn:Disconnect()
				if body.Parent then
					Assets.playSound("Shield", "Break", body, 0.6, skinId)
				end
			end)
			return
		end

		if not Assets.spawnVFX("Shield", "Pulse", MatchScene.localVfxParent(), Karts.getCFrame(kart) or body.CFrame, 0.8, skinId) then
			VFX.burstSphere(Karts.getPos(kart) or body.Position, SHIELD_COLOR, 2, 11, 0.5)
		end

		local function breakFX()
			local pos = if body.Parent then body.Position else Karts.getPos(kart)
			if not pos then return end
			if not Assets.spawnVFX("Shield", "CrackBurst", MatchScene.localVfxParent(), CFrame.new(pos), 1.0, skinId) then
				emitCrackBurst(pos)
			end
			if body.Parent then
				Assets.playSound("Shield", "Break", body, 0.6, skinId)
			end
		end

		local bubble = buildProceduralBubble(body)
		bubble.Size = Vector3.new(1, 1, 1)
		TweenService:Create(
			bubble,
			TweenInfo.new(0.2, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
			{ Size = FULL_SIZE }
		):Play()

		task.delay(DURATION, function()
			if bubble.Parent then
				TweenService:Create(
					bubble,
					TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
					{ Size = Vector3.new(0.1, 0.1, 0.1), Transparency = 1 }
				):Play()
				Debris:AddItem(bubble, 0.25)
				breakFX()
			end
		end)
	end,
})
