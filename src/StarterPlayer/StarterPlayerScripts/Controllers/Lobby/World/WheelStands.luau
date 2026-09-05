--!strict
--@title: WheelStands
--[[@description:
	The prize wheels over the wheel pads -- the basic one in the lobby, the golden ones in training: each
	floats, turns on its axle, swings to face whoever walks up, and is kicked into a real spin by its pad.
	The lobby pad opens the Wheels shelf at that stand's card; a training pad buys one outright.

	STUDIO CONTRACT -- a stand wears the `WheelStand` tag and a `Crate` attribute naming the crate its pad
	sells; the disc it turns wears `WheelStandDisc`. Untagged is not part of the display.

	Tags, the render step and the distance ladder are Shared/PropAnim (docs/lobby-props.md). Client-only:
	the wheels are anchored props nobody can reach, so turning them here costs no wire.
]]

local CollectionService = game:GetService("CollectionService")

local Controllers = script:FindFirstAncestor("Controllers")
local InteractionController = require(Controllers:WaitForChild("InteractionController"))
local Shared = Controllers:WaitForChild("Shared")
local PropAnim = require(Shared:WaitForChild("PropAnim"))
local PlayerState = require(Shared:WaitForChild("PlayerState"))
local Panels = Controllers:WaitForChild("Lobby"):WaitForChild("Panels")
local ExclusiveShopController = require(Panels:WaitForChild("ExclusiveShopController"))
local ShopWheels = require(Panels:WaitForChild("ShopWheels"))

local WheelStands = {}

local TAG, DISC_TAG, CRATE_ATTR, SHOP_TAB = "WheelStand", "WheelStandDisc", "Crate", "Wheels"

-- The crate is what pairs a pad with the stand standing over it.
local ACTIONS = {
	-- The golden wheels stand in TRAINING, where there is no shelf to walk to and the panel would cover
	-- the room you came to drive in: the pad IS the buy. Roblox's own purchase dialog is the confirm.
	{ action = "shop-wheels", crate = "crate_gold", buy = true },
	{ action = "shop-wheels-basic", crate = "crate_basic", buy = false },
}

-- Degrees per second. IDLE reads as a prop that is alive rather than as something running; a press sets the
-- rate outright and rides SPIN_APPROACH back down, which is what makes a kick read as a wheel let go.
local IDLE_SPIN, NEAR_SPIN, PRESS_SPIN, SPIN_APPROACH = 10, 48, 540, 1.8
-- Studs, each overridable by an attribute of the same name on the stand.
local NEAR_RANGE, MID_RANGE, CULL_RANGE = 18, 70, 220
local BOB_RISE, BOB_RATE, NEAR_LIFT = 0.45, math.pi * 2 / 3.4, 0.6
local FACE_RATE = 2.5 -- soft: the wheel should look like it noticed, not like it is tracking
local BEAM_GAIN, GLOW_RATE = 2.2, 5

-- Everything from `wheel` down is measured, and `wheel` is nil until the disc has streamed in.
type Stand = PropAnim.Lod & {
	root: Model,
	crate: string,
	angle: number,
	rate: number,
	glow: number,
	appliedGlow: number,
	yaw: number,
	conns: { RBXScriptConnection },
	queued: boolean,

	wheel: Model?,
	authored: CFrame,
	hub: CFrame,
	center: Vector3,
	restRel: CFrame,
	axle: Vector3,
	heading: number?, -- where the face points as authored; nil = an axle with no heading to turn
	beams: { Beam },
	beamBase: { number },
	idleSpin: number,
	nearSpin: number,
}

-- Weak: a stand dies with the streamed-out room, and a bind ledger must not be what keeps it alive.
local stands: { [Instance]: Stand } = setmetatable({}, { __mode = "k" }) :: any
local rig: PropAnim.Rig

-- The axle is whichever local axis the disc is thinnest on, measured rather than assumed: a re-import onto
-- a different axis still turns flat instead of tumbling.
local function axleOf(size: Vector3): Vector3
	if size.Z <= size.X and size.Z <= size.Y then
		return Vector3.zAxis
	end
	return if size.Y <= size.X then Vector3.yAxis else Vector3.xAxis
end

-- Which END of the axle is the face -- a disc has two, and the far side of the golden one is a back seal.
-- Taken off the art's own naming rather than a hardcoded sign, which flips on a re-import.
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

-- Flattened onto the floor: the wheel turns to face you, it does not tip to look up at you. An axle
-- pointing straight up has no heading -- a disc lying flat already faces everybody.
local function headingOf(v: Vector3): number?
	return if math.abs(v.X) > 1e-3 or math.abs(v.Z) > 1e-3 then math.atan2(v.X, v.Z) else nil
end

local function tuning(root: Model, name: string, fallback: number): number
	local value = root:GetAttribute(name)
	return if type(value) == "number" and value > 0 then value :: number else fallback
end

local function discIn(root: Model): Model?
	for _, child in root:GetChildren() do
		if child:IsA("Model") and CollectionService:HasTag(child, DISC_TAG) then
			return child :: Model
		end
	end
	return root:FindFirstChildWhichIsA("Model")
end

local function measure(stand: Stand)
	local wheel = discIn(stand.root)
	if not wheel then
		stand.wheel = nil
		return
	end
	-- Measured off the AUTHORED pose, never the live one: the disc is mid-spin by the time the last part
	-- streams in, and a box taken then bakes that turn into the rest pose.
	local resumed = stand.wheel == wheel
	local authored = if resumed then stand.authored else wheel:GetPivot()
	if resumed then
		wheel:PivotTo(authored)
	end

	local hub, size = wheel:GetBoundingBox()
	if size.Magnitude < 1e-3 then
		stand.wheel = nil -- nothing streamed in yet; the DescendantAdded watch re-measures
		return
	end

	local root = stand.root
	local axle = axleOf(size)
	local dir = hub:VectorToWorldSpace(axle)
	local beams, beamBase = {}, {}
	-- Off the whole STAND: the light the prop stands in belongs to the base.
	for _, inst in root:GetDescendants() do
		if inst:IsA("Beam") then
			table.insert(beams, inst)
			table.insert(beamBase, inst.Brightness)
		end
	end

	stand.near = tuning(root, "NearRange", NEAR_RANGE)
	stand.cull = math.max(tuning(root, "SpinRange", CULL_RANGE), stand.near)
	-- Clamped into order: a designer sets these independently, and a MidRange under NearRange would put the
	-- far tick rate on the band you are stood in.
	stand.mid = math.clamp(tuning(root, "MidRange", MID_RANGE), stand.near, stand.cull)
	stand.idleSpin = tuning(root, "SpinDegreesPerSecond", IDLE_SPIN)
	stand.nearSpin = tuning(root, "NearSpinDegreesPerSecond", NEAR_SPIN)

	stand.authored, stand.hub, stand.center = authored, hub, hub.Position
	stand.restRel = hub:Inverse() * authored
	stand.axle, stand.heading = axle, headingOf(dir * faceSign(wheel, hub, dir))
	stand.beams, stand.beamBase = beams, beamBase
	stand.appliedGlow = -1
	stand.wheel = wheel
end

local function step(stand: Stand, at: Vector3?, frameDt: number, clock: number)
	local wheel = stand.wheel
	if not wheel then
		return
	end
	local dt, near = PropAnim.due(stand, stand.center, at, frameDt)
	if not dt then
		return
	end

	local wantSpin = if near then stand.nearSpin else stand.idleSpin
	stand.rate += (wantSpin - stand.rate) * math.min(1, dt * SPIN_APPROACH)
	stand.angle += math.rad(stand.rate) * dt
	stand.glow += ((if near then 1 else 0) - stand.glow) * math.min(1, dt * GLOW_RATE)

	local heading = stand.heading
	local want = if heading and at then headingOf(at - stand.center) else nil
	if heading and want then
		-- Shortest way round: without the wrap, a wheel facing a hair past due south takes the long way the
		-- moment the player crosses behind it.
		local off = ((want - heading - stand.yaw + math.pi) % (math.pi * 2)) - math.pi
		stand.yaw += off * math.min(1, dt * FACE_RATE)
	end

	-- Translation composed on the LEFT so it lands in world space, and folded into the same PivotTo as the
	-- turn: two writes a frame would have the second fighting the first.
	local center = stand.center
	local lift = BOB_RISE * math.sin(clock * BOB_RATE) + NEAR_LIFT * stand.glow
	local swing = CFrame.new(0, lift, 0)
		* CFrame.new(center)
		* CFrame.Angles(0, stand.yaw, 0)
		* CFrame.new(-center)
	wheel:PivotTo(swing * stand.hub * CFrame.fromAxisAngle(stand.axle, stand.angle) * stand.restRel)

	-- The only authored property written here, so it is dropped outright on a device already dropping frames.
	if PropAnim.perf() or math.abs(stand.glow - stand.appliedGlow) < 0.005 then
		return
	end
	stand.appliedGlow = stand.glow
	local gain = 1 + (BEAM_GAIN - 1) * stand.glow
	for i, beam in stand.beams do
		beam.Brightness = stand.beamBase[i] * gain
	end
end

-- Streaming hands the disc over a part at a time and each arrival moves the box the axle is measured from,
-- so the re-measure waits out the batch.
local function remeasure(stand: Stand)
	if stand.queued then
		return
	end
	stand.queued = true
	task.defer(function()
		stand.queued = false
		if stand.root.Parent then
			measure(stand)
			rig.refresh()
		end
	end)
end

local function crateOf(root: Model): string
	local value = root:GetAttribute(CRATE_ATTR)
	return if type(value) == "string" then value :: string else ""
end

local function bind(root: Model)
	if stands[root] then
		return
	end
	local stand: Stand = {
		root = root,
		crate = crateOf(root),
		owed = 0,
		near = NEAR_RANGE,
		mid = MID_RANGE,
		cull = CULL_RANGE,
		angle = 0,
		rate = IDLE_SPIN,
		glow = 0,
		appliedGlow = -1,
		yaw = 0,
		conns = {},
		queued = false,
	} :: any
	stands[root] = stand

	local function watch(signal: RBXScriptSignal, fn: (any) -> ())
		table.insert(stand.conns, signal:Connect(fn))
	end
	-- The tunables are read at measure time, so without this a Studio edit would not land until the model
	-- streamed out and back.
	watch(root.AttributeChanged, function(name: string)
		if name == CRATE_ATTR then
			stand.crate = crateOf(root)
		else
			remeasure(stand)
		end
	end)
	local function changed(inst: Instance)
		if inst:IsA("BasePart") or inst:IsA("Beam") then
			remeasure(stand)
		end
	end
	watch(root.DescendantAdded, changed)
	watch(root.DescendantRemoving, changed)
	measure(stand)
end

local function unbind(root: Model)
	local stand = stands[root]
	if not stand then
		return
	end
	stands[root] = nil
	for _, conn in stand.conns do
		conn:Disconnect()
	end
	local wheel = stand.wheel
	if wheel and wheel.Parent then
		wheel:PivotTo(stand.authored)
		for i, beam in stand.beams do
			beam.Brightness = stand.beamBase[i]
		end
	end
end

function WheelStands:Init()
	for _, def in ACTIONS do
		InteractionController.registerPanel(def.action, function()
			if def.buy then
				ShopWheels.buyOne(def.crate)
			else
				-- Asked BEFORE the open, which runs the shelf's own wake-up synchronously and is where a
				-- held request is consumed.
				ShopWheels.focus(def.crate)
				ExclusiveShopController.OpenTo(SHOP_TAB)
			end
			for _, stand in stands do
				if stand.crate == def.crate and stand.wheel then
					stand.rate = PRESS_SPIN
				end
			end
		end)
	end
end

function WheelStands:Start()
	rig = PropAnim.rig({
		tag = TAG,
		system = "wheels",
		-- The golden wheels stand in the TRAINING room, which is not lobby-side: on the default gate they
		-- bound and were never stepped, so they sat dead in the one room they are in.
		active = function()
			return PlayerState.isLobby() or PlayerState.isTraining()
		end,
		bind = bind,
		unbind = unbind,
		ready = function()
			return next(stands) ~= nil
		end,
		step = function(dt, at, clock)
			for _, stand in stands do
				step(stand, at, dt, clock)
			end
		end,
	})
end

return WheelStands
