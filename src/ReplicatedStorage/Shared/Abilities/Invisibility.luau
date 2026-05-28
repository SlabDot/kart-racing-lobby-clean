--!strict
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))

-- The activator still needs to drive, so we leave them faintly visible.
-- Opponents lose the kart entirely.
local SELF_TARGET = 0.5
local OPPONENT_TARGET = 1.0
local DURATION = 12.0

-- Persisted per-instance so a second activation that lands while the
-- first fade is still active doesn't capture the already-faded
-- transparency as "original".
local ORIG_ATTR = "Invisibility_Orig"
-- Bumped per activation. Older restore tasks compare against this and
-- skip themselves when superseded.
local TOKEN_ATTR = "Invisibility_Token"

local function fadeInst(inst: Instance, target: number)
	if inst:IsA("BasePart") then
		if inst:GetAttribute(ORIG_ATTR) == nil then
			inst:SetAttribute(ORIG_ATTR, inst.Transparency)
		end
		if inst.Transparency < target then
			inst.Transparency = target
		end
	elseif inst:IsA("Decal") or inst:IsA("Texture") then
		if inst:GetAttribute(ORIG_ATTR) == nil then
			inst:SetAttribute(ORIG_ATTR, inst.Transparency)
		end
		if inst.Transparency < target then
			inst.Transparency = target
		end
	end
end

local function restoreInst(inst: Instance)
	local orig = inst:GetAttribute(ORIG_ATTR)
	if typeof(orig) == "number" then
		(inst :: any).Transparency = orig
		inst:SetAttribute(ORIG_ATTR, nil)
	end
end

local function fadeModel(model: Model, target: number)
	for _, desc in model:GetDescendants() do
		fadeInst(desc, target)
	end
end

local function restoreModel(model: Model)
	for _, desc in model:GetDescendants() do
		restoreInst(desc)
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

-- Procedural ghost burst: a quick smoky puff at the kart, plus a soft
-- ring that pulses outward. Used both at vanish-in and re-appear.
local function ghostBurst(pos: Vector3, color: Color3)
	VFX.burstSphere(pos, color, 2, 14, 0.6)
	VFX.burstRing(pos, color, 1, 16, 0.55)
end

return {
	Id = "Invisibility",
	Name = "Invisibility",
	Icon = "👻",
	Description = "Vanish from opponents for 12s. You stay faintly visible so you can still steer.",
	Cooldown = 18.0,
	-- No Apply: invisibility is a pure render effect, no physics change.
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		if not kart then return end
		local body = Karts.getBody(kart)

		local isSelf = Karts.isLocalActivator(ownerId)
		local target = if isSelf then SELF_TARGET else OPPONENT_TARGET
		local ghostColor = Color3.fromRGB(180, 220, 255)

		-- Vanish-in VFX: spawn the asset clone if artist authored one,
		-- otherwise draw a procedural ghost burst.
		if body then
			local pivot = body.CFrame
			if not Assets.spawnVFX("Invisibility", "VanishBurst", workspace, pivot, 1.5) then
				ghostBurst(body.Position, ghostColor)
			end
			Assets.playSound("Invisibility", "Vanish", body, 0.6)
		end

		-- Sustained "shimmer" attachment ridden by the kart. Use the
		-- asset clone if one exists, else attach a few neon trail wisps
		-- so the activator can still gauge their own position.
		local shimmerHolder: Instance? = nil
		if body then
			local clone = Assets.get("Invisibility", "VFX/Shimmer")
			if clone then
				if clone:IsA("Attachment") then
					clone.Parent = body
				elseif clone:IsA("BasePart") then
					local weld = Instance.new("WeldConstraint")
					clone.Anchored = false
					clone.CanCollide = false
					clone.CanQuery = false
					clone.CanTouch = false
					clone.CFrame = body.CFrame
					weld.Part0 = body
					weld.Part1 = clone
					weld.Parent = clone
					clone.Parent = workspace
				else
					clone.Parent = body
				end
				shimmerHolder = clone
			else
				-- Procedural shimmer: faint trailing emitter ridden on
				-- the body. Visible to all clients but very subtle.
				local att = Instance.new("Attachment")
				att.Parent = body
				local pe = Instance.new("ParticleEmitter")
				pe.Texture = "rbxasset://textures/particles/sparkles_main.dds"
				pe.Color = ColorSequence.new(ghostColor)
				pe.Transparency = NumberSequence.new({
					NumberSequenceKeypoint.new(0, 0.7),
					NumberSequenceKeypoint.new(1, 1),
				})
				pe.Lifetime = NumberRange.new(0.45, 0.8)
				pe.Rate = if isSelf then 40 else 14
				pe.Size = NumberSequence.new(0.6, 0.05)
				pe.Speed = NumberRange.new(0.5, 2)
				pe.SpreadAngle = Vector2.new(180, 180)
				pe.LightEmission = 0.4
				pe.Parent = att
				shimmerHolder = att
			end
		end

		fadeModel(kart, target)
		local kartToken = nextToken(kart)

		local character = Karts.getRiderCharacter(ownerId)
		local charToken: number? = nil
		if character then
			fadeModel(character, target)
			charToken = nextToken(character)
		end

		task.delay(DURATION, function()
			if shimmerHolder and shimmerHolder.Parent then
				-- Stop emitting before destroying so already-spawned
				-- particles can finish their lifetimes naturally.
				for _, d in shimmerHolder:GetDescendants() do
					if d:IsA("ParticleEmitter") then d.Enabled = false end
				end
				Debris:AddItem(shimmerHolder, 1)
			end
			local reappearPos: Vector3? = if body and body.Parent then body.Position else nil
			if kart.Parent and tokenStillCurrent(kart, kartToken) then
				restoreModel(kart)
			end
			if character and character.Parent and charToken and tokenStillCurrent(character, charToken) then
				restoreModel(character)
			end
			if reappearPos then
				if not Assets.spawnVFX("Invisibility", "ReappearBurst", workspace, CFrame.new(reappearPos), 1.2) then
					ghostBurst(reappearPos, ghostColor)
				end
				if body and body.Parent then
					Assets.playSound("Invisibility", "Reappear", body, 0.7)
				end
			end
		end)
	end,
}
