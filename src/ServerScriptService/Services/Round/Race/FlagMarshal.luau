--@title: FlagMarshal
--[[@description:
	The start-line flag marshal, server half: the TIMELINE and nothing else. He walks out from Spawn
	to Center, raises the flag and holds it up — the countdown gates on that (3-2-1 only runs once the
	flag is UP), then GO drops it. Every frame of the show — the walk, the ground pose, the clips —
	runs on each client (Controllers/Race/FlagMarshalController) off four timestamps published as
	attributes on the rig. This used to PivotTo the whole rig every frame and animate it server-side,
	which streamed a 15-part assembly to the entire layer for ~4s of every match to draw something
	each client can draw for itself.

	The stamps are absolute server time, so a client that streams the rig in mid-sequence (a late
	spectator) picks the show up where it already is. Driven by Match around the Loading→Countdown
	boundary; nil-safe (no FlagMarshal folder → plain countdown).
]]

local CollectionService = game:GetService("CollectionService")
local ServerScriptService = game:GetService("ServerScriptService")

local KartCollisionGroups = require(ServerScriptService.Services.KartService.Physics.Groups)

local FlagMarshal = {}

-- Read by the client controller. The tag is what makes a rig a LIVE marshal: it goes on at begin and
-- off at finish, so an idle arena copy is never animated.
FlagMarshal.TAG = "FlagMarshalRig"
FlagMarshal.ATTR_WALK = "MarshalWalkAt"
FlagMarshal.ATTR_RAISE = "MarshalRaiseAt"
FlagMarshal.ATTR_UP = "MarshalUpAt"
FlagMarshal.ATTR_GO = "MarshalGoAt"

local PRE_WALK_IDLE = 0.6 -- beat at the spawn spot before he sets off
local WALK_TIME = 2.2 -- Spawn → Center travel
-- The authored raise clip is 2.0s and the controller crossfades the looped hold in one BLEND early so
-- the flag never dips between them, so the flag reads as UP this long after he reaches the line.
local RAISE_TIME = 1.65
-- How early the caller must fire `go()` for the flag to reach the BOTTOM of its swing on the GO beat:
-- the wind-up runs before the drop, so starting the clip at GO lands the drop a beat late.
FlagMarshal.GO_LEAD = 0.45

type Nodes = { rig: Model, spawn: BasePart, center: BasePart }

-- Karts drive THROUGH him and he never blocks a query/touch. The COLLISION GROUP is what makes that
-- true rather than the flags: he carries a Humanoid, and a Humanoid re-enables CanCollide on the limbs
-- it owns whatever we set here. KartVisual ("KartGhost") is the group a seated rider already wears —
-- non-collidable with every registered group including Default, so he also drops out of the kart sim's
-- wall/ground casts (which run on the Kart group). That matters more now than it did: the server
-- leaves him parked under the map and it is each CLIENT that walks him onto the start line, so the
-- only sim he can ever obstruct is the local player's own.
--
-- The root is anchored because the client drives the pivot: an unanchored one is the server's to
-- simulate and would fight it. Limbs stay unanchored — an anchored part ignores its Motor6D, which
-- would freeze the animation.
local function makePassive(rig: Model)
	for _, d in rig:GetDescendants() do
		if d:IsA("BasePart") then
			KartCollisionGroups.prepareKartVisualPart(d)
		end
	end
	local root = rig:FindFirstChild("HumanoidRootPart")
	if root and root:IsA("BasePart") then
		root.Anchored = true
	elseif rig.PrimaryPart then
		rig.PrimaryPart.Anchored = true
	end
	local hum = rig:FindFirstChildOfClass("Humanoid")
	if hum then
		hum.EvaluateStateMachine = false
		hum.AutoRotate = false
	end
end

export type Handle = {
	awaitFlagUp: (timeout: number?) -> (),
	go: () -> (),
	finish: () -> (),
}

-- Publish the walk-out timeline and hand back a control handle. Returns nil when the nodes are
-- incomplete (no rig / markers), so the caller just runs a plain countdown.
function FlagMarshal.begin(nodes: Nodes?): Handle?
	if not nodes then
		return nil
	end
	local rig, spawnPart, centerPart = nodes.rig, nodes.spawn, nodes.center
	if not (rig and spawnPart and centerPart) then
		return nil
	end

	makePassive(rig)

	local now = workspace:GetServerTimeNow()
	local walkAt = now + PRE_WALK_IDLE
	local raiseAt = walkAt + WALK_TIME
	local upAt = raiseAt + RAISE_TIME
	rig:SetAttribute(FlagMarshal.ATTR_GO, nil) -- a shared arena hands out a fresh copy, an exclusive one doesn't
	rig:SetAttribute(FlagMarshal.ATTR_WALK, walkAt)
	rig:SetAttribute(FlagMarshal.ATTR_RAISE, raiseAt)
	rig:SetAttribute(FlagMarshal.ATTR_UP, upAt)
	CollectionService:AddTag(rig, FlagMarshal.TAG)

	-- Gate on our OWN clock, not the published stamp: os.clock never steps and this only ever asks
	-- "has the flag had time to go up yet".
	local upAtClock = os.clock() + (upAt - now)
	local dead = false

	local self = {}

	function self.awaitFlagUp(timeout: number?)
		local deadline = os.clock() + (timeout or 8)
		while not dead and os.clock() < upAtClock and os.clock() < deadline do
			task.wait(0.05)
		end
	end

	function self.go()
		if dead or not rig.Parent then
			return
		end
		rig:SetAttribute(FlagMarshal.ATTR_GO, workspace:GetServerTimeNow())
	end

	function self.finish()
		dead = true
		if not rig.Parent then
			return
		end
		CollectionService:RemoveTag(rig, FlagMarshal.TAG)
		for _, a in { FlagMarshal.ATTR_WALK, FlagMarshal.ATTR_RAISE, FlagMarshal.ATTR_UP, FlagMarshal.ATTR_GO } do
			rig:SetAttribute(a, nil)
		end
	end

	return self
end

return FlagMarshal
