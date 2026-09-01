--@title: SpotlightWatcher
--[[@description:
	Swivels every model tagged `SpotlightWatch` to follow the local player while they are lobby-side
	and in range, easing back to its authored aim otherwise. A fixture opts in by carrying the tag and
	a `Handle` part (the fixed bracket). Cosmetic and client-local: the parts are anchored props, so
	nothing is replicated and no other client sees this one's lamps move.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local MotionTuning = Import("MotionTuning")
local PlayerState = Import("PlayerState")

local TAG = "SpotlightWatch"
local HANDLE_NAME = "Handle"

local TRACK_RANGE = 90
local MAX_SWING = math.rad(55)
local MAX_PITCH_SIN = 0.85
local TURN_RATE = 5

local STREAM_TIMEOUT = 30
local POLL = 0.25
local SETTLE_POLLS = 2
local MIN_PARTS = 3

local SpotlightWatcher = {}

local TRACK_RANGE_SQ = TRACK_RANGE * TRACK_RANGE
-- How close the aim has to be to the authored one before the fixture counts as parked (see step).
local SETTLED_DOT = 1 - 1e-6
-- The cone test as a dot product: acos ran per in-range fixture per frame for an angle only ever
-- compared against one constant.
local COS_MAX_SWING = math.cos(MAX_SWING)
-- Below this much turn there is nothing to see -- 1e-8 of dot is ~0.008 degrees, which at the far end
-- of TRACK_RANGE is a hundredth of a stud. A player standing still converges past it in a few frames
-- and the fixture then costs no writes at all until they move again.
local WRITE_DOT = 1 - 1e-8

-- Parts and offsets are PARALLEL ARRAYS rather than one part->offset map: this is walked per fixture
-- per frame, and an array walk is a good deal cheaper than hashing an instance each time.
type Lamp = {
	hinge: Vector3,
	rest: Vector3,
	dir: Vector3,
	parts: { BasePart },
	offsets: { CFrame },
	settled: boolean,
}

-- Weak keyed, because these fixtures stream out and back in for the whole session and a bind ledger
-- must not be what keeps a dead model alive. It does the real work for `pending`, whose value is a
-- bare boolean; `lamps` is reclaimed by unbind below, since a Lamp holds its parts and a part holds
-- its parent chain — the weak key there is a net under that, not a substitute for it.
local lamps: { [Instance]: Lamp } = setmetatable({}, { __mode = "k" }) :: any
local pending: { [Instance]: boolean } = setmetatable({}, { __mode = "k" }) :: any
local wantRunning = false
local stepConn: RBXScriptConnection? = nil

local function volume(part: BasePart): number
	return part.Size.X * part.Size.Y * part.Size.Z
end

-- The Handle is the bracket buried in the wall; it must never move. Everything else turns about the
-- point where the lamp barrel crosses the bracket's plane, which is the joint the real fixture hangs on.
local function build(model: Model): Lamp?
	local handle = model:FindFirstChild(HANDLE_NAME, true)
	if not (handle and handle:IsA("BasePart")) then
		warn("[SpotlightWatcher] " .. model:GetFullName() .. " has no " .. HANDLE_NAME .. " part; not animating it")
		return nil
	end

	local moving: { BasePart } = {}
	local barrel: BasePart? = nil
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") and d ~= handle then
			table.insert(moving, d)
			if not barrel or volume(d) > volume(barrel) then
				barrel = d
			end
		end
	end
	if not barrel or #moving < 2 then
		return nil
	end

	local head = Vector3.zero
	for _, part in moving do
		if part ~= barrel then
			head += part.Position
		end
	end
	local axis = barrel.CFrame.LookVector
	local toLens = head / (#moving - 1) - barrel.Position
	local aim = if toLens:Dot(axis) < 0 then -axis else axis

	local normal = handle.CFrame.LookVector
	local denom = aim:Dot(normal)
	local hinge = if math.abs(denom) > 1e-3
		then barrel.Position + aim * ((handle.Position - barrel.Position):Dot(normal) / denom)
		else barrel.Position - aim * barrel.Size.Z * 0.5

	local base = CFrame.lookAt(hinge, hinge + aim)
	local offsets: { CFrame } = {}
	for i, part in moving do
		offsets[i] = base:ToObjectSpace(part.CFrame)
	end

	return { hinge = hinge, rest = aim, dir = aim, parts = moving, offsets = offsets, settled = true }
end

-- Keeps the beam inside a cone around the authored aim, so a lamp can never swing back into the wall
-- it is bolted to, and never so steep that lookAt's world-up roll flips.
local function constrain(dir: Vector3, rest: Vector3): Vector3
	if dir:Dot(rest) < COS_MAX_SWING then
		local axis = rest:Cross(dir)
		dir = if axis.Magnitude < 1e-4
			then rest
			else CFrame.fromAxisAngle(axis.Unit, MAX_SWING):VectorToWorldSpace(rest)
	end
	if math.abs(dir.Y) > MAX_PITCH_SIN then
		local flat = Vector3.new(dir.X, 0, dir.Z)
		flat = if flat.Magnitude > 1e-4 then flat.Unit else Vector3.new(rest.X, 0, rest.Z).Unit
		dir = (flat * math.sqrt(1 - MAX_PITCH_SIN ^ 2) + Vector3.yAxis * math.sign(dir.Y) * MAX_PITCH_SIN).Unit
	end
	return dir
end

local function writeLamp(lamp: Lamp)
	local base = CFrame.lookAt(lamp.hinge, lamp.hinge + lamp.dir)
	local parts, offsets = lamp.parts, lamp.offsets
	-- No liveness check per part: DescendantRemoving unbinds the fixture the moment one of these leaves
	-- the model, so a lamp that is being written is a lamp whose parts are all still in the world. That
	-- test was an Instance.Parent read per part per frame -- the single biggest thing this loop did.
	for i = 1, #parts do
		parts[i].CFrame = base * offsets[i]
	end
end

-- Re-resolved only when the character itself is replaced (which is what a respawn does), rather than
-- a child lookup every frame.
local knownCharacter: Model? = nil
local knownRoot: BasePart? = nil

local function eye(): Vector3?
	local character = Players.LocalPlayer.Character
	if character ~= knownCharacter then
		knownCharacter = character
		local part = character and character:FindFirstChild("HumanoidRootPart")
		knownRoot = if part and part:IsA("BasePart") then part :: BasePart else nil
	end
	return knownRoot and knownRoot.Position
end

local function step(dt: number)
	local target = eye()
	local alpha = 1 - math.exp(-TURN_RATE * dt)

	for _, lamp in lamps do
		local want = lamp.rest
		local inRange = false
		if target then
			-- Squared: the range test doesn't need the distance, and this ran twice per fixture per
			-- frame for a number nothing else reads.
			local dx = target.X - lamp.hinge.X
			local dy = target.Y - lamp.hinge.Y
			local dz = target.Z - lamp.hinge.Z
			local distSq = dx * dx + dy * dy + dz * dz
			if distSq < TRACK_RANGE_SQ and distSq > 1 then
				inRange = true
				want = constrain(Vector3.new(dx, dy, dz).Unit, lamp.rest)
			end
		end

		-- A fixture already parked on its authored aim, with nobody in range to pull it off, has
		-- nothing to write. That is every lamp in the lobby except the handful the player is standing
		-- under -- and these are anchored props whose CFrame nothing else touches, so the pose holds
		-- until they walk back into range.
		if lamp.settled and not inRange then
			continue
		end

		local dir = lamp.dir:Lerp(want, alpha)
		if dir.Magnitude < 1e-4 then
			dir = want
		end
		dir = dir.Unit
		local moved = dir:Dot(lamp.dir) < WRITE_DOT
		lamp.dir = dir
		lamp.settled = not inRange and dir:Dot(lamp.rest) > SETTLED_DOT
		-- Nothing else writes these parts, so an aim that has converged holds without being restated.
		if moved then
			writeLamp(lamp)
		end
	end
end

local function rest(lamp: Lamp)
	lamp.dir = lamp.rest
	lamp.settled = true
	writeLamp(lamp)
end

local function refresh()
	local on = wantRunning and not MotionTuning.lobbyStops("lamps") and next(lamps) ~= nil
	if on == (stepConn ~= nil) then
		return
	end
	if on then
		stepConn = RunService.RenderStepped:Connect(step)
	else
		(stepConn :: RBXScriptConnection):Disconnect()
		stepConn = nil
		for _, lamp in lamps do
			rest(lamp)
		end
	end
end

local function partCount(model: Model): number
	local n = 0
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			n += 1
		end
	end
	return n
end

local bind: (Instance) -> ()

-- Stand down until the next part of this model actually arrives. Both give-up paths take it: a fixture
-- that is not deliverable YET must stay re-armed, or it never animates again for the session.
local function rearm(model: Model)
	pending[model] = nil
	local conn: RBXScriptConnection
	conn = model.DescendantAdded:Connect(function(d)
		if d:IsA("BasePart") then
			conn:Disconnect()
			bind(model)
		end
	end)
end

-- The fixtures sit far from spawn, so streaming hands their meshes over well after Start, and a
-- half-delivered one would bake a wrong hinge forever. Wait for the part count to stop growing.
function bind(inst: Instance)
	if lamps[inst] or pending[inst] or not (inst:IsA("Model") and inst:IsDescendantOf(workspace)) then
		return
	end
	local model = inst :: Model
	pending[model] = true
	task.spawn(function()
		local deadline = os.clock() + STREAM_TIMEOUT
		local last, settled = -1, 0
		while settled < SETTLE_POLLS do
			if not model.Parent then
				pending[model] = nil
				return
			end
			local n = partCount(model)
			-- A STILL COUNT IS NOT A COMPLETE MODEL. Streaming delivers a fixture's meshes in bursts,
			-- and a gap longer than SETTLE_POLLS between two of them reads as settled — live, that fired
			-- build() on models whose Handle had simply not landed yet, which warned and gave up for
			-- good. The bracket is the one part build() cannot do without, so it settles nothing.
			local ready = n >= MIN_PARTS and model:FindFirstChild(HANDLE_NAME, true) ~= nil
			settled = if ready and n == last then settled + 1 else 0
			last = n
			if settled < SETTLE_POLLS and os.clock() > deadline then
				-- NOT A FAULT, and no longer warned. Under Legacy model streaming a Model container
				-- replicates at join with NONE of its parts, so every fixture is a hollow shell until
				-- the player goes near it — and these sit by the spawn, which someone who joined
				-- straight into the garage or a match may not see for minutes. The old give-up called
				-- that a broken fixture and then never looked again, so it stayed unanimated for the
				-- session. Stand down and re-arm on the parts actually arriving.
				rearm(model)
				return
			end
			task.wait(POLL)
		end

		pending[model] = nil
		local lamp = build(model)
		if not lamp then
			rearm(model)
			return
		end
		lamps[model] = lamp

		local conn: RBXScriptConnection
		conn = model.DescendantRemoving:Connect(function(d)
			if not (d:IsA("BasePart") and table.find(lamp.parts, d :: BasePart)) then
				return
			end
			conn:Disconnect()
			lamps[model] = nil
			rest(lamp)
			refresh()
			bind(model)
		end)
		refresh()
	end)
end

local function unbind(inst: Instance)
	-- Cleared FIRST and unconditionally. A fixture that streams out while still settling has no lamp
	-- yet, so the early return below skipped it and left `pending` set forever — bind() then refused
	-- the model on every trip back in, and a lamp the player walked away from once never animated
	-- again for the rest of the session.
	pending[inst] = nil
	local lamp = lamps[inst]
	if not lamp then
		return
	end
	lamps[inst] = nil
	rest(lamp)
	refresh()
end

function SpotlightWatcher:Start()
	PlayerState.observe(function()
		wantRunning = PlayerState.isLobby()
		refresh()
	end)
	-- Dropping the step also rests every fixture on its authored aim, which is the whole teardown.
	MotionTuning.onChanged(refresh)

	for _, inst in CollectionService:GetTagged(TAG) do
		bind(inst)
	end
	CollectionService:GetInstanceAddedSignal(TAG):Connect(bind)
	CollectionService:GetInstanceRemovedSignal(TAG):Connect(unbind)
end

return SpotlightWatcher
