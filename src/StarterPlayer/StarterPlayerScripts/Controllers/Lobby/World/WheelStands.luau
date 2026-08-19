--!strict
--@title: WheelStands
--[[@description:
	The prize wheels standing over the lobby's wheel pads (Workspace.Lobby.GoldenWheelDisplay,
	Workspace.Lobby.BasicWheelDisplay). Each floats, turns on its own axle, swings to face whoever is
	looking at it, rises and spins up while somebody is stood at it, and is kicked into a real spin when
	its pad is pressed -- which opens the shop parked on the Wheels shelf, at that stand's own card.

	Client-only, and the wheels are never touched on the server: they are anchored props nobody can reach,
	so turning them here costs nothing on the wire and every player sees a smooth wheel regardless of ping.

	Nothing found (match place, or a lobby that hasn't streamed in) = nothing to bind.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Controllers = script:FindFirstAncestor("Controllers")
local InteractionController = require(Controllers:WaitForChild("InteractionController"))
local Shared = Controllers:WaitForChild("Shared")
local UIAnim = require(Shared:WaitForChild("UIAnim"))
local PerfMode = require(Shared:WaitForChild("PerfMode"))
local Panels = Controllers:WaitForChild("Lobby"):WaitForChild("Panels")
local ExclusiveShopController = require(Panels:WaitForChild("ExclusiveShopController"))
local ShopWheels = require(Panels:WaitForChild("ShopWheels"))

local WheelStands = {}

local SHOP_TAB = "Wheels"
-- The pads in Workspace.Lobby.Shops carry these as their Action; LobbyUIController's plain "shop" opens
-- the same panel at the top of the page, which is a different thing to being sent to this shelf. The
-- shelf holds both wheels, so each stand names its own crate rather than dropping the player at the top
-- of a section where both are on screen.
local STANDS = {
	{ root = "GoldenWheelDisplay", wheel = "Golden Wheel", action = "shop-wheels", crate = "crate_gold" },
	{ root = "BasicWheelDisplay", wheel = "Basic Wheel", action = "shop-wheels-basic", crate = "crate_basic" },
}

-- Degrees per second. IDLE is deliberately slow enough to read as a prop that is alive rather than as
-- something running: the wheel is across the room from most of the lobby and a fast idle reads as noise.
local IDLE_SPIN = 10
local NEAR_SPIN = 48
local PRESS_SPIN = 540
-- Exponential approach, so walking up ramps the wheel instead of stepping it. The press sets the rate
-- outright and then rides this back down, which is what makes a kick read as a wheel being let go.
local SPIN_APPROACH = 1.8

-- RANGES, in studs, and every one of them overridable by an attribute of the same name on the stand --
-- the room gets rearranged in Studio and a distance that has to be found in code is a distance nobody
-- retunes. Defaults are what the lobby wants today.
--   NearRange  the "somebody is at it" band: full frame rate, spun up, lifted, beam brightened
--   MidRange   still worth animating, but nobody is reading it: dropped to MID_HZ
--   SpinRange  past this it does not move at all
local NEAR_RANGE = 18 -- matches the pad's own prompt range closely enough to feel like one event
local MID_RANGE = 70
local CULL_RANGE = 220
-- Update rates outside the near band. A wheel forty studs away turning at 24Hz is indistinguishable from
-- one turning at 144, and the difference is ~5x the PivotTo calls -- which is the entire cost of this
-- module. Time is carried in the accumulator, so a slower tick turns exactly as far per second.
local MID_HZ = 24
local FAR_HZ = 8
-- Perf mode never gets more than this, at any distance (docs: perf-mode-bundle -- one flag, each
-- consumer decides what it drops).
local PERF_HZ = 30
local PERF_RANGE_SCALE = 0.6
-- How far past the edge of the screen the stand can sit and still be worth turning. Generous because the
-- test is its CENTRE and the wheel is ~7.5 studs across: cull on the centre alone and the disc pops as
-- its edge is still leaving frame.
local SCREEN_MARGIN = 200

-- The wheel hangs over its base with nothing holding it up, so it HOVERS: the difference between a prop
-- that is placed and one that is floating there. Studs, and world-vertical -- a disc mounted at a yaw
-- would slide sideways as well as up if it bobbed along its own axes.
local BOB_RISE = 0.45
local BOB_PERIOD = 3.4
-- It also LIFTS toward whoever walks up, on the same eased proximity value the beam brightens with, so
-- approaching is one gesture rather than three effects starting at once.
local NEAR_LIFT = 0.6
-- How hard it swings to face you. Deliberately soft: the wheel should look like it noticed, not like it
-- is tracking -- and the whole lobby walks past it, so a snappy one would twitch all day.
local FACE_RATE = 2.5

local BEAM_GAIN = 2.2
local GLOW_RATE = 5

type Spin = {
	wheel: Model,
	hub: CFrame, -- the axle: bounding-box centre, oriented with the model
	center: Vector3,
	restRel: CFrame, -- the authored pose expressed against that hub
	turn: (number) -> CFrame,
	restHeading: number?, -- where the face points as authored; nil = an axle with no heading to turn
	beams: { { beam: Beam, brightness: number } },
	near: number,
	mid: number,
	cull: number,
	idleSpin: number,
	nearSpin: number,
}

type Stand = {
	rootName: string,
	wheelName: string,
	crate: string,
	-- HELD, and only re-found once the stand we have is gone. The lookup is a recursive walk and the poll
	-- below runs for the whole session: sweeping the lobby every second to re-find a model that never
	-- moved is the sort of thing that costs nothing until the room gets big.
	root: Model?,
	tuned: Model?,
	spin: Spin?,
	angle: number,
	rate: number,
	glow: number,
	appliedGlow: number,
	-- Time owed to the wheel since it was last moved. Everything eases off THIS rather than the frame's
	-- own dt, so dropping to 8Hz slows the tick without slowing the wheel.
	owed: number,
	-- How far the wheel is currently turned off its AUTHORED heading. Kept as an offset rather than an
	-- absolute bearing so the designer's placement stays the thing it swings around.
	yaw: number,
}

local stands: { Stand } = {}
-- Latched rather than asked per frame: PerfMode.on() is a function call in the hot path and the answer
-- changes about once a session.
local perf = false

-- Which way the disc lies, measured rather than assumed: the axle is whichever local axis the model is
-- thinnest on. A re-import that lands the mesh on a different axis still turns flat instead of tumbling.
local AXLE_X, AXLE_Y, AXLE_Z = 1, 2, 3

local function axleOf(size: Vector3): number
	if size.Z <= size.X and size.Z <= size.Y then
		return AXLE_Z
	elseif size.Y <= size.X then
		return AXLE_Y
	end
	return AXLE_X
end

local function turnOn(axle: number): (number) -> CFrame
	if axle == AXLE_Z then
		return function(t)
			return CFrame.Angles(0, 0, t)
		end
	elseif axle == AXLE_Y then
		return function(t)
			return CFrame.Angles(0, t, 0)
		end
	end
	return function(t)
		return CFrame.Angles(t, 0, 0)
	end
end

local function axleVector(cf: CFrame, axle: number): Vector3
	if axle == AXLE_Z then
		return cf.ZVector
	elseif axle == AXLE_Y then
		return cf.YVector
	end
	return cf.XVector
end

-- Which END of the axle is the wheel's FACE. A disc has two, and the far side of the golden one is a deep
-- BackSeal -- turning the wrong end toward the player is a wheel showing its back. Taken off the art's
-- own naming (RoundRingFront, InsideWheelFront) rather than a hardcoded sign, because the sign is a
-- property of how the mesh was exported and flips on a re-import. A wheel with no named front is
-- symmetric and either end will do.
local function faceSign(wheel: Model, hub: CFrame, dir: Vector3): number
	for _, inst in wheel:GetDescendants() do
		if inst:IsA("BasePart") and string.find(inst.Name, "Front") then
			local along = (inst.Position - hub.Position):Dot(dir)
			if math.abs(along) > 1e-3 then
				return if along > 0 then 1 else -1
			end
		end
	end
	return 1
end

-- The heading a direction reads as, for the shortest-way-round comparison below. Flattened onto the
-- floor: the wheel turns to face you, it does not tip to look up at you.
local function headingOf(v: Vector3): number?
	local flat = Vector3.new(v.X, 0, v.Z)
	-- An axle that points straight up has no heading to turn -- a wheel lying flat like a roulette table
	-- is already facing everybody, and nudging it would just make it wander.
	return if flat.Magnitude > 1e-3 then math.atan2(flat.X, flat.Z) else nil
end

local function findRoot(stand: Stand): Model?
	local held = stand.root
	if held and held.Parent then
		return held
	end
	-- Scoped to the lobby where there is one; Workspace is a far bigger tree to walk for a prop that
	-- lives in one room.
	local scope: Instance = Workspace:FindFirstChild("Lobby") or Workspace
	local found = scope:FindFirstChild(stand.rootName, true)
	stand.root = if found and found:IsA("Model") then found :: Model else nil
	return stand.root
end

local function wheelIn(stand: Stand, root: Model): Model?
	local named = root:FindFirstChild(stand.wheelName)
	if named and named:IsA("Model") then
		return named :: Model
	end
	return root:FindFirstChildWhichIsA("Model")
end

-- A tunable off the stand, so the ranges and speeds are Studio properties rather than a code edit.
local function tuning(root: Model, name: string, fallback: number): number
	local value = root:GetAttribute(name)
	return if type(value) == "number" and value > 0 then value :: number else fallback
end

local function capture(stand: Stand, root: Model)
	local wheel = wheelIn(stand, root)
	if not wheel then
		warn(`[WheelStands] {root:GetFullName()} has no wheel model to turn`)
		stand.spin = nil
		return
	end
	local hub, size = wheel:GetBoundingBox()
	local axle = axleOf(size)
	local dir = axleVector(hub, axle)
	local beams: { { beam: Beam, brightness: number } } = {}
	-- Off the whole STAND, not the wheel: the light the prop stands in belongs to the base.
	for _, inst in root:GetDescendants() do
		if inst:IsA("Beam") then
			table.insert(beams, { beam = inst, brightness = inst.Brightness })
		end
	end
	local near = tuning(root, "NearRange", NEAR_RANGE)
	local cull = tuning(root, "SpinRange", CULL_RANGE)
	stand.spin = {
		wheel = wheel,
		hub = hub,
		center = hub.Position,
		near = near,
		-- Clamped into order rather than trusted: these are three numbers a designer sets independently,
		-- and a MidRange under NearRange would put the far tick rate on the band you are stood in.
		mid = math.clamp(tuning(root, "MidRange", MID_RANGE), near, cull),
		cull = math.max(cull, near),
		idleSpin = tuning(root, "SpinDegreesPerSecond", IDLE_SPIN),
		nearSpin = tuning(root, "NearSpinDegreesPerSecond", NEAR_SPIN),
		-- Captured against the hub rather than kept as a world pose, so a turn is one multiply per frame
		-- and the authored placement survives however far the wheel has been spun since.
		restRel = hub:Inverse() * wheel:GetPivot(),
		turn = turnOn(axle),
		restHeading = headingOf(dir * faceSign(wheel, hub, dir)),
		beams = beams,
	}
end

-- Where the player is standing, falling back to the camera so a lobby cutscene framing a stand still
-- shows it turning.
local function eye(): Vector3?
	local character = Players.LocalPlayer.Character
	local root = character and (character.PrimaryPart or character:FindFirstChild("HumanoidRootPart"))
	if root and root:IsA("BasePart") then
		return root.Position
	end
	local camera = Workspace.CurrentCamera
	return if camera then camera.CFrame.Position else nil
end

-- Is the stand anywhere a player could see it? The cheapest cull there is: a wheel behind you costs one
-- viewport projection instead of a facing solve, a bob, a spin and a PivotTo.
local function onScreen(center: Vector3): boolean
	local camera = Workspace.CurrentCamera
	if not camera then
		return true -- no camera to cull against; better a wheel that turns than one that never does
	end
	local point, inFrame = camera:WorldToViewportPoint(center)
	if inFrame then
		return true
	end
	if point.Z <= 0 then
		return false -- behind the camera
	end
	local size = camera.ViewportSize
	return point.X > -SCREEN_MARGIN
		and point.X < size.X + SCREEN_MARGIN
		and point.Y > -SCREEN_MARGIN
		and point.Y < size.Y + SCREEN_MARGIN
end

local function step(stand: Stand, at: Vector3?, dt: number)
	local s = stand.spin
	if not s then
		return
	end
	if not s.wheel.Parent then
		stand.spin = nil -- streamed out; the poll below re-captures the replacement
		return
	end

	local distance = if at then (s.center - at).Magnitude else 0
	local cull = if perf then s.cull * PERF_RANGE_SCALE else s.cull
	if distance > cull or not onScreen(s.center) then
		-- Dropped rather than banked. Time owed across a spell nobody could see it would be spent in one
		-- frame the moment it came back -- the wheel jumping, the yaw snapping to wherever the player now
		-- stands. Resuming from where it was left is both cheaper and what a prop should look like.
		stand.owed = 0
		return
	end

	local near = distance <= s.near
	-- LOD. The whole cost of this module is the PivotTo below, so the lever is how often it runs: full
	-- rate for somebody stood at it, and progressively less for a wheel that is only scenery.
	local interval = if near then 0 elseif distance <= s.mid then 1 / MID_HZ else 1 / FAR_HZ
	if perf then
		interval = math.max(interval, 1 / PERF_HZ)
	end
	stand.owed += dt
	if stand.owed < interval then
		return
	end
	dt, stand.owed = stand.owed, 0

	stand.rate += ((if near then s.nearSpin else s.idleSpin) - stand.rate) * math.min(1, dt * SPIN_APPROACH)
	stand.angle += math.rad(stand.rate) * dt
	stand.glow += ((if near then 1 else 0) - stand.glow) * math.min(1, dt * GLOW_RATE)

	-- FACING. The wheel swings on the vertical through its own hub until its face is pointed at the
	-- player, easing rather than snapping -- this is a prop noticing you, and a wheel that tracks you
	-- exactly reads as a security camera. Applied to the whole rest pose, so the axle turns with it and
	-- the spin below is still about the face the player is looking at.
	if s.restHeading and at then
		local want = headingOf(at - s.center)
		if want then
			-- Shortest way round, wrapped into [-pi, pi]: without this a wheel facing a hair past due
			-- south takes the long way round the moment the player crosses behind it.
			local off = ((want - s.restHeading - stand.yaw + math.pi) % (math.pi * 2)) - math.pi
			stand.yaw += off * math.min(1, dt * FACE_RATE)
		end
	end

	-- Translation composed on the LEFT so it lands in world space; folded into the same PivotTo as the
	-- turn, because two writes a frame would have the second one fighting the first.
	local lift = BOB_RISE * math.sin(os.clock() * math.pi * 2 / BOB_PERIOD) + NEAR_LIFT * stand.glow
	local center = s.center
	local swing = CFrame.new(0, lift, 0)
		* CFrame.new(center)
		* CFrame.Angles(0, stand.yaw, 0)
		* CFrame.new(-center)
	s.wheel:PivotTo(swing * s.hub * s.turn(stand.angle) * s.restRel)

	-- The beam is the only thing here that writes an authored property, so it is skipped outright on a
	-- device already dropping frames rather than being written at a coarser rate.
	if perf or #s.beams == 0 then
		return
	end
	if math.abs(stand.glow - stand.appliedGlow) < 0.005 then
		return
	end
	stand.appliedGlow = stand.glow
	for _, entry in s.beams do
		entry.beam.Brightness = entry.brightness * (1 + (BEAM_GAIN - 1) * stand.glow)
	end
end

function WheelStands:Init()
	for _, def in STANDS do
		local stand: Stand = {
			rootName = def.root,
			wheelName = def.wheel,
			crate = def.crate,
			root = nil,
			tuned = nil,
			spin = nil,
			angle = 0,
			rate = IDLE_SPIN,
			glow = 0,
			appliedGlow = -1,
			owed = 0,
			yaw = 0,
		}
		table.insert(stands, stand)

		InteractionController.registerPanel(def.action, function()
			-- The stand advertises, the shelf sells: the press is a trip to the Wheels section rather than
			-- a purchase prompt off a prop, for the same reason the ability wall deep-links into the
			-- garage. Asked BEFORE the open, which runs the shelf's own wake-up synchronously and is where
			-- a held request is consumed.
			ShopWheels.focus(stand.crate)
			ExclusiveShopController.OpenTo(SHOP_TAB)
			if stand.spin then
				stand.rate = PRESS_SPIN
			end
		end)
	end
end

function WheelStands:Start()
	perf = PerfMode.on()
	PerfMode.onChanged(function()
		perf = PerfMode.on()
	end)

	-- Off the lifecycle thread: the lobby streams in long after the client boots, and the boot must never
	-- wait on world content that may not exist in this place at all.
	task.spawn(function()
		local deadline = os.clock() + 60
		while true do
			local anyFound = false
			for _, stand in stands do
				local root = findRoot(stand)
				if not root then
					continue
				end
				anyFound = true
				-- Connected once per stand, not per capture: the tunables are read at capture, so a Studio
				-- edit to a range would otherwise not land until the model streamed out and back.
				if root ~= stand.tuned then
					stand.tuned = root
					root.AttributeChanged:Connect(function()
						if root.Parent then
							capture(stand, root)
						end
					end)
				end
				-- Re-captured whenever the wheel we are holding is gone: a streaming cycle hands back a
				-- NEW model, and the pose we measured belongs to the one that left.
				local held = stand.spin
				if not held or not held.wheel:IsDescendantOf(root) then
					capture(stand, root)
				end
			end
			if not anyFound and os.clock() > deadline then
				return -- no stands in this place; stop polling for them
			end
			task.wait(1)
		end
	end)

	RunService.RenderStepped:Connect(function(dt)
		-- Asked per frame rather than latched: the setting is a toggle a player can find mid-session, and
		-- a wheel left frozen until rejoin is the same bug as one that never started.
		if UIAnim.isReduced() then
			return
		end
		local at = eye()
		for _, stand in stands do
			step(stand, at, dt)
		end
	end)
end

return WheelStands
