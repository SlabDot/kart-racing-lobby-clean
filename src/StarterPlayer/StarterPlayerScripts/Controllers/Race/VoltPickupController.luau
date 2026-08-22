--!strict
--@title: VoltPickupController
--[[@description:
	The look of a Volt lying on the track. VoltDropService owns the LIST -- where each bolt is, what it
	pays, whose match it belongs to -- and sends this client the rows it is allowed to collect; the
	models are built HERE, from the template, and exist on no other machine. A pickup pops in from
	nothing with a small overshoot, then spins and bobs; the instant the server says it was collected
	it is kicked upward, snaps open, spins and dissolves, with the coin cue and the fly-to-wallet hint
	for whoever took it.

	Because a bolt never replicates, another match's drops cannot appear on our road -- they are simply
	not sent. Nothing here can move what is paid: a claim is the server's proximity test against its
	own stored position. Animation is range-gated and the glow Highlights are capped to the nearest few
	— Roblox renders about 31 of them at once, and a scattered lap has more pickups than that.

	A finale lap puts a few hundred of these in the world at once, so the per-frame budget is the
	design: everything that does not change frame to frame (the claim, the layer, the allowance, the
	Highlight, the rest pose split into position and rotation) is cached on the entry, the glow
	ranking runs a few times a second instead of every frame, and a bolt past the near band is posed
	every third frame on a stagger. What is left per frame is one distance and the part writes — and
	Size is only written when the scale it derives from actually moved.

	ANIMATED SIZING GOES THROUGH `place`, NEVER Model:ScaleTo. The one ScaleTo is on the fresh clone,
	before anything is captured — that one is ours and resolves against a baseline we just created.
	Per-frame it would not: ScaleTo compounds against Model.Scale, and the rest pose is what every
	animation is a fraction of. Each part's rest size and its offset from the pivot are captured once,
	and every frame writes Size + CFrame from those.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Config = Import("Config/VoltDropConfig")
local Network = Import("Scripts/Network")
local PerfMode = Import("PerfMode")
local SoundKit = Import("Scripts/SoundKit")
local VoltFly = Import("VoltFly")

local VoltPickupController = {}

local player = Players.LocalPlayer

local RANK_INTERVAL = 0.2
-- The hello is re-asked until the server answers: this controller can be up before VoltDropService's
-- listener is, and a lost hello would leave us blind to everything already lying on the road.
local HELLO_RETRY = 2
local HELLO_TRIES = 5
-- Past this fraction of RenderRange a bolt is a glint at the end of the straight: posed on one frame
-- in FAR_SKIP, spread over the entry's stagger slot so the cost lands evenly instead of in a spike.
local NEAR_FRACTION = 0.35
local FAR_SKIP = 3
local PERF_HIGHLIGHTS = 4

type Piece = {
	part: BasePart,
	size: Vector3, -- as the server dropped it; every animation is a fraction OF this
	offset: CFrame, -- rest pose relative to the model's pivot
	pos: Vector3, -- the offset pre-split, so a scaled frame costs two cheap ops instead of a subtraction
	rot: CFrame,
	rest: number, -- rest transparency, so the collect dissolve knows where it started
}

-- A ParticleEmitter / Trail / Beam / Light in the pickup. The bolt is authored WITH sparkle
-- emitters, and none of them care about part transparency: sizing or fading the mesh leaves the
-- sparkle exactly where it was, so every state that takes a bolt out of the world has to switch
-- these off by hand.
type Effect = { inst: Instance, rest: boolean }

type Live = {
	id: number, -- the server's name for this bolt; every message is keyed by it
	model: Model,
	origin: CFrame,
	originPos: Vector3, -- origin.Position, cached: step reads it per bolt per frame
	pieces: { Piece },
	effects: { Effect },
	sparking: boolean,
	phase: number, -- bob/spin offset, so a field of pickups doesn't pulse in lockstep
	slot: number, -- which frame of the far stagger this one is posed on
	age: number,
	mult: number, -- the scale `place` last wrote, so a settled bolt stops writing Size
	collecting: number?, -- seconds since the server stamped it collected
	glow: Highlight?,
	layered: boolean, -- laid for one match rather than for anyone
	claimedBy: number?,
	parked: boolean, -- out of animation range, left sitting at rest size
	hidden: boolean, -- a bolt this race can no longer pay us: shown as gone, still there for everyone else
}

local live: { [Model]: Live } = {}
local byId: { [number]: Live } = {}
local lit: { [Live]: true } = {} -- who is holding a Highlight slot right now
local maxGlows = Config.MaxHighlights
local spent = false
local frame = 0
local rankIn = 0
local holder: Folder? = nil
local liveCount = 0
local syncStep: () -> ()
local template: Model? = nil
local heard = false

local function cameraPosition(): Vector3
	local camera = Workspace.CurrentCamera
	return if camera then camera.CFrame.Position else Vector3.zero
end

-- Pose + size the whole model from the captured rest state. `mult` scales both the parts and their
-- distance from the pivot, which is what makes a multi-part pickup scale as one object.
local function place(entry: Live, at: CFrame, mult: number)
	local resize = entry.mult ~= mult
	entry.mult = mult
	if mult == 1 then
		for _, piece in entry.pieces do
			if resize then
				piece.part.Size = piece.size
			end
			piece.part.CFrame = at * piece.offset
		end
		return
	end
	for _, piece in entry.pieces do
		if resize then
			piece.part.Size = piece.size * mult
		end
		piece.part.CFrame = at * CFrame.new(piece.pos * mult) * piece.rot
	end
end

local function isEffect(inst: Instance): boolean
	return inst:IsA("ParticleEmitter") or inst:IsA("Trail") or inst:IsA("Beam") or inst:IsA("Light")
end

-- Switching an emitter off leaves whatever it already spat out hanging in the air for its lifetime,
-- which is the tail this is trying to get rid of — so a bolt going away clears them outright.
local function setEffects(entry: Live, on: boolean)
	if entry.sparking == on then
		return
	end
	entry.sparking = on
	for _, effect in entry.effects do
		local inst = effect.inst :: any
		inst.Enabled = on and effect.rest
		if not on and inst:IsA("ParticleEmitter") then
			inst:Clear()
		end
	end
end

local function setGlow(entry: Live, on: boolean)
	local glow = entry.glow
	if not glow then
		return
	end
	glow.Enabled = on
	lit[entry] = if on then true else nil
end

-- Forward-declared: a pickup can be claimed before its parts have replicated, so `collected` has to be
-- able to snapshot the rest pose too.
local capture: (entry: Live) -> boolean

local function collected(entry: Live, by: number?)
	entry.claimedBy = by
	if entry.collecting then
		return
	end
	entry.collecting = 0
	if #entry.pieces == 0 then
		capture(entry) -- taken in the frame it was built; nothing to dissolve otherwise
	end

	-- Forced on for the flash regardless of the render budget: the one being taken is the one worth a
	-- Highlight slot, and it hands the slot back a few frames later when the model is swept.
	if not entry.glow then
		entry.glow = entry.model:FindFirstChildOfClass("Highlight")
	end
	setGlow(entry, true)

	local camera = Workspace.CurrentCamera
	-- On the camera, not the pickup: the model is swept up moments later, and a Sound inside it dies
	-- with it. Your own pickup cue is a 2D one anyway.
	if entry.claimedBy == player.UserId and camera then
		SoundKit.play(Config.CollectSound, camera)
		-- The balance change is what actually launches the bolts; this only says where from, and is
		-- read only if it lands within the hint window.
		VoltFly.hint(entry.origin.Position)
	end
end

-- Snapshot the rest pose. False means the template had no parts at all — a broken asset rather than
-- the timing race this used to guard against, since a clone has its children the moment we make it.
capture = function(entry: Live): boolean
	local model = entry.model
	local parts: { BasePart } = {}
	local effects: { Effect } = {}
	local glow: Highlight? = nil
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			table.insert(parts, d)
		elseif isEffect(d) then
			table.insert(effects, { inst = d, rest = (d :: any).Enabled })
		elseif d:IsA("Highlight") then
			glow = d
		end
	end
	if #parts == 0 then
		return false
	end
	entry.effects = effects
	entry.glow = glow
	local origin = model:GetPivot()
	local pieces: { Piece } = {}
	for _, part in parts do
		local offset = origin:ToObjectSpace(part.CFrame)
		table.insert(pieces, {
			part = part,
			size = part.Size,
			offset = offset,
			pos = offset.Position,
			rot = offset.Rotation,
			rest = part.Transparency,
		})
	end
	entry.origin = origin
	entry.originPos = origin.Position
	entry.pieces = pieces
	entry.mult = -1
	return true
end

-- First frame with a rest pose in hand: it either gets the pop, or — out where the pop would never be
-- seen and nothing would scale it back up — arrives already at rest.
local function admit(entry: Live)
	if entry.age < Config.PopTime and (entry.originPos - cameraPosition()).Magnitude <= Config.RenderRange then
		place(entry, entry.origin, 0.01)
	else
		entry.age = Config.PopTime
		entry.parked = true
		place(entry, entry.origin, 1)
	end
end

-- Our own folder, our own clone. Every part is forced inert: these sit in the same Workspace the kart
-- casts its wall and ground rays into, and a decorative bolt that answers a raycast is a bolt that
-- steers the car.
local function ours(): Model?
	if not template then
		local assets = ReplicatedStorage:FindFirstChild("Assets")
		local templates = assets and assets:FindFirstChild("Templates")
		local found = templates and templates:FindFirstChild(Config.Template)
		if not (found and found:IsA("Model")) then
			return nil
		end
		template = found :: Model
	end
	local model = (template :: Model):Clone()
	model:ScaleTo(Config.Scale)
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
		end
	end
	return model
end

local function folder(): Folder
	local existing = holder
	if existing and existing.Parent then
		return existing
	end
	local made = Instance.new("Folder")
	made.Name = Config.ClientFolder
	made.Parent = Workspace
	holder = made
	return made
end

local function untrack(model: Instance)
	local entry = live[model :: Model]
	if entry then
		lit[entry] = nil
		live[model :: Model] = nil
		byId[entry.id] = nil
		liveCount -= 1
		syncStep()
	end
end

-- One row off the wire: {i = id, p = position, v = amount, m = match bolt, r = already resting}.
local function spawn(row: any)
	local id = tonumber(row.i)
	local at = row.p
	if not id or byId[id] or typeof(at) ~= "Vector3" then
		return
	end
	local model = ours()
	if not model then
		warn(`[VoltPickupController] no Assets.Templates.{Config.Template} — nothing to draw`)
		return
	end
	model.Name = "VoltPickup"
	model:PivotTo(CFrame.new(at))
	model.Parent = folder()

	local entry: Live = {
		id = id,
		model = model,
		origin = CFrame.new(at),
		originPos = at,
		pieces = {},
		effects = {},
		sparking = true,
		phase = math.random() * math.pi * 2,
		slot = math.random(0, FAR_SKIP - 1),
		age = if row.r then Config.PopTime else 0, -- lying there before we arrived: no pop
		mult = -1,
		collecting = nil,
		layered = row.m == true,
		claimedBy = nil,
		parked = false,
		hidden = false,
	}
	live[model] = entry
	byId[id] = entry
	liveCount += 1
	-- Destroying, rather than a `model.Parent` test per bolt per frame: nothing here ever reparents a
	-- bolt, so the only way one leaves is Destroy -- ours or the folder's, which fires this on every
	-- descendant. A finale lap made that test hundreds of property reads a frame for an event that
	-- happens a handful of times a race.
	model.Destroying:Once(function()
		untrack(model)
	end)
	syncStep()
	if capture(entry) then
		admit(entry)
	end
end

-- Gone for good: the collect animation has played out, or the server swept it.
local function remove(entry: Live)
	untrack(entry.model)
	entry.model:Destroy()
end

-- Grow past full size, then settle back — the overshoot is what makes a drop land rather than
-- appear. `t` is 0..1 through PopTime.
local function popScale(t: number): number
	if t >= 1 then
		return 1
	end
	local eased = 1 - (1 - t) * (1 - t)
	return eased * Config.PopOvershoot - (Config.PopOvershoot - 1) * eased * eased
end

-- Volts we can still bank off the road this race, or nil in the lobby / before the first race. A
-- racer who has taken their fill drives a CLEAN track: the bolts they can no longer collect are hidden
-- rather than left glinting as bait. Only match bolts — a lobby drop has no allowance.
local function refreshSpent()
	local left = player:GetAttribute(Config.LeftAttr)
	spent = type(left) == "number" and left <= 0
end

local function setHidden(entry: Live, hidden: boolean)
	entry.hidden = hidden
	for _, piece in entry.pieces do
		piece.part.LocalTransparencyModifier = if hidden then 1 else 0
	end
	setEffects(entry, not hidden)
	if hidden then
		setGlow(entry, false)
	end
end

-- Nearest-first Highlight budget, a few times a second rather than per frame: the candidate list is
-- short by construction (anything past RenderRange never enters it) and the camera cannot cross the
-- field between passes.
local function rank(candidates: { Live }, dists: { [Live]: number })
	table.sort(candidates, function(a, b)
		return dists[a] < dists[b]
	end)
	for entry in lit do
		if not entry.collecting then -- the one being taken keeps its flash whatever the budget says
			setGlow(entry, false)
		end
	end
	for i = 1, math.min(#candidates, maxGlows) do
		setGlow(candidates[i], true)
	end
end

local function step(dt: number)
	frame += 1
	rankIn -= dt
	local ranking = rankIn <= 0
	if ranking then
		rankIn = RANK_INTERVAL
	end
	local camera = cameraPosition()
	local range2 = Config.RenderRange * Config.RenderRange
	local near2 = range2 * NEAR_FRACTION * NEAR_FRACTION
	local candidates: { Live } = {}
	local dists: { [Live]: number } = {}

	for model, entry in live do
		-- Registered but still an empty shell: keep asking until its parts land.
		if #entry.pieces == 0 then
			if capture(entry) then
				admit(entry)
			end
			continue
		end
		-- The bolt that spent our last allowance still gets its flash — that one we earned. Everything
		-- else on a match layer is simply not there any more as far as we are concerned.
		local hide = spent and entry.layered and entry.claimedBy ~= player.UserId
		if hide ~= entry.hidden then
			setHidden(entry, hide)
		end
		if hide then
			-- Somebody else took a bolt we had already hidden: there is no animation to play it out, so
			-- nothing else would ever sweep the model.
			if entry.collecting then
				remove(entry)
			end
			continue
		end
		local away = entry.originPos - camera
		local dist2 = away:Dot(away)

		if entry.collecting then
			local t = entry.collecting + dt
			entry.collecting = t
			local k = math.clamp(t / Config.CollectTime, 0, 1)

			-- Thrown up and slowing, not lifted at a constant rate: the deceleration is what reads as a
			-- kick rather than a conveyor.
			local lift = Config.CollectRise * (1 - (1 - k) * (1 - k))
			-- Snaps open, then collapses into nothing.
			local open = Config.CollectPopAt
			local pop = if k < open
				then 1 + (k / open) * (Config.CollectPop - 1)
				else Config.CollectPop * (1 - ((k - open) / (1 - open)) ^ 1.7)
			place(
				entry,
				entry.origin * CFrame.new(0, lift, 0) * CFrame.Angles(0, k * Config.CollectSpin, 0),
				math.max(0.01, pop)
			)

			-- Late, so the bolt is still solid through the pop and only dissolves on the way out.
			local dissolve = math.clamp((k - Config.CollectFadeAt) / (1 - Config.CollectFadeAt), 0, 1)
			if dissolve > 0 then
				setEffects(entry, false)
			end
			for _, piece in entry.pieces do
				piece.part.Transparency = piece.rest + (1 - piece.rest) * dissolve
			end
			local glow = entry.glow
			if glow then
				glow.FillTransparency = 1 - (1 - dissolve) * 0.45
				glow.OutlineTransparency = dissolve
			end
			if k >= 1 then
				remove(entry)
			end
			continue
		end

		entry.age += dt
		if dist2 > range2 then
			-- Parked at REST size, not left wherever the last animated frame put it: out here the model is
			-- never written to again, so whatever size it holds is the one the player drives up to.
			if not entry.parked then
				entry.parked = true
				setGlow(entry, false)
				place(entry, entry.origin, 1)
			end
			continue
		end
		entry.parked = false
		if ranking then
			table.insert(candidates, entry)
			dists[entry] = dist2
			if not entry.glow then
				entry.glow = model:FindFirstChildOfClass("Highlight")
			end
		end
		if dist2 > near2 and (frame + entry.slot) % FAR_SKIP ~= 0 then
			continue
		end

		local bob = math.sin(entry.age * Config.BobSpeed + entry.phase) * Config.BobHeight
		local spin = (entry.age * Config.SpinSpeed + entry.phase) % (math.pi * 2)
		place(entry, entry.origin * CFrame.new(0, bob, 0) * CFrame.Angles(0, spin, 0), popScale(entry.age / Config.PopTime))
	end

	if ranking then
		rank(candidates, dists)
	end
end

-- The step is BOUND TO THE WORK, not to the session. With no bolt on the ground -- the lobby, the
-- garage, every race before the first drop -- there is nothing for it to pose, and a RenderStepped
-- connection that walks an empty table still costs a scheduler wakeup and a resumption on every
-- frame the player is in the game.
local stepConn: RBXScriptConnection? = nil

syncStep = function()
	if liveCount > 0 then
		if not stepConn then
			stepConn = RunService.RenderStepped:Connect(step)
		end
	elseif stepConn then
		(stepConn :: RBXScriptConnection):Disconnect()
		stepConn = nil
	end
end

function VoltPickupController:Init() end

function VoltPickupController:Start()
	refreshSpent()
	player:GetAttributeChangedSignal(Config.LeftAttr):Connect(refreshSpent)

	local function resolveBudget()
		maxGlows = if PerfMode.on() then math.min(PERF_HIGHLIGHTS, Config.MaxHighlights) else Config.MaxHighlights
	end
	resolveBudget()
	PerfMode.onChanged(resolveBudget)

	-- `reset` first: it is the server saying "forget what you have, here is the world as it is now",
	-- which is what arriving, joining a match and leaving one all look like from here.
	Network.onClient(Config.Remote, function(msg: any)
		if type(msg) ~= "table" then
			return
		end
		heard = true
		if msg.reset then
			for _, entry in live do
				entry.model:Destroy()
			end
			live = {}
			byId = {}
			lit = {}
			liveCount = 0
			syncStep()
		end
		for _, row in msg.add or {} do
			spawn(row)
		end
		local take = msg.take
		if take then
			local entry = byId[tonumber(take.i) or -1]
			if entry then
				collected(entry, tonumber(take.by))
			end
		end
		for _, id in msg.gone or {} do
			local entry = byId[tonumber(id) or -1]
			if entry then
				remove(entry)
			end
		end
	end)
	-- The hello. This controller can start long after a drop was laid (a rejoin, a slow boot), and the
	-- server answers with everything we should be able to see. OFF the Start thread: FireServer waits
	-- for the remote to exist, and a service switched off in this place would hang the boot on it.
	task.spawn(function()
		for _ = 1, HELLO_TRIES do
			Network:FireServer(Config.Remote)
			task.wait(HELLO_RETRY)
			if heard then
				return
			end
		end
	end)

	syncStep()
end

return VoltPickupController
