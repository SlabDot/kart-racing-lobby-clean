-- Ground-pound: fling + stun AoE below the caster; mid-air casts dive-bomb. Scales with fall height.
local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))

local Debris = game:GetService("Debris")

local CONFIG = {
	DiveSpeed = -160, -- airborne plunge velocity (driver-predicted)
	GroundProbeStuds = 250,
	FullFallStuds = 60, -- fall height at which the stomp hits full power
	MaxPower = 2.6,

	BaseRangeStuds = 18,
	BaseFlingUp = 38,
	BaseFlingOut = 24,
	BaseStunSeconds = 0.5,

	RocksEmitSeconds = 0.4,
}

-- Distance from the kart straight down to the ground (≈0 when grounded), + that point.
local function fallHeight(body: BasePart): (number, Vector3)
	local rcp = RaycastParams.new()
	rcp.FilterType = Enum.RaycastFilterType.Exclude
	rcp.IgnoreWater = true
	local sceneRoot = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	rcp.FilterDescendantsInstances = if sceneRoot then { sceneRoot } else {}
	local hit = workspace:Raycast(body.Position, Vector3.new(0, -CONFIG.GroundProbeStuds, 0), rcp)
	if hit then
		return math.max(0, body.Position.Y - hit.Position.Y), hit.Position
	end
	return 0, body.Position
end

-- 1 (light stomp) → MaxPower (heavy) by fall height.
local function powerFor(fallH: number): number
	return 1 + (CONFIG.MaxPower - 1) * math.clamp(fallH / CONFIG.FullFallStuds, 0, 1)
end

-- Spawn one authored VFX node at `cf`, emit for a beat, then clean up. Attachments ride
-- a temp anchor part (can't live in workspace directly). `flat` lays it on the ground.
local function spawnVfx(clone: Instance?, cf: CFrame, flat: boolean)
	if not clone then
		return
	end
	local placeCF = if flat then cf * CFrame.Angles(math.rad(-90), 0, 0) else cf
	local toClean: Instance = clone
	if clone:IsA("Attachment") then
		local host = Instance.new("Part")
		host.Size = Vector3.one
		host.Transparency = 1
		host.Anchored = true
		host.CanCollide = false
		host.CanQuery = false
		host.CanTouch = false
		host.CFrame = placeCF
		clone.Parent = host
		host.Parent = MatchScene.localVfxParent()
		toClean = host
	elseif clone:IsA("BasePart") then
		clone.Anchored = true
		clone.CanCollide = false
		clone.CanQuery = false
		clone.CanTouch = false
		clone.CFrame = placeCF
		clone.Parent = MatchScene.localVfxParent()
	elseif clone:IsA("Model") then
		if clone.PrimaryPart then
			clone:PivotTo(placeCF)
		end
		clone.Parent = MatchScene.localVfxParent()
	else
		clone:Destroy()
		return
	end
	local function enable(on: boolean)
		if clone:IsA("ParticleEmitter") then
			(clone :: any).Enabled = on
		end
		for _, d in clone:GetDescendants() do
			if d:IsA("ParticleEmitter") then
				d.Enabled = on
			end
		end
	end
	enable(true)
	task.delay(CONFIG.RocksEmitSeconds, function()
		enable(false)
	end)
	Debris:AddItem(toClean, 2.5)
end

return Runtime.compile({
	Id = "DiveStomp",
	Name = "Dive Stomp",
	Icon = "🦶",
	Description = "Ground-pound — cast mid-air to dive-bomb down; the higher you fall, the heavier the stomp.",
	Cooldown = 8.0,
	-- AoE is handled in OnServerActivated (scaled by fall), so no fixed Range here.
	Shape = "self",

	Preview = function(kart, kit, ctx)
		-- ANTICIPATION → ACTION: leap up, hang at the apex, then SLAM straight down.
		kit.anim(0.85, function(a)
			local y
			if a < 0.4 then
				y = math.sin((a / 0.4) * (math.pi / 2)) * 12
			elseif a < 0.55 then
				y = 12
			else
				y = 12 * (1 - ((a - 0.55) / 0.45))
			end
			return CFrame.new(0, y, 0)
		end)

		-- REACTION: impact at touchdown — ground cracks, dust plume erupts, kart shudders.
		task.delay(0.62, function()
			kit.shake(3, 0.5)
			kit.sound("Stomp", 0.8)
			if not kit.authored("ground") then
				kit.ring(Color3.fromRGB(150, 110, 70), 1, 16, 0.4)
				kit.burst(Color3.fromRGB(150, 110, 70), 16, { spread = Vector2.new(50, 50), accel = Vector3.new(0, -40, 0) })
			end
		end)
	end,

	-- Casting mid-air plunges the caster straight down (driver-predicted).
	Variants = {
		{
			match = function(act)
				return act.airborne == true
			end,
			steps = {
				{
					prim = "apply",
					on = "driver",
					fn = function(state, _act)
						state.verticalVel = CONFIG.DiveSpeed
						state.onGround = false
						state.justLeftGround = true
					end,
				},
			},
		},
	},

	-- Server-authoritative stomp: fling + stun every opponent near the spot below the
	-- caster, scaled by how far they fell. Fling (not knockback) so grounded karts
	-- actually launch.
	OnServerActivated = function(ownerId: number)
		local kart = Karts.findByOwner(ownerId)
		local body = Karts.getBody(kart)
		if not body then return end

		local fallH, groundPos = fallHeight(body)
		local power = powerFor(fallH)
		local range = CONFIG.BaseRangeStuds * power

		for _, opp in Karts.opponents(ownerId) do
			if not opp.body.Parent then continue end
			local flat = opp.body.Position - groundPos
			flat = Vector3.new(flat.X, 0, flat.Z)
			if flat.Magnitude <= range then
				local dir = if flat.Magnitude > 1e-3 then flat.Unit else body.CFrame.RightVector
				Effects.fling(opp.kart, dir, CONFIG.BaseFlingOut * power, CONFIG.BaseFlingUp * power)
				Effects.stun(opp.kart, CONFIG.BaseStunSeconds * power)
			end
		end
	end,

	-- Cosmetics (every client): RocksEffect burst + Stomp sound at the impact point.
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		local body = Karts.getBody(kart)
		if not body then return end

		local _, groundPos = fallHeight(body)
		local impactCF = CFrame.new(groundPos + Vector3.new(0, 0.2, 0))

		-- Rocks (DiveStomp's own copy, else BlackHole's), laid flat on the ground.
		spawnVfx(
			Assets.get("DiveStomp", "VFX/RocksEffect") or Assets.get("BlackHole", "VFX/RocksEffect"),
			impactCF,
			true
		)

		-- Every other authored DiveStomp VFX node (the dust plume, …) — upright at the
		-- impact so plumes rise rather than lying flat.
		local vfxFolder = Assets.getFolder("DiveStomp", "VFX")
		if vfxFolder then
			for _, child in vfxFolder:GetChildren() do
				if child.Name ~= "RocksEffect" then
					spawnVfx(child:Clone(), impactCF, false)
				end
			end
		end

		-- Stomp impact sound (authored: Land copy at volume 5, playback 0.5 — played as-is).
		Assets.playSound("DiveStomp", "Stomp", body)
	end,
})
