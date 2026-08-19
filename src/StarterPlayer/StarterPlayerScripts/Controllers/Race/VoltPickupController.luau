--!strict
--@title: VoltPickupController
--[[@description:
	The look of a Volt lying on the track (VoltDropService drops them, server-side, and owns what
	they pay). A pickup pops in from nothing with a small overshoot, then spins and bobs; the instant
	the server stamps it collected it is kicked upward, snaps open, spins and dissolves, with the coin
	cue and the fly-to-wallet hint for whoever took it.

	Everything here is local: the models are anchored and the server reads its own stored spawn
	position, so a client moving one moves only what it sees. Animation is range-gated and the glow
	Highlights are capped to the nearest few — Roblox renders about 31 of them at once, and a
	scattered lap has more pickups than that.

	A finale lap puts a few hundred of these in the world at once, so the per-frame budget is the
	design: everything that does not change frame to frame (the claim, the layer, the allowance, the
	Highlight, the rest pose split into position and rotation) is cached on the entry, the glow
	ranking runs a few times a second instead of every frame, and a bolt past the near band is posed
	every third frame on a stagger. What is left per frame is one distance and the part writes — and
	Size is only written when the scale it derives from actually moved.

	SIZING GOES THROUGH `place`, NEVER Model:ScaleTo. The server already scaled these, and a client
	ScaleTo on top resolves against a Model.Scale baseline that has not necessarily replicated yet:
	the server held every pickup at 1.67 studs while this client had them at 13-31, each a different
	multiple, with GetScale() still cheerfully reporting the server's factor. Each part's replicated
	rest size and its offset from the pivot are captured once, and every frame writes Size + CFrame
	from those — a baseline this side owns outright.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Config = Import("Config/VoltDropConfig")
local PerfMode = Import("PerfMode")
local SoundKit = Import("Scripts/SoundKit")
local VoltFly = Import("VoltFly")

local VoltPickupController = {}

local player = Players.LocalPlayer

local RESWEEP_INTERVAL = 2
local RANK_INTERVAL = 0.2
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
	model: Model,
	origin: CFrame,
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
	conn: RBXScriptConnection,
}

local live: { [Model]: Live } = {}
local lit: { [Live]: true } = {} -- who is holding a Highlight slot right now
local maxGlows = Config.MaxHighlights
local spent = false
local frame = 0
local rankIn = 0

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

local function collected(entry: Live)
	entry.claimedBy = entry.model:GetAttribute(Config.ClaimedAttr) :: number?
	if entry.collecting then
		return
	end
	entry.collecting = 0
	if #entry.pieces == 0 then
		capture(entry) -- taken before its parts finished replicating; nothing to dissolve otherwise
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

-- Snapshot the rest pose. Returns false while the model has no parts yet: a tagged model replicates to
-- the client BEFORE its children do, so the tag-added signal routinely fires on an empty shell. Bailing
-- out there (rather than retrying) is what left most of a scatter correctly sized and frozen forever —
-- only the few whose mesh happened to arrive first were ever registered.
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
	entry.layered = ((model:GetAttribute(Config.LayerAttr) or "") :: string) ~= ""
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
	entry.pieces = pieces
	entry.mult = -1
	return true
end

-- First frame with a rest pose in hand: it either gets the pop, or — out where the pop would never be
-- seen and nothing would scale it back up — arrives already at rest.
local function admit(entry: Live)
	if (entry.origin.Position - cameraPosition()).Magnitude <= Config.RenderRange then
		place(entry, entry.origin, 0.01)
	else
		entry.age = Config.PopTime
		entry.parked = true
		place(entry, entry.origin, 1)
	end
end

local function track(model: Instance)
	if not model:IsA("Model") or live[model] then
		return
	end
	local entry: Live = {
		model = model,
		origin = CFrame.identity,
		pieces = {},
		effects = {},
		sparking = true,
		phase = math.random() * math.pi * 2,
		slot = math.random(0, FAR_SKIP - 1),
		age = 0,
		mult = -1,
		collecting = nil,
		layered = ((model:GetAttribute(Config.LayerAttr) or "") :: string) ~= "",
		claimedBy = model:GetAttribute(Config.ClaimedAttr) :: number?,
		parked = false,
		hidden = false,
		conn = nil :: any,
	}
	entry.conn = model:GetAttributeChangedSignal(Config.ClaimedAttr):Connect(function()
		collected(entry)
	end)
	live[model] = entry
	if capture(entry) then
		admit(entry)
	end
	if entry.claimedBy ~= nil then
		collected(entry)
	end
end

local function untrack(model: Instance)
	local entry = live[model :: Model]
	if entry then
		entry.conn:Disconnect()
		lit[entry] = nil
		live[model :: Model] = nil
	end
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
		if not model.Parent then
			untrack(model)
			continue
		end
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
			continue
		end
		local away = entry.origin.Position - camera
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
				entry.glow = model:FindFirstChildOfClass("Highlight") -- replicated after its parts did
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

function VoltPickupController:Init() end

function VoltPickupController:Start()
	refreshSpent()
	player:GetAttributeChangedSignal(Config.LeftAttr):Connect(refreshSpent)

	local function resolveBudget()
		maxGlows = if PerfMode.on() then math.min(PERF_HIGHLIGHTS, Config.MaxHighlights) else Config.MaxHighlights
	end
	resolveBudget()
	PerfMode.onChanged(resolveBudget)

	for _, model in CollectionService:GetTagged(Config.Tag) do
		track(model)
	end
	CollectionService:GetInstanceAddedSignal(Config.Tag):Connect(track)
	-- Not untrack: the tag comes OFF at the moment of collection, which is exactly when the model
	-- still has an animation to play. Removal is driven by the model leaving the world instead.
	RunService.RenderStepped:Connect(step)

	-- The world streams (StreamingEnabled), so a pickup left behind is removed from the DataModel and
	-- later put back. `track` is idempotent and this is a walk over a handful of models, so re-sweeping
	-- is far cheaper than reasoning about whether the added signal fires on every stream-in.
	task.spawn(function()
		while true do
			task.wait(RESWEEP_INTERVAL)
			for _, model in CollectionService:GetTagged(Config.Tag) do
				if not live[model :: Model] then
					track(model)
				end
			end
		end
	end)
end

return VoltPickupController
