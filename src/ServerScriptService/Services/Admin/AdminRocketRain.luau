--!strict
--@title: AdminRocketRain
--[[@description:
	Server-only "rocket rain" chaos action for the admin panel. For each target
	kart we drop a barrage of rockets from the sky over ~5s. Each rocket:
	  1) telegraphs a flat ground ring at its landing spot (pulsing, so the
	     victim can see it coming and scatter),
	  2) drops a falling warhead from high above into that ring,
	  3) detonates with the SAME spawned-part explosion + radius/falloff AoE
	     Effects.fling that doBomb uses (reuse, not re-invented) — every OTHER
	     kart inside the blast gets flung outward, harder near the centre.

	Server-authoritative + server-spawned VFX only: every part here is Anchored
	and parented to workspace, so it replicates to all clients with no client
	module. The fling/tumble go through the shared Effects channel exactly like
	doBomb, so immune karts are bypassed (caller passes a bypass hook) the same way.

	Intensity scales rocket COUNT, blast RADIUS, and knockback POWER. The caller
	(AdminActions) owns targeting/resolution; this module just rains on a center.
]]

local Players = game:GetService("Players")
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Effects = require(ReplicatedStorage.Scripts.Abilities.Util.Effects)
local Karts = require(ReplicatedStorage.Scripts.Abilities.Util.Karts)
local Import = require(script:FindFirstAncestor("Services").Import)

local AdminRocketRain = {}

-- Intensity-indexed tuning ([1]=Mild, [2]=Wild, [3]=Insane). Mirrors AdminActions'
-- BOMB shape so a rocket blast feels like a (smaller, repeated) giant bomb.
local R = {
	count = { 6, 12, 20 },       -- rockets dropped on EACH target over the window
	radius = { 26, 38, 54 },     -- per-rocket blast radius (studs)
	out = { 70, 110, 160 },      -- outward knockback (studs/sec)
	up = { 70, 100, 145 },       -- upward launch (studs/sec)
	spin = { math.rad(420), math.rad(620), math.rad(820) },
}

local WINDOW = 5.0       -- seconds the barrage is spread across
local TELEGRAPH = 0.9    -- seconds the ground ring shows before impact
local DROP_HEIGHT = 220  -- studs above the target the warhead spawns
local FALL_TIME = 0.55   -- seconds the warhead takes to fall into the ring
local SPREAD = 34        -- max horizontal scatter (studs) of impacts around the center

-- Flat ground telegraph ring at `pos`. Pulses transparency while the rocket falls
-- so the victim can read the danger and drive out. Cleaned up just after impact.
local function spawnTelegraph(pos: Vector3, radius: number, lifetime: number)
	local ring = Instance.new("Part")
	ring.Shape = Enum.PartType.Cylinder
	-- Cylinder's length is along its local X; rotate so the flat face lies on the ground.
	ring.Size = Vector3.new(0.4, radius * 2, radius * 2)
	ring.CFrame = CFrame.new(pos + Vector3.new(0, 0.3, 0)) * CFrame.Angles(0, 0, math.rad(90))
	ring.Color = Color3.fromRGB(255, 80, 50)
	ring.Material = Enum.Material.Neon
	ring.Transparency = 0.55
	ring.Anchored = true
	ring.CanCollide = false
	ring.CanQuery = false
	ring.CanTouch = false
	ring.Parent = workspace
	TweenService:Create(
		ring,
		TweenInfo.new(0.35, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
		{ Transparency = 0.15 }
	):Play()
	Debris:AddItem(ring, lifetime)
end

-- A single rocket: telegraph -> falling warhead -> doBomb-style explosion + AoE fling.
local function fireRocket(center: Vector3, i: number, skipUid: number)
	local radius, out, up, spin = R.radius[i], R.out[i], R.up[i], R.spin[i]
	local ang = math.random() * math.pi * 2
	local dist = math.random() * SPREAD
	local impact = center + Vector3.new(math.cos(ang) * dist, 0, math.sin(ang) * dist)

	spawnTelegraph(impact, radius, TELEGRAPH + 0.2)

	-- After the telegraph lead, drop the warhead and detonate when it lands.
	task.delay(TELEGRAPH, function()
		local warhead = Instance.new("Part")
		warhead.Shape = Enum.PartType.Ball
		warhead.Size = Vector3.new(4, 4, 4)
		warhead.Color = Color3.fromRGB(28, 28, 34)
		warhead.Material = Enum.Material.Metal
		warhead.Anchored = true
		warhead.CanCollide = false
		warhead.CanQuery = false
		warhead.CanTouch = false
		warhead.CFrame = CFrame.new(impact + Vector3.new(0, DROP_HEIGHT, 0))
		warhead.Parent = workspace
		local trail = Instance.new("PointLight")
		trail.Color = Color3.fromRGB(255, 120, 50)
		trail.Range = 18
		trail.Brightness = 4
		trail.Parent = warhead
		TweenService:Create(warhead, TweenInfo.new(FALL_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			CFrame = CFrame.new(impact + Vector3.new(0, 2, 0)),
		}):Play()
		Debris:AddItem(warhead, FALL_TIME + 0.1)

		task.delay(FALL_TIME, function()
			-- Explosion flash (same Neon ball expand/fade as doBomb).
			local boom = Instance.new("Part")
			boom.Shape = Enum.PartType.Ball
			boom.Size = Vector3.new(5, 5, 5)
			boom.Color = Color3.fromRGB(255, 170, 60)
			boom.Material = Enum.Material.Neon
			boom.Transparency = 0.05
			boom.Anchored = true
			boom.CanCollide = false
			boom.CanQuery = false
			boom.CanTouch = false
			boom.CFrame = CFrame.new(impact + Vector3.new(0, 2, 0))
			boom.Parent = workspace
			TweenService:Create(boom, TweenInfo.new(0.4, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
				Size = Vector3.new(radius * 2, radius * 2, radius * 2),
				Transparency = 1,
			}):Play()
			Debris:AddItem(boom, 0.45)

			-- AoE fling with radial falloff — identical shape to doBomb.
			for _, p in Players:GetPlayers() do
				-- A ranked or first-race racer is not in this: the blast is the admin's, the lap is theirs.
				if p.UserId == skipUid or Import("RankGuard").protects(p) then continue end
				local kart = Karts.findByOwner(p.UserId)
				local pos = Karts.getPos(kart)
				if kart and pos then
					local flat = Vector3.new(pos.X - impact.X, 0, pos.Z - impact.Z)
					local d = flat.Magnitude
					if d <= radius then
						kart:SetAttribute("ShieldActive", nil)
						Effects.clearImmunity(kart)
						local dir = if flat.Magnitude > 1e-3 then flat.Unit else Vector3.new(1, 0, 0)
						local fall = 0.45 + 0.55 * (1 - d / radius)
						Effects.fling(kart, dir, out * fall, up * fall)
						Effects.tumble(kart, spin, 1.6)
					end
				end
			end
		end)
	end)
end

-- Rain `count(i)` rockets onto `center` over WINDOW seconds. skipUid is spared the
-- AoE (e.g. the admin caster) so a self-targeted rain doesn't nuke the admin — pass
-- a userId that should never be flung, or -1 to fling everyone in range.
function AdminRocketRain.rainOn(center: Vector3, i: number, skipUid: number)
	local count = R.count[i]
	for n = 0, count - 1 do
		-- Jitter each launch across the window so the rockets stagger, not salvo.
		local t = (n / math.max(1, count)) * WINDOW + math.random() * 0.25
		task.delay(t, function()
			fireRocket(center, i, skipUid)
		end)
	end
end

-- Duration the caller can use for status text / cleanup reasoning.
AdminRocketRain.duration = WINDOW + TELEGRAPH + FALL_TIME

return AdminRocketRain
