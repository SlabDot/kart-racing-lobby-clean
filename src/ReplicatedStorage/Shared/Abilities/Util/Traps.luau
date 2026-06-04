--!strict
--@title: Abilities.Util.Traps
--[[
	Shared scaffolding for "drop a thing on the road and watch it" trap abilities
	(OilSpill, SpikeStrip, TripMine, TNTDrop, ...).

	Traps spawn on EVERY client (OnActivated multicast), but each client's hit
	watcher only checks the LOCAL player's own kart. So hits aren't server-
	authoritative (server kart positions lag), there are no duplicate triggers, and
	state mutations land on the right tick of the victim's own integrator.

	Watcher flavors:
	  watchPoint    — sphere around a moving point (puddle, mine center)
	  watchAnyPart  — sphere around any of N trigger parts (spikes)
	  watchSegment  — point-to-segment distance (tripwire laser)
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")
local CollectionService = game:GetService("CollectionService")

local Karts = require(script.Parent:WaitForChild("Karts"))
local Assets = require(script.Parent:WaitForChild("Assets"))

local Traps = {}

-- Centerline placement CFrame for a trap dropped behind a kart. Prefers the kart's
-- `BackMount` (or per-ability `AbilityMount_<id>` when `abilityId` is passed) so
-- each kart size gets the right rear offset; falls back to body math otherwise.
function Traps.placementBehind(body: BasePart, behindStuds: number, downStuds: number?, kart: Model?, abilityId: string?): CFrame
	if kart then
		local mount = Karts.getMount(kart, abilityId or "", "back")
		if mount then
			-- Snap down by `downStuds` so traps tuck to the road when an artist-placed
			-- mount sits at axle height.
			local cf = mount.WorldCFrame
			if downStuds and downStuds ~= 0 then
				cf = cf - Vector3.new(0, downStuds, 0)
			end
			return cf
		end
	end
	local look = body.CFrame.LookVector
	local pos = body.Position - look * behindStuds - Vector3.new(0, downStuds or 0, 0)
	return CFrame.lookAt(pos, pos + look)
end

function Traps.distToSegment(p: Vector3, a: Vector3, b: Vector3): number
	local ab = b - a
	local len2 = ab:Dot(ab)
	if len2 < 1e-6 then return (p - a).Magnitude end
	local t = math.clamp((p - a):Dot(ab) / len2, 0, 1)
	return (p - (a + ab * t)).Magnitude
end

function Traps.closestOnSegment(p: Vector3, a: Vector3, b: Vector3): Vector3
	local ab = b - a
	local len2 = ab:Dot(ab)
	if len2 < 1e-6 then return a end
	local t = math.clamp((p - a):Dot(ab) / len2, 0, 1)
	return a + ab * t
end

-- Makes a spawned trap prop non-blocking (Can* off on every descendant BasePart):
-- karts drive THROUGH traps, the effect comes from the watcher. Idempotent.
function Traps.scrubCollidable(inst: Instance)
	local stack: { Instance } = { inst }
	while #stack > 0 do
		local node = table.remove(stack) :: Instance
		if node:IsA("BasePart") then
			node.CanCollide = false
			node.CanQuery = false
			node.CanTouch = false
		end
		for _, child in node:GetChildren() do
			table.insert(stack, child)
		end
	end
end

export type LoadedProp = {
	container: Model,
	trigger: BasePart,
	fromAsset: boolean,
}

-- Asset-or-procedural prop loader; scrubs collision so the prop never blocks a
-- kart. Returns container, primary trigger part, and whether the asset was used.
function Traps.loadProp(
	abilityId: string,
	modelPath: string,
	placeCFrame: CFrame,
	buildProcedural: (placeCFrame: CFrame) -> (Model, BasePart)
): LoadedProp
	local clone = Assets.get(abilityId, modelPath)
	local result: LoadedProp
	if clone and clone:IsA("Model") then
		if clone.PrimaryPart then
			clone:PivotTo(placeCFrame)
		end
		clone.Parent = workspace
		local trigger = (clone.PrimaryPart or clone:FindFirstChildWhichIsA("BasePart")) :: BasePart
		result = { container = clone, trigger = trigger, fromAsset = true }
	else
		if clone then clone:Destroy() end
		local container, trigger = buildProcedural(placeCFrame)
		container.Parent = workspace
		result = { container = container, trigger = trigger, fromAsset = false }
	end
	Traps.scrubCollidable(result.container)
	return result
end

export type WatchOpts = {
	-- Called the first frame the local kart is inside the trap; arg is the world
	-- point that triggered (kart body for point/anyPart, closest segment point).
	onHit: (localKart: Model, hitPos: Vector3) -> (),
	-- True = destroy the trap container after the local hit (detonate-and-vanish).
	destroyOnHit: boolean?,
}

-- Local player's kart Model, or nil if they're the activator (can't trip your own
-- trap) or have no kart.
local function localVictimKart(activatorId: number): Model?
	local lp = Players.LocalPlayer
	if not lp or lp.UserId == activatorId then return nil end
	return Karts.findByOwner(lp.UserId)
end

-- Core watcher: Heartbeat on `scope` runs `testHit` against the local kart's body
-- each tick, fires `onHit` once on first hit (re-enter to re-trigger).
local function watchLocal(
	scope: any,
	activatorId: number,
	container: Model,
	opts: WatchOpts,
	testHit: (kartBody: BasePart) -> Vector3?
)
	local victimKart = localVictimKart(activatorId)
	if not victimKart then return end
	local victimBody = Karts.getBody(victimKart)
	if not victimBody then return end

	local fired = false
	scope:Connect(RunService.Heartbeat, function()
		if fired or not container.Parent then return end
		if not victimBody.Parent then
			-- Kart respawned — re-resolve so the watcher survives.
			victimKart = localVictimKart(activatorId)
			if not victimKart then return end
			local b = Karts.getBody(victimKart)
			if not b then return end
			victimBody = b
		end
		local hit = testHit(victimBody)
		if not hit then return end
		fired = true
		opts.onHit(victimKart :: Model, hit)
		if opts.destroyOnHit and container.Parent then
			container:Destroy()
		end
	end)
end

function Traps.watchPoint(
	scope: any,
	activatorId: number,
	container: Model,
	getPoint: () -> Vector3,
	radius: number,
	opts: WatchOpts
)
	watchLocal(scope, activatorId, container, opts, function(body)
		local p = getPoint()
		return if (body.Position - p).Magnitude <= radius then body.Position else nil
	end)
end

function Traps.watchAnyPart(
	scope: any,
	activatorId: number,
	container: Model,
	parts: { BasePart },
	radius: number,
	opts: WatchOpts
)
	watchLocal(scope, activatorId, container, opts, function(body)
		local kPos = body.Position
		for _, part in parts do
			if not part.Parent then continue end
			if (part.Position - kPos).Magnitude <= radius then
				return part.Position
			end
		end
		return nil
	end)
end

function Traps.watchSegment(
	scope: any,
	activatorId: number,
	container: Model,
	getA: () -> Vector3,
	getB: () -> Vector3,
	radius: number,
	opts: WatchOpts
)
	watchLocal(scope, activatorId, container, opts, function(body)
		local a, b = getA(), getB()
		if Traps.distToSegment(body.Position, a, b) > radius then return nil end
		return Traps.closestOnSegment(body.Position, a, b)
	end)
end

-- Timer-based detonator (TNTDrop fuse). Fires on every client so the boom is
-- visible to all; per-client knockback goes through Traps.applyLocalAoE.
function Traps.fuse(
	container: Model,
	trigger: BasePart,
	seconds: number,
	onDetonate: (detonationPos: Vector3) -> ()
)
	task.delay(seconds, function()
		if not container.Parent then return end
		local pos = trigger.Position
		onDetonate(pos)
		if container.Parent then container:Destroy() end
	end)
end

-- Local-victim AoE: runs `react(localKart)` if the local kart is within `radius`
-- of `originPos`. Activator client is skipped.
function Traps.applyLocalAoE(activatorId: number, originPos: Vector3, radius: number, react: (kart: Model) -> ())
	local victim = localVictimKart(activatorId)
	if not victim then return end
	local body = Karts.getBody(victim)
	if not body then return end
	if (body.Position - originPos).Magnitude <= radius then
		react(victim)
	end
end

function Traps.lifetime(container: Instance, seconds: number)
	Debris:AddItem(container, seconds)
end

-- Wires the prop's Destroying signal into the scope and destroys the container on
-- clean. Standard for every trap.
function Traps.bindLifecycle(scope: any, container: Model)
	scope:Add(function()
		if container.Parent then container:Destroy() end
	end)
	scope:Connect(container.Destroying, function() scope:Clean() end)
end

-- Marks welded VFX parts as "part of the trap, not a wall" for the integrator
-- wallcast. Same contract as WallClassify.KART_PROBE_TAG, without the require cycle.
Traps.KART_PROBE_TAG = "KartProbe"

function Traps.tagAsKartProbe(inst: Instance)
	for _, d in inst:GetDescendants() do
		if d:IsA("BasePart") then
			CollectionService:AddTag(d, Traps.KART_PROBE_TAG)
		end
	end
	if inst:IsA("BasePart") then
		CollectionService:AddTag(inst, Traps.KART_PROBE_TAG)
	end
end

return Traps
