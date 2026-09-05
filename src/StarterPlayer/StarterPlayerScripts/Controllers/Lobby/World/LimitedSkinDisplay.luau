--!strict
--@title: LimitedSkinDisplay
--[[@description:
	The limited-skin podium in the training room: the kart over it turns and hovers, the plates under it
	breathe in a wave, and the sign above it counts down the copies that are left.

	STUDIO CONTRACT -- the podium wears the `LimitedSkinDisplay` tag and a `Skin` attribute naming the
	KartSkinConfig row it shows; the kart is the child Model and a plate is any part whose name starts
	First / Second / Third. The sign is a separate instance tagged `LimitedStockSign` (same `Skin`
	attribute), holding a BillboardGui whose `Left` label is the count and whose `Title` / `Shadow` pair
	is the name. The pad in front of it is tagged `LobbyInteract` with `Action = shop-limited` and wants a
	`Range` wider than the lobby's: the kart is fifteen studs of bodywork, so a 16-stud prompt only arms
	once you are stood inside the podium. Ranges and spin rates are attributes on the podium.

	The count is LimitedStock's, which is the same advisory number the shop and garage cards draw --
	it moves on other servers between pushes, and the server is what refuses the last copy.

	Tags, the render step and the distance ladder are Shared/PropAnim (docs/lobby-props.md). Client-only.
]]

local CollectionService = game:GetService("CollectionService")
local Workspace = game:GetService("Workspace")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local KartSkinConfig = require(ReplicatedStorage.Config.KartSkinConfig)
local StockText = require(ReplicatedStorage.Config.StockText)

local Controllers = script:FindFirstAncestor("Controllers")
local InteractionController = require(Controllers:WaitForChild("InteractionController"))
local Shared = Controllers:WaitForChild("Shared")
local PropAnim = require(Shared:WaitForChild("PropAnim"))
local PlayerState = require(Shared:WaitForChild("PlayerState"))
local LimitedStock = require(Shared:WaitForChild("LimitedStock"))
local ShopLimited = require(Controllers:WaitForChild("Lobby"):WaitForChild("Panels"):WaitForChild("ShopLimited"))

local LimitedSkinDisplay = {}

local TAG, SIGN_TAG, SKIN_ATTR = "LimitedSkinDisplay", "LimitedStockSign", "Skin"
-- The pad in front of it. It BUYS rather than opening the shop: there is no shelf to walk to in the
-- training room and a full-screen page would cover the room you came to drive in, so Roblox's own
-- purchase dialog is the confirm -- the same call the golden wheels make.
local ACTION = "shop-limited"
-- Which plates ride the wave, and how far apart in it they sit.
local PLATES: { [string]: number } = { First = 0, Second = 1, Third = 2 }
local COUNT_LABEL, NAME_LABELS = "Left", { "Title", "Shadow" }

-- Degrees per second, each overridable by an attribute of the same name on the podium. Faster than the
-- ranked emblem these numbers came from -- this is a KART, and a full turn is fifteen studs of bodywork
-- going past, which at the emblem's rate read as stuck -- but a showpiece turns to be looked at, so it
-- sits well under the wheel stands' 48. A press sets the rate outright and rides SPIN_APPROACH back
-- down, so the kick reads as the kart being let go.
local IDLE_SPIN, NEAR_SPIN, PRESS_SPIN, SPIN_APPROACH = 20, 48, 420, 1.6
-- Wider bands than a lobby prop's, each overridable on the podium. The LOD ladder drops to 24Hz past
-- `near` and 8Hz past `mid`, and this is a showpiece watched from across the training room -- at the
-- ranked podium's 20 studs it was choppy everywhere you would actually stand to look at it.
local NEAR_RANGE, MID_RANGE, CULL_RANGE = 45, 110, 260
local FLOAT_RISE, FLOAT_RATE, NEAR_LIFT = 0.5, math.pi * 2 / 4.2, 0.7
-- Degrees of bank, rolled out of the hover rather than driven on its own clock: a kart that only rises
-- and falls reads as an image on a lift, and one that banks with it reads as flying. Held in radians:
-- this is per-frame arithmetic and math.rad is a call.
local BANK = math.rad(3)
local DEG = math.pi / 180
local PLATE_RISE, PLATE_RATE, PLATE_PHASE = 0.12, math.pi * 2 / 2.6, 0.8
local BEAM_GAIN, GLOW_RATE = 2.4, 5

-- ONE flat move list, kart parts first (`kartCount` of them) then the plates, so a frame is a single
-- Workspace:BulkMoveTo rather than a property write per part. `Model:PivotTo` was the first version and
-- is what read as the kart stuttering: it re-walks the model's descendants on every call, and this one
-- ships over a hundred of them.
--   rels    kart: hub-relative, so the pose composes onto it. Plate: its authored CFrame.
--   poses   scratch, refilled in place every frame -- a fresh table per frame is one per prop per frame.
--   homes   the authored CFrame, for putting everything back on unbind.
--   phases  plates only, indexed alongside the rest.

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
	kart: Model?,
	parts: { BasePart },
	rels: { CFrame },
	poses: { CFrame },
	homes: { CFrame },
	phases: { number },
	kartCount: number,
	hub: CFrame,
	beams: { Beam },
	beamBase: { number },
}

-- Weak: the podium dies with the streamed-out room, and a bind ledger must not be what keeps it alive.
local displays: { [Instance]: Display } = setmetatable({}, { __mode = "k" }) :: any
local signs: { [Instance]: boolean } = setmetatable({}, { __mode = "k" }) :: any
local rig: PropAnim.Rig

-- The skin a surface is showing: its own attribute, else the only limited row there is. Written down
-- once in Studio and never again -- a second drop gets its own podium with its own attribute.
local function skinOf(inst: Instance): string?
	local pinned = inst:GetAttribute(SKIN_ATTR)
	if type(pinned) == "string" and #pinned > 0 then
		return pinned :: string
	end
	return KartSkinConfig.limitedIds()[1]
end

local function tuning(root: Model, name: string, fallback: number): number
	local value = root:GetAttribute(name)
	return if type(value) == "number" and value > 0 then value :: number else fallback
end

local function platePhase(name: string): number?
	for prefix, index in PLATES do
		if string.sub(name, 1, #prefix) == prefix then
			return index * PLATE_PHASE
		end
	end
	return nil
end

-- Measured off the AUTHORED pose: a re-measure while the kart is mid-turn would bake that turn into
-- its rest pose and walk it off the podium a little further every time.
local function homeOf(part: BasePart, held: CFrame?): CFrame
	local home = held or part.CFrame
	part.CFrame = home
	return home
end

local function kartIn(root: Model): Model?
	return root:FindFirstChildWhichIsA("Model")
end

local function measure(display: Display)
	local root = display.root
	-- What each part was measured as LAST time. A re-measure puts everything back to the authored pose
	-- before taking a new one: a box taken mid-turn bakes that turn into the rest pose and walks the
	-- kart off its podium a little further every time.
	local held: { [BasePart]: CFrame } = {}
	for i, part in display.parts do
		held[part] = display.homes[i]
	end

	local beams, beamBase = {}, {}
	for _, inst in root:GetDescendants() do
		if inst:IsA("Beam") then
			table.insert(beams, inst)
			table.insert(beamBase, inst.Brightness)
		end
	end

	display.near = tuning(root, "NearRange", NEAR_RANGE)
	display.cull = math.max(tuning(root, "CullRange", CULL_RANGE), display.near)
	display.mid = math.clamp(tuning(root, "MidRange", MID_RANGE), display.near, display.cull)
	display.idleSpin = tuning(root, "SpinDegreesPerSecond", IDLE_SPIN)
	display.nearSpin = tuning(root, "NearSpinDegreesPerSecond", NEAR_SPIN)
	display.beams, display.beamBase = beams, beamBase
	display.appliedGlow = -1

	local parts: { BasePart } = {}
	local rels: { CFrame } = {}
	local homes: { CFrame } = {}
	local phases: { number } = {}
	local kart = kartIn(root)
	local kartCount = 0
	if kart then
		local moving: { BasePart } = {}
		for _, inst in kart:GetDescendants() do
			if inst:IsA("BasePart") then
				local home = held[inst]
				if home then
					inst.CFrame = home
				end
				table.insert(moving, inst)
			end
		end
		local hub, size = kart:GetBoundingBox()
		if size.Magnitude < 1e-3 then
			kart = nil -- nothing streamed in yet; the DescendantAdded watch re-measures
		else
			local inverse = hub:Inverse()
			for i, part in moving do
				parts[i], rels[i], homes[i] = part, inverse * part.CFrame, part.CFrame
			end
			kartCount = #moving
			display.hub, display.center = hub, hub.Position
		end
	end
	if not kart then
		display.center = root:GetPivot().Position
	end

	local base = root:FindFirstChild("Base")
	for _, inst in (base or root):GetChildren() do
		if inst:IsA("BasePart") then
			local phase = platePhase(inst.Name)
			if phase then
				local home = homeOf(inst, held[inst])
				local i = #parts + 1
				parts[i], rels[i], homes[i], phases[i] = inst, home, home, phase
			end
		end
	end

	display.kart, display.kartCount = kart, kartCount
	display.parts, display.rels, display.homes, display.phases = parts, rels, homes, phases
	display.poses = table.create(#parts, CFrame.identity)
end

local function step(display: Display, at: Vector3?, frameDt: number, clock: number)
	local parts = display.parts
	if #parts == 0 then
		return
	end
	local dt, near = PropAnim.due(display, display.center, at, frameDt)
	if not dt then
		return
	end

	local wantSpin = if near then display.nearSpin else display.idleSpin
	display.rate += (wantSpin - display.rate) * math.min(1, dt * SPIN_APPROACH)
	display.angle += display.rate * DEG * dt
	display.glow += ((if near then 1 else 0) - display.glow) * math.min(1, dt * GLOW_RATE)

	local rels, poses, phases = display.rels, display.poses, display.phases
	local kartCount = display.kartCount
	if kartCount > 0 then
		local wave = math.sin(clock * FLOAT_RATE)
		local lift = FLOAT_RISE * wave + NEAR_LIFT * display.glow
		-- Translation on the LEFT so the lift lands in world space. The bank goes on the far side of the
		-- spin, so it stays the kart's own roll instead of tipping the whole turntable.
		local pose = CFrame.new(0, lift, 0)
			* display.hub
			* CFrame.Angles(0, display.angle, 0)
			* CFrame.Angles(0, 0, BANK * wave)
		for i = 1, kartCount do
			poses[i] = pose * rels[i]
		end
	end
	-- A world-space add rather than a CFrame multiply: the plates only ever rise, and `home * CFrame.new`
	-- would lift one along its own axis on any plate the designer tilted.
	local plateClock = clock * PLATE_RATE
	for i = kartCount + 1, #parts do
		poses[i] = rels[i] + Vector3.new(0, PLATE_RISE * math.sin(plateClock - phases[i]), 0)
	end
	-- ONE move for the whole podium: BulkMoveTo skips the per-part property path, and FireCFrameChanged
	-- is the cheapest mode that still lets anything watching a part keep up.
	Workspace:BulkMoveTo(parts, poses, Enum.BulkMoveMode.FireCFrameChanged)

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

-- Streaming hands the podium over a part at a time and each arrival moves the box the kart is measured
-- from, so the re-measure waits out the batch.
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
		parts = {},
		rels = {},
		poses = {},
		homes = {},
		phases = {},
		kartCount = 0,
		hub = CFrame.identity,
		beams = {},
		beamBase = {},
	} :: any
	displays[root] = display

	local function watch(signal: RBXScriptSignal, fn: (any) -> ())
		table.insert(display.conns, signal:Connect(fn))
	end
	-- Tuning is read at measure time, so without this a Studio edit only lands after a stream cycle.
	watch(root.AttributeChanged, function()
		remeasure(display)
	end)
	local function changed(inst: Instance)
		if inst:IsA("BasePart") or inst:IsA("Beam") then
			remeasure(display)
		end
	end
	watch(root.DescendantAdded, changed)
	watch(root.DescendantRemoving, changed)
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
	for i, part in display.parts do
		if part.Parent then
			part.CFrame = display.homes[i]
		end
	end
	for i, beam in display.beams do
		if beam.Parent then
			beam.Brightness = display.beamBase[i]
		end
	end
end

-- THE SIGN. Repainted rather than animated, so it is not on the render step at all: a count only moves
-- when a copy sells somewhere in the game.
local function paintSign(sign: Instance)
	local skinId = skinOf(sign)
	local skin = if skinId then KartSkinConfig.findSkin(skinId) else nil
	local total = if skinId then KartSkinConfig.limitOf(skinId) else nil
	local left = LimitedStock.remaining(skinId)
	for _, label in sign:GetDescendants() do
		if not label:IsA("TextLabel") then
			continue
		end
		if label.Name == COUNT_LABEL then
			-- Before the first push there is no honest remainder to draw, so the sign says how many were
			-- ever made instead of guessing one.
			label.Text = if left and total
				then StockText.limitedRatio(left, total)
				elseif total then StockText.limitedTotal(total)
				else ""
		elseif skin and table.find(NAME_LABELS, label.Name) then
			-- Both halves of the shadow twin, or the copy behind shows through as the old name.
			label.Text = string.upper(skin.Name)
		end
	end
end

local function paintSigns()
	for sign in signs do
		if sign.Parent then
			paintSign(sign)
		end
	end
end

function LimitedSkinDisplay:Init()
	InteractionController.registerPanel(ACTION, function(pad: BasePart?)
		-- Off the PAD where it says so, so a second podium sells its own drop rather than this one's.
		local skinId = (pad and skinOf(pad)) or ShopLimited.firstId()
		if skinId then
			ShopLimited.buy(skinId)
		end
		for _, display in displays do
			if display.kart then
				display.rate = PRESS_SPIN
			end
		end
	end)
end

function LimitedSkinDisplay:Start()
	rig = PropAnim.rig({
		tag = TAG,
		system = "stands",
		-- The podium stands in the TRAINING room, which is not lobby-side: on the default gate it would
		-- bind and never be stepped, so it would sit dead in the one room it is in.
		active = function()
			return PlayerState.isLobby() or PlayerState.isTraining()
		end,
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

	for _, sign in CollectionService:GetTagged(SIGN_TAG) do
		signs[sign] = true
		paintSign(sign)
	end
	CollectionService:GetInstanceAddedSignal(SIGN_TAG):Connect(function(sign)
		signs[sign] = true
		paintSign(sign)
	end)
	CollectionService:GetInstanceRemovedSignal(SIGN_TAG):Connect(function(sign)
		signs[sign] = nil
	end)
	LimitedStock.onChange(paintSigns)
end

return LimitedSkinDisplay
