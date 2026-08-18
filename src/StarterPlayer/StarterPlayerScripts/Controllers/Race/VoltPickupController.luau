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
local SoundKit = Import("Scripts/SoundKit")
local VoltFly = Import("VoltFly")

local VoltPickupController = {}

local player = Players.LocalPlayer

local RESWEEP_INTERVAL = 2

type Piece = {
	part: BasePart,
	size: Vector3, -- as the server dropped it; every animation is a fraction OF this
	offset: CFrame, -- rest pose relative to the model's pivot
	rest: number, -- rest transparency, so the collect dissolve knows where it started
}

type Live = {
	model: Model,
	origin: CFrame,
	pieces: { Piece },
	phase: number, -- bob/spin offset, so a field of pickups doesn't pulse in lockstep
	age: number,
	collecting: number?, -- seconds since the server stamped it collected
	glow: Highlight?,
	parked: boolean, -- out of animation range, left sitting at rest size
	hidden: boolean, -- a bolt this race can no longer pay us: shown as gone, still there for everyone else
	conn: RBXScriptConnection,
}

local live: { [Model]: Live } = {}

local function cameraPosition(): Vector3
	local camera = Workspace.CurrentCamera
	return if camera then camera.CFrame.Position else Vector3.zero
end

-- Pose + size the whole model from the captured rest state. `mult` scales both the parts and their
-- distance from the pivot, which is what makes a multi-part pickup scale as one object.
local function place(entry: Live, at: CFrame, mult: number)
	for _, piece in entry.pieces do
		piece.part.Size = piece.size * mult
		local offset = piece.offset
		piece.part.CFrame = at * CFrame.new(offset.Position * mult) * (offset - offset.Position)
	end
end

-- Forward-declared: a pickup can be claimed before its parts have replicated, so `collected` has to be
-- able to snapshot the rest pose too.
local capture: (entry: Live) -> boolean

local function collected(entry: Live)
	if entry.collecting then
		return
	end
	entry.collecting = 0
	if #entry.pieces == 0 then
		capture(entry) -- taken before its parts finished replicating; nothing to dissolve otherwise
	end

	-- Forced on for the flash regardless of the render budget: the one being taken is the one worth a
	-- Highlight slot, and it hands the slot back a few frames later when the model is swept.
	local glow = entry.model:FindFirstChildOfClass("Highlight")
	if glow then
		glow.Enabled = true
		entry.glow = glow
	end

	local by = entry.model:GetAttribute(Config.ClaimedAttr)
	local camera = Workspace.CurrentCamera
	-- On the camera, not the pickup: the model is swept up moments later, and a Sound inside it dies
	-- with it. Your own pickup cue is a 2D one anyway.
	if by == player.UserId and camera then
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
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			table.insert(parts, d)
		end
	end
	if #parts == 0 then
		return false
	end
	local origin = model:GetPivot()
	local pieces: { Piece } = {}
	for _, part in parts do
		table.insert(pieces, {
			part = part,
			size = part.Size,
			offset = origin:ToObjectSpace(part.CFrame),
			rest = part.Transparency,
		})
	end
	entry.origin = origin
	entry.pieces = pieces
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
		phase = math.random() * math.pi * 2,
		age = 0,
		collecting = nil,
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
	if model:GetAttribute(Config.ClaimedAttr) ~= nil then
		collected(entry)
	end
end

local function untrack(model: Instance)
	local entry = live[model :: Model]
	if entry then
		entry.conn:Disconnect()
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
local function spent(): boolean
	local left = player:GetAttribute(Config.LeftAttr)
	return type(left) == "number" and left <= 0
end

local function setHidden(entry: Live, hidden: boolean)
	entry.hidden = hidden
	for _, piece in entry.pieces do
		piece.part.LocalTransparencyModifier = if hidden then 1 else 0
	end
	local glow = entry.model:FindFirstChildOfClass("Highlight")
	if glow and hidden then
		glow.Enabled = false
	end
end

local function step(dt: number)
	local camera = cameraPosition()
	local maxed = spent()
	-- Nearest-first Highlight budget: sorted per frame over the pickups in range, which is a short
	-- list by construction (anything further than RenderRange never enters it).
	local ranked: { { entry: Live, dist: number } } = {}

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
		local layered = (entry.model:GetAttribute(Config.LayerAttr) or "") ~= ""
		local hide = maxed and layered and entry.model:GetAttribute(Config.ClaimedAttr) ~= player.UserId
		if hide ~= entry.hidden then
			setHidden(entry, hide)
		end
		if hide then
			continue
		end
		local dist = (entry.origin.Position - camera).Magnitude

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
		if dist > Config.RenderRange then
			-- Parked at REST size, not left wherever the last animated frame put it: out here the model is
			-- never written to again, so whatever size it holds is the one the player drives up to.
			if not entry.parked then
				entry.parked = true
				place(entry, entry.origin, 1)
			end
			continue
		end
		entry.parked = false
		table.insert(ranked, { entry = entry, dist = dist })

		local bob = math.sin(entry.age * Config.BobSpeed + entry.phase) * Config.BobHeight
		local spin = (entry.age * Config.SpinSpeed + entry.phase) % (math.pi * 2)
		place(entry, entry.origin * CFrame.new(0, bob, 0) * CFrame.Angles(0, spin, 0), popScale(entry.age / Config.PopTime))
	end

	table.sort(ranked, function(a, b)
		return a.dist < b.dist
	end)
	for i, row in ranked do
		local highlight = row.entry.model:FindFirstChildOfClass("Highlight")
		if highlight then
			highlight.Enabled = i <= Config.MaxHighlights
		end
	end
end

function VoltPickupController:Init() end

function VoltPickupController:Start()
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
