--!strict
local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")

local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))

-- Same tag used by the kart Body so wall-sweeps from other karts treat
-- the balloon parts as "part of the kart, not a wall". Without this,
-- another player's wallcast hits the balloon and they bounce off
-- thin air.
local KART_PROBE_TAG = "KartProbe"

-- Scrubs collision/query flags on every descendant BasePart so an
-- artist-authored balloon model can't accidentally cause a hard
-- collision. Idempotent and safe to call on the procedural balloons
-- too.
local function scrubCollidable(inst: Instance)
	local stack: { Instance } = { inst }
	while #stack > 0 do
		local node = table.remove(stack) :: Instance
		if node:IsA("BasePart") then
			node.CanCollide = false
			node.CanQuery = false
			node.CanTouch = false
			node.Massless = true
			CollectionService:AddTag(node, KART_PROBE_TAG)
		end
		for _, child in node:GetChildren() do
			table.insert(stack, child)
		end
	end
end

-- Why: BalloonBoost lifts the kart and then lets it float down on
-- balloon-physics. The initial impulse pops the kart up; gravityScale
-- cuts gravity for the whole float so the kart hangs in the air and
-- drifts down slowly instead of arcing back like a normal jump.
local LIFT_STUDS = 8
local VERTICAL_IMPULSE = 45
local FLOAT_DURATION = 6.0
local GRAVITY_SCALE = 0.22
-- Why: ungated air physics freeze throttle. 1.0 = full ground-feel yaw
-- rate + snappy velocity bend + thrust slightly stronger than ground
-- (1.4x BaseAccel) so the kart feels actively pilotable mid-float, not
-- just nudged.
local AIR_CONTROL = 1.0
local LAUNCH_COLOR = Color3.fromRGB(255, 200, 120)

local function buildBalloons(body: BasePart): { Instance }
	local out: { Instance } = {}

	-- Three balloons clustered above and slightly behind the kart.
	-- Offsets are in local kart space (X=right, Y=up, Z=back).
	local layout = {
		{ color = Color3.fromRGB(220, 60, 60),  offset = Vector3.new(-1.1, 4.5, 1.2) },
		{ color = Color3.fromRGB(240, 215, 70), offset = Vector3.new( 0.0, 5.2, 1.0) },
		{ color = Color3.fromRGB(70, 130, 230), offset = Vector3.new( 1.1, 4.5, 1.2) },
	}

	for _, info in layout do
		local balloon = Instance.new("Part")
		balloon.Name = "BalloonBoostVisual"
		balloon.Shape = Enum.PartType.Ball
		balloon.Size = Vector3.new(2.0, 2.4, 2.0)
		balloon.Material = Enum.Material.SmoothPlastic
		balloon.Color = info.color
		balloon.CanCollide = false
		balloon.CanQuery = false
		balloon.CanTouch = false
		balloon.Massless = true
		balloon.Anchored = false
		balloon.CFrame = body.CFrame * CFrame.new(info.offset)

		local weld = Instance.new("WeldConstraint")
		weld.Part0 = body
		weld.Part1 = balloon
		weld.Parent = balloon

		balloon.Parent = body
		table.insert(out, balloon)

		local stringLen = math.max(info.offset.Magnitude - 0.2, 0.5)
		local str = Instance.new("Part")
		str.Name = "BalloonBoostString"
		str.Shape = Enum.PartType.Cylinder
		str.Size = Vector3.new(stringLen, 0.08, 0.08)
		str.Material = Enum.Material.SmoothPlastic
		str.Color = Color3.fromRGB(30, 30, 30)
		str.CanCollide = false
		str.CanQuery = false
		str.CanTouch = false
		str.Massless = true
		str.Anchored = false
		local midLocal = info.offset * 0.5
		local dir = info.offset.Unit
		local up = math.abs(dir.Y) < 0.99 and Vector3.yAxis or Vector3.xAxis
		local right = dir
		local fwdAxis = right:Cross(up).Unit
		local upAxis = fwdAxis:Cross(right).Unit
		str.CFrame = body.CFrame * CFrame.fromMatrix(midLocal, right, upAxis, fwdAxis)

		local sweld = Instance.new("WeldConstraint")
		sweld.Part0 = body
		sweld.Part1 = str
		sweld.Parent = str

		str.Parent = body
		table.insert(out, str)
	end

	return out
end

local function buildFloatTrail(body: BasePart): Instance
	local att = Instance.new("Attachment")
	att.Name = "BalloonBoostTrail"
	att.Position = Vector3.new(0, -0.5, 0)
	att.Parent = body

	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	pe.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 240, 180)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(180, 220, 255)),
	})
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.3),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(0.8, 1.4)
	pe.Rate = 35
	pe.Size = NumberSequence.new(0.5, 0.05)
	pe.Speed = NumberRange.new(0.5, 2)
	pe.SpreadAngle = Vector2.new(60, 60)
	pe.LightEmission = 0.5
	pe.Acceleration = Vector3.new(0, -3, 0)
	pe.Parent = att

	return att
end

return {
	Id = "BalloonBoost",
	Name = "Balloon Boost",
	Icon = "🎈",
	Description = "Attaches balloons to the kart, lifting it high above the ground for a short float.",
	Cooldown = 10.0,
	Apply = function(state: Types.KartState)
		-- Lift first so the integrator's next surface raycast registers
		-- airborne -- same trick as Jump.luau (without it the grounded
		-- branch zeroes verticalVel before we ever leave the floor).
		state.position = state.position + Vector3.new(0, LIFT_STUDS, 0)
		state.verticalVel = VERTICAL_IMPULSE
		state.onGround = false
		state.justLeftGround = true
		local fwd = Vector3.new(-math.cos(state.yaw), 0, math.sin(state.yaw))
		state.airHorizontalVel = Vector3.new(fwd.X * state.velocity, 0, fwd.Z * state.velocity)
		-- Why: balloons should feel like balloons — without scaling
		-- gravity the kart just does a fast arc. Cutting gravity to
		-- ~22% lets the impulse carry it up fast and then float down
		-- slowly. The integrator auto-clears both fields at the Until.
		state.gravityScale = GRAVITY_SCALE
		state.gravityScaleUntil = os.clock() + FLOAT_DURATION
		state.airControl = AIR_CONTROL
		state.airControlUntil = os.clock() + FLOAT_DURATION
		-- Camera tracks altitude tightly for the whole float so the
		-- player can see where they're flying instead of looking up at
		-- their own kart while the camera holds ground level.
		state.cameraFollowAirUntil = os.clock() + FLOAT_DURATION
	end,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		if not kart then return end
		local body = Karts.getBody(kart)
		if not body then return end

		-- Launch burst at the ground for the upward leap.
		local groundPos = body.Position - Vector3.new(0, 1.5, 0)
		if not Assets.spawnVFX("BalloonBoost", "LaunchBurst", workspace, CFrame.new(groundPos), 1.2) then
			VFX.burstRing(groundPos, LAUNCH_COLOR, 1, 12, 0.55)
			VFX.burstSphere(groundPos, LAUNCH_COLOR, 1, 6, 0.4)
		end
		Assets.playSound("BalloonBoost", "Liftoff", body, 0.7)

		-- Balloon prop: prefer asset, else welded procedural balloons.
		local spawned: { Instance } = {}
		local clone = Assets.get("BalloonBoost", "Models/Balloon")
		if clone then
			scrubCollidable(clone)
			if clone:IsA("Model") then
				local prim = clone.PrimaryPart
				if prim then
					prim.Anchored = false
					clone:PivotTo(body.CFrame * CFrame.new(0, 3.5, 0))
					local weld = Instance.new("WeldConstraint")
					weld.Part0 = body
					weld.Part1 = prim
					weld.Parent = prim
					clone.Parent = body
					table.insert(spawned, clone)
				else
					clone.Parent = body
					table.insert(spawned, clone)
				end
			elseif clone:IsA("BasePart") then
				clone.Anchored = false
				clone.CFrame = body.CFrame * CFrame.new(0, 3.5, 0)
				local weld = Instance.new("WeldConstraint")
				weld.Part0 = body
				weld.Part1 = clone
				weld.Parent = clone
				clone.Parent = body
				table.insert(spawned, clone)
			else
				clone.Parent = body
				table.insert(spawned, clone)
			end
		else
			for _, inst in buildBalloons(body) do
				scrubCollidable(inst)
				table.insert(spawned, inst)
			end
		end

		local trail = buildFloatTrail(body)
		table.insert(spawned, trail)

		task.delay(FLOAT_DURATION, function()
			for _, inst in spawned do
				if inst.Parent then
					for _, d in inst:GetDescendants() do
						if d:IsA("ParticleEmitter") then d.Enabled = false end
					end
					Debris:AddItem(inst, 1)
				end
			end
		end)
	end,
}
