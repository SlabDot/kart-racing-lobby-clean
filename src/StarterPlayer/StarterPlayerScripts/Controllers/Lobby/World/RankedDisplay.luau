--!strict
--@title: RankedDisplay
--[[@description:
	The ranked podium in the lobby's shop row: the emblem over it floats and turns, the three places
	breathe in a wave, and pressing the pad spins the emblem up before the ranked queue (1v1 / 2v2 / 3v3)
	opens over it.

	STUDIO CONTRACT -- the model wears the `RankedDisplay` tag; the emblem is the child named `Circle` and
	a place is any part whose name starts First / Second / Third. The pad in front of it is tagged
	`LobbyInteract` with `Action = ranked`. Ranges and spin rates are attributes on the model.

	Tags, the render step and the distance ladder are Shared/PropAnim (docs/lobby-props.md). Client-only.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local InteractionController = require(Controllers:WaitForChild("InteractionController"))
local Shared = Controllers:WaitForChild("Shared")
local PropAnim = require(Shared:WaitForChild("PropAnim"))
local Panels = Controllers:WaitForChild("Lobby"):WaitForChild("Panels")
local RankedQueueController = require(Panels:WaitForChild("RankedQueueController"))

local RankedDisplay = {}

local TAG, ACTION, EMBLEM = "RankedDisplay", "ranked", "Circle"
-- Which place a part belongs to, so the wave runs 1st -> 3rd instead of in child order.
local PLACES: { [string]: number } = { First = 0, Second = 1, Third = 2 }

-- Degrees per second. A press sets the rate outright and rides SPIN_APPROACH back down, so the kick reads
-- as the emblem being let go rather than as a speed setting.
local IDLE_SPIN, NEAR_SPIN, PRESS_SPIN, SPIN_APPROACH = 14, 40, 420, 1.6
-- Same hold as the HUB button's: the server refuses a trip it is still holding without saying so, so
-- without it a refused press is a pad that never answers again.
local TRIP_TITLE, TRIP_PROMPT, TRIP_HOLD = "Ranked", "Go to the Hub", 5
local NEAR_RANGE, MID_RANGE, CULL_RANGE = 20, 70, 220
local FLOAT_RISE, FLOAT_RATE, NEAR_LIFT = 0.35, math.pi * 2 / 3.8, 0.5
local PLACE_RISE, PLACE_RATE, PLACE_PHASE = 0.12, math.pi * 2 / 2.6, 0.8
local BEAM_GAIN, GLOW_RATE = 2.4, 5

type Place = { part: BasePart, home: CFrame, phase: number }

type Display = PropAnim.Lod & {
	root: Model,
	conns: { RBXScriptConnection },
	queued: boolean,
	angle: number,
	rate: number,
	glow: number,
	appliedGlow: number,

	center: Vector3,
	idleSpin: number,
	nearSpin: number,
	emblem: BasePart?,
	emblemHome: CFrame,
	places: { Place },
	beams: { Beam },
	beamBase: { number },
}

-- Weak: the podium dies with the streamed-out room, and a bind ledger must not be what keeps it alive.
local displays: { [Instance]: Display } = setmetatable({}, { __mode = "k" }) :: any
local rig: PropAnim.Rig
local travelling = false

-- Ranked is a hub feature: a reserved server's ladder would be one party's, and a private server's is
-- whoever the owner let in. Both places the pad offers the way home instead.
local function hubOnly(): boolean
	return MatchmakingConfig.IsMatchServer() or MatchmakingConfig.IsPrivateServer()
end

local function tuning(root: Model, name: string, fallback: number): number
	local value = root:GetAttribute(name)
	return if type(value) == "number" and value > 0 then value :: number else fallback
end

local function placePhase(name: string): number?
	for prefix, index in PLACES do
		if string.sub(name, 1, #prefix) == prefix then
			return index * PLACE_PHASE
		end
	end
	return nil
end

-- Measured off the AUTHORED pose: a re-measure while the emblem is mid-turn would bake that turn into its
-- rest pose and walk it off the podium a little further every time.
local function homeOf(part: BasePart, held: CFrame?): CFrame
	local home = held or part.CFrame
	part.CFrame = home
	return home
end

local function measure(display: Display)
	local root = display.root
	local heldEmblem = if display.emblem then display.emblemHome else nil
	local heldPlaces: { [BasePart]: CFrame } = {}
	for _, place in display.places do
		heldPlaces[place.part] = place.home
	end

	local emblem: BasePart? = nil
	local places: { Place } = {}
	local beams, beamBase = {}, {}
	for _, inst in root:GetDescendants() do
		if inst:IsA("Beam") then
			table.insert(beams, inst)
			table.insert(beamBase, inst.Brightness)
		elseif inst:IsA("BasePart") then
			if inst.Name == EMBLEM then
				emblem = inst
				display.emblemHome = homeOf(inst, heldEmblem)
			else
				local phase = placePhase(inst.Name)
				if phase then
					table.insert(places, {
						part = inst,
						home = homeOf(inst, heldPlaces[inst]),
						phase = phase,
					})
				end
			end
		end
	end

	display.near = tuning(root, "NearRange", NEAR_RANGE)
	display.cull = math.max(tuning(root, "CullRange", CULL_RANGE), display.near)
	display.mid = math.clamp(tuning(root, "MidRange", MID_RANGE), display.near, display.cull)
	display.idleSpin = tuning(root, "SpinDegreesPerSecond", IDLE_SPIN)
	display.nearSpin = tuning(root, "NearSpinDegreesPerSecond", NEAR_SPIN)

	display.emblem = emblem
	display.places = places
	display.beams, display.beamBase = beams, beamBase
	display.appliedGlow = -1
	display.center = if emblem then emblem.Position else root:GetPivot().Position
end

local function step(display: Display, at: Vector3?, frameDt: number, clock: number)
	if not (display.emblem or #display.places > 0) then
		return
	end
	local dt, near = PropAnim.due(display, display.center, at, frameDt)
	if not dt then
		return
	end

	local wantSpin = if near then display.nearSpin else display.idleSpin
	display.rate += (wantSpin - display.rate) * math.min(1, dt * SPIN_APPROACH)
	display.angle += math.rad(display.rate) * dt
	display.glow += ((if near then 1 else 0) - display.glow) * math.min(1, dt * GLOW_RATE)

	local emblem = display.emblem
	if emblem then
		local lift = FLOAT_RISE * math.sin(clock * FLOAT_RATE) + NEAR_LIFT * display.glow
		emblem.CFrame = display.emblemHome * CFrame.new(0, lift, 0) * CFrame.Angles(0, display.angle, 0)
	end

	for _, place in display.places do
		local rise = PLACE_RISE * math.sin(clock * PLACE_RATE - place.phase)
		place.part.CFrame = place.home * CFrame.new(0, rise, 0)
	end

	-- The only authored property written here, so it is dropped outright on a device already dropping frames.
	if PropAnim.perf() or math.abs(display.glow - display.appliedGlow) < 0.005 then
		return
	end
	display.appliedGlow = display.glow
	local gain = 1 + (BEAM_GAIN - 1) * display.glow
	for i, beam in display.beams do
		beam.Brightness = display.beamBase[i] * gain
	end
end

-- Streaming hands the podium over a part at a time, so the re-measure waits out the batch.
local function remeasure(display: Display)
	if display.queued then
		return
	end
	display.queued = true
	task.defer(function()
		display.queued = false
		if display.root.Parent then
			measure(display)
			rig.refresh()
		end
	end)
end

local function bind(root: Model)
	if displays[root] then
		return
	end
	local display: Display = {
		root = root,
		conns = {},
		queued = false,
		owed = 0,
		near = NEAR_RANGE,
		mid = MID_RANGE,
		cull = CULL_RANGE,
		angle = 0,
		rate = IDLE_SPIN,
		glow = 0,
		appliedGlow = -1,
		center = root:GetPivot().Position,
		idleSpin = IDLE_SPIN,
		nearSpin = NEAR_SPIN,
		emblemHome = CFrame.identity,
		places = {},
		beams = {},
		beamBase = {},
	} :: any
	displays[root] = display

	local function changed(inst: Instance)
		if inst:IsA("BasePart") or inst:IsA("Beam") then
			remeasure(display)
		end
	end
	-- Tuning is read at measure time, so without this a Studio edit only lands after a stream cycle.
	table.insert(display.conns, root.AttributeChanged:Connect(function()
		remeasure(display)
	end))
	table.insert(display.conns, root.DescendantAdded:Connect(changed))
	table.insert(display.conns, root.DescendantRemoving:Connect(changed))
	measure(display)
end

local function unbind(root: Model)
	local display = displays[root]
	if not display then
		return
	end
	displays[root] = nil
	for _, conn in display.conns do
		conn:Disconnect()
	end
	local emblem = display.emblem
	if emblem and emblem.Parent then
		emblem.CFrame = display.emblemHome
	end
	for _, place in display.places do
		if place.part.Parent then
			place.part.CFrame = place.home
		end
	end
	for i, beam in display.beams do
		if beam.Parent then
			beam.Brightness = display.beamBase[i]
		end
	end
end

function RankedDisplay:Init()
	if hubOnly() then
		InteractionController.relabel(ACTION, TRIP_TITLE, TRIP_PROMPT)
	end

	InteractionController.registerPanel(ACTION, function()
		for _, display in displays do
			display.rate = PRESS_SPIN
		end
		if not hubOnly() then
			RankedQueueController.Open()
			return
		end
		if travelling then
			return
		end
		travelling = true
		-- The same request the HUB button sends; TeleportScreen raises the cover on the attribute the
		-- server sets, so there is nothing to say here.
		Network:FireServer("HubReturnRequest")
		task.delay(TRIP_HOLD, function()
			travelling = false
		end)
	end)
end

function RankedDisplay:Start()
	rig = PropAnim.rig({
		tag = TAG,
		system = "stands",
		bind = bind,
		unbind = unbind,
		ready = function()
			return next(displays) ~= nil
		end,
		step = function(dt, at, clock)
			for _, display in displays do
				step(display, at, dt, clock)
			end
		end,
	})
end

return RankedDisplay
