--!strict
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))

local DURATION = 5
local SHIELD_COLOR = Color3.fromRGB(100, 200, 255)
local CRACK_COLOR = Color3.fromRGB(180, 230, 255)
local FULL_SIZE = Vector3.new(10, 10, 10)

-- Which effects the bubble shrugs off lives in Effects.isImmune (the stamp
-- gate): hostile kinds (Slow/Knockback/Fling/Stun/Pull/Vortex/BrakesCut) refuse
-- to land on a kart whose ShieldActive is set; beneficial kinds pass through.
-- ShieldActive is one of two immunity sources — the timed Effects.grantImmunity
-- window (e.g. NitroBoost drift-nitro) feeds the same gate.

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

	-- Shard particles: short-lived bright bits scattering outward.
	local anchor = Instance.new("Part")
	anchor.Size = Vector3.new(0.1, 0.1, 0.1)
	anchor.Transparency = 1
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.CanTouch = false
	anchor.CFrame = CFrame.new(pos)
	anchor.Parent = workspace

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

return {
	Id = "Shield",
	Name = "Shield",
	Icon = "🛡️",
	Description = "Energy bubble that blocks damage, knockback, and collision force for a few seconds.",
	Cooldown = 12.0,
	-- Authoritative shield flag. Set on the SERVER so it both reads true here
	-- (where most hostile effects are stamped) and replicates to every client
	-- (where trap reactions stamp on the local victim). Effects' hostile stamp
	-- functions refuse to land on a kart while ShieldActive is true, so the
	-- bubble actually blocks knockback/slow/stun/etc. instead of being inert.
	OnServerActivated = function(ownerId: number)
		local kart = Karts.findByOwner(ownerId)
		if not kart then return end
		local token = nextToken(kart)
		kart:SetAttribute("ShieldActive", true)
		task.delay(DURATION, function()
			-- Guard against the model being destroyed mid-respawn and against
			-- a newer activation extending the window (token supersession).
			if kart.Parent and tokenStillCurrent(kart, token) then
				kart:SetAttribute("ShieldActive", false)
			end
		end)
	end,
	-- Per-client visuals only. The block itself is server-authoritative above.
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		-- Skin overlay for the bubble/pulse/sounds (nil = default look).
		local skinId = Karts.getSkin(kart, "Shield")

		-- Activation pulse at the body.
		if not Assets.spawnVFX("Shield", "Pulse", workspace, body.CFrame, 0.8, skinId) then
			VFX.burstSphere(body.Position, SHIELD_COLOR, 2, 11, 0.5)
		end
		Assets.playSound("Shield", "Raise", body, 0.7, skinId)

		-- Re-cast supersession (mirrors the server's ShieldActive token): a fresh
		-- cast extends protection, so replace the old bubble with a new one whose
		-- DURATION timer re-aligns with the extended server window. Destroying the
		-- prior bubble also makes its pending pop task no-op (it guards on
		-- bubble.Parent), so the visible bubble no longer blinks off while you're
		-- still protected.
		local prior = body:FindFirstChild("ShieldBubble")
		if prior then prior:Destroy() end

		-- Bubble: asset clone first, else procedural welded sphere.
		local bubble: BasePart? = nil
		local clone = Assets.get("Shield", "VFX/Bubble", skinId)
		if clone and clone:IsA("BasePart") then
			clone.Name = "ShieldBubble"
			clone.Anchored = false
			clone.CanCollide = false
			clone.CanQuery = false
			clone.CanTouch = false
			clone.Massless = true
			clone.CFrame = body.CFrame
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = body
			weld.Part1 = clone
			weld.Parent = clone
			clone.Parent = body
			bubble = clone
		else
			if clone then clone:Destroy() end
			bubble = buildProceduralBubble(body)
		end

		if bubble then
			local b = bubble
			b.Size = Vector3.new(1, 1, 1)
			-- Quick pop-in for visual punch.
			TweenService:Create(
				b,
				TweenInfo.new(0.2, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
				{ Size = FULL_SIZE }
			):Play()
		end

		task.delay(DURATION, function()
			if bubble and bubble.Parent then
				local crackPos = bubble.Position
				-- Quick shrink-out before the crack burst feels more like
				-- "shield breaks" than the bubble just blinking off.
				local shrink = TweenService:Create(
					bubble,
					TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
					{ Size = Vector3.new(0.1, 0.1, 0.1), Transparency = 1 }
				)
				shrink:Play()
				Debris:AddItem(bubble, 0.25)

				if not Assets.spawnVFX("Shield", "CrackBurst", workspace, CFrame.new(crackPos), 1.0, skinId) then
					emitCrackBurst(crackPos)
				end
				if body.Parent then
					Assets.playSound("Shield", "Break", body, 0.6, skinId)
				end
			end
		end)
	end,
}
