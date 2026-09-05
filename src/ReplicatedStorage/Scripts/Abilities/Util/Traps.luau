--!strict
--@title: Abilities.Util.Traps
-- Scaffolding for "drop a thing on the road and watch it" traps (OilSpill, SpikeStrip, ...).
-- Spawns on every client, but each watcher only checks the local kart, so hits are victim-authoritative.
-- Watchers: watchPoint (moving point), watchAnyPart (N parts), watchSegment (tripwire laser).

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")
local CollectionService = game:GetService("CollectionService")

local Karts = require(script.Parent:WaitForChild("Karts"))
local Assets = require(script.Parent:WaitForChild("Assets"))
local Threat = require(script.Parent:WaitForChild("Threat"))
local MatchScene = require(script.Parent.Parent.Parent:WaitForChild("MatchScene"))

local Traps = {}

-- Placement CFrame for a trap dropped behind a kart. Prefers the BackMount (or
-- AbilityMount_<id>), else body math.
function Traps.placementBehind(body: BasePart, behindStuds: number, downStuds: number?, kart: Model?, abilityId: string?): CFrame
	if kart then
		local mount = Karts.getMount(kart, abilityId or "", "back")
		if mount then
			-- Snap down so traps tuck to the road when the mount sits at axle height.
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

-- Make a trap prop non-blocking (Can* off on every descendant BasePart): karts drive
-- through traps, the effect comes from the watcher. Idempotent.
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

-- Asset-or-procedural prop loader; scrubs collision. Returns container, trigger part,
-- and whether the asset was used. Pass `skinId` or the DROPPED prop stays the base art while the
-- held prop and the garage preview (both of which resolve it themselves) show the skin's.
function Traps.loadProp(
	abilityId: string,
	modelPath: string,
	placeCFrame: CFrame,
	buildProcedural: (placeCFrame: CFrame) -> (Model, BasePart),
	skinId: string?
): LoadedProp
	local clone = Assets.get(abilityId, modelPath, skinId)
	local result: LoadedProp
	if clone and clone:IsA("Model") then
		if clone.PrimaryPart then
			clone:PivotTo(placeCFrame)
		end
		clone.Parent = MatchScene.localPropsParent()
		local trigger = (clone.PrimaryPart or clone:FindFirstChildWhichIsA("BasePart")) :: BasePart
		result = { container = clone, trigger = trigger, fromAsset = true }
	else
		if clone then clone:Destroy() end
		local container, trigger = buildProcedural(placeCFrame)
		container.Parent = MatchScene.localPropsParent()
		result = { container = container, trigger = trigger, fromAsset = false }
	end
	Traps.scrubCollidable(result.container)
	return result
end

export type WatchOpts = {
	-- Fired the first frame the local kart is inside the trap; arg = triggering world point.
	onHit: (localKart: Model, hitPos: Vector3) -> (),
	-- True = destroy the container after the local hit (detonate-and-vanish).
	destroyOnHit: boolean?,
	-- Clearance that makes a GROUND-LEVEL trap miss: jump it and it doesn't trip, and it stays armed
	-- for the landing. Absent = the trap catches the kart at any height.
	airDodgeStuds: number?,
}

-- Local player's kart, or nil if they're the activator (can't trip your own trap) or one of
-- their teammates. Traps resolve their victim here rather than through Karts.opponents, so the
-- friendly-fire rule has to be repeated.
local function localVictimKart(activatorId: number): Model?
	local lp = Players.LocalPlayer
	if not lp or lp.UserId == activatorId then return nil end
	local kart = Karts.findByOwner(lp.UserId)
	if Karts.isFriendly(activatorId, kart) then return nil end
	return kart
end

-- Core watcher: Heartbeat runs `testHit` against the local kart each tick, fires `onHit`
-- once on first hit (re-enter to re-trigger).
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

	-- Past the victim resolve, so this marks only traps that can actually hit THIS player — the same
	-- filter the watcher itself runs, which is why the rear markers need no ability knowledge.
	Threat.mark(container, activatorId)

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
		-- Tested per tick, not at resolve time: a shielded kart drives over the trap without
		-- tripping it, and the trap is still armed for them once the bubble drops.
		if Karts.isImmune(victimKart) then return end
		if opts.airDodgeStuds and Karts.airHeight(victimKart) > opts.airDodgeStuds then return end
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
	if not victim or Karts.isImmune(victim) then return end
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

-- Mark welded VFX parts as "part of the trap, not a wall" for the integrator wallcast.
-- Same contract as WallClassify.KART_PROBE_TAG, without the require cycle.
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
