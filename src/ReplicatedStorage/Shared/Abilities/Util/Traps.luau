--!strict
--@title: Abilities.Util.Traps
--[[
	Shared scaffolding for "drop a thing on the road and watch it" trap
	abilities (OilSpill, SpikeStrip, TripMine, TNTDrop, ...).

	Architecture: traps are spawned on EVERY client (via OnActivated
	multicast). Each client also runs the trap's hit watcher, but the
	watcher only checks the LOCAL player's own kart against the trap.
	That gives us:

	  * Server is not authoritative for trap hits (server kart positions
	    lag the clients), so this avoids client-server sync issues.
	  * No duplicate triggers — only the victim's own client detects
	    their hit and applies the effect.
	  * Each client's kart integrator runs locally, so attribute / state
	    mutations on the victim's kart take effect on the right tick.

	Watcher flavors cover every existing trap:
	  watchPoint     — sphere around a moving point (puddle, mine center)
	  watchAnyPart   — sphere around any of N trigger parts (spikes)
	  watchSegment   — point-to-segment distance (tripwire laser)
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")
local CollectionService = game:GetService("CollectionService")

local Karts = require(script.Parent:WaitForChild("Karts"))
local Assets = require(script.Parent:WaitForChild("Assets"))

local Traps = {}

-- Centerline placement CFrame for a trap dropped behind a kart.
-- Prefers the kart's `BackMount` (or per-ability `AbilityMount_<id>`)
-- attachment when one exists — different kart sizes each get the
-- right rear offset that way. Falls back to math against the body for
-- karts that haven't been retrofitted with a mount.
--
-- `abilityId` is optional; pass it so a kart with a per-ability back
-- mount (e.g. `AbilityMount_TNTDrop`) can override the shared
-- `BackMount` for that one trap. Without it, only `BackMount` is
-- consulted.
function Traps.placementBehind(body: BasePart, behindStuds: number, downStuds: number?, kart: Model?, abilityId: string?): CFrame
	if kart then
		local mount = Karts.getMount(kart, abilityId or "", "back")
		if mount then
			-- Snap altitude down by `downStuds` so traps still tuck to
			-- the road when the artist-placed mount sits at axle height.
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

-- Recursively makes a spawned trap prop non-blocking: CanCollide off,
-- CanQuery off, CanTouch off across every descendant BasePart. Karts
-- drive THROUGH traps; the effect comes from the watcher, not physical
-- contact. Idempotent and safe to call on artist-authored Models.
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

-- Asset-or-procedural prop loader. Scrubs collision flags on the result
-- so the spawned prop never blocks a kart. Returns container, the
-- primary trigger part, and whether the asset was used.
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
	-- Called the first frame the local kart is inside the trap. The
	-- argument is the world point that triggered the check (local
	-- kart's body position for point/anyPart watchers; the closest
	-- point on the segment for segment watchers).
	onHit: (localKart: Model, hitPos: Vector3) -> (),
	-- True = after the local hit, destroy the trap container too. Used
	-- for tripwires that detonate-and-vanish on a single hit.
	destroyOnHit: boolean?,
}

-- Resolves the local player's kart Model. Returns nil if the local
-- player is the activator (you can't trip your own trap) or if the
-- local player has no kart in workspace.Karts.
local function localVictimKart(activatorId: number): Model?
	local lp = Players.LocalPlayer
	if not lp or lp.UserId == activatorId then return nil end
	return Karts.findByOwner(lp.UserId)
end

-- Core watcher. Subscribes a Heartbeat on `scope` that runs `testHit`
-- against the local kart's body each tick. Fires `onHit` once on first
-- hit and disconnects (a trap's effect fires once per drive-through;
-- the victim has to leave and re-enter to re-trigger).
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

-- Timer-based detonator (TNTDrop fuse). Fires on EVERY client (because
-- OnActivated multicasts), so the boom is visible to everyone. The
-- per-client knockback application uses Traps.applyLocalAoE so only
-- the affected client tweens its own kart.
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

-- Local-victim AoE: if the local player's kart is within `radius` of
-- `originPos`, runs `react(localKart)`. Activator client is skipped.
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

-- Convenience: scope wrapper that wires the prop's Destroying signal
-- into the scope and runs the container destructor on clean. Standard
-- for every trap.
function Traps.bindLifecycle(scope: any, container: Model)
	scope:Add(function()
		if container.Parent then container:Destroy() end
	end)
	scope:Connect(container.Destroying, function() scope:Clean() end)
end

-- Tag exported in case abilities want to mark their welded VFX parts as
-- "part of the trap, not a wall" for the integrator wallcast. Same
-- contract as WallClassify.KART_PROBE_TAG without the require cycle.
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
