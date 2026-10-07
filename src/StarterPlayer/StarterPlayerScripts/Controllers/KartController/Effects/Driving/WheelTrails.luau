--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: WheelTrails
--[[@description:
	Per-kart rear-wheel trails, cloned at spawn from Assets.WheelTrails (edit them there in
	Studio) so the kart templates ship without them. A model skin may author its own entry and
	falls back to its kart's. On whenever the kart is grounded and moving. Cosmetic, no replication.
]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local KartController = script:FindFirstAncestor("KartController")

local Types = require(Shared:WaitForChild("Kart"):WaitForChild("Types"))
local VfxGate = require(KartController.Effects.VfxGate)

local WheelTrails = {}

export type Handle = { detach: () -> () }

local VELOCITY_THRESHOLD = 5
local ANCHORS = { "EndTrail1", "EndTrail2" }

-- Authored anchor heights are inconsistent per kart -- some sit BELOW their own tyre contact patch,
-- so the ribbon renders inside the road. Ride a fixed height over each kart's measured contact
-- plane instead of trusting the authored Y. Clearance covers suspension compression, which pulls
-- the body (and these attachments) down toward the wheels.
local RIDE_HEIGHT = 0.6
-- Drift anchors, not TireTrails: the tyre-contact ones sit low enough that suspension travel
-- sinks the trail into the road. Not every kart authors Drifting/Back, so fall back down the chain.
local ANCHOR_SETS = { { "Drifting", "Back" }, { "Drifting" }, { "TireTrails" } }

local function anchorFolder(container: Instance): Instance?
	for _, path in ANCHOR_SETS do
		local node: Instance? = container
		for _, segment in path do
			node = node and node:FindFirstChild(segment)
		end
		if node and node:FindFirstChild(ANCHORS[1]) and node:FindFirstChild(ANCHORS[2]) then
			return node
		end
	end
	return nil
end

-- Lowest point of the kart's wheels, in `container` object space. Hover karts have none; nil then
-- means "keep the authored height". Projected onto the container's up axis rather than read off
-- Size.Y so a canted or rotated wheel still measures its true bottom. Name PREFIX, not a substring:
-- every kart has a `SteeringWheel`, which is the only match on a hover kart and sits cockpit-high.
local function contactPlaneY(kartModel: Model, container: BasePart): number?
	local containerCF = container.CFrame
	local up = containerCF.UpVector
	local lowest: number? = nil
	for _, d in kartModel:GetDescendants() do
		if not (d:IsA("BasePart") and string.match(d.Name, "^Wheel")) then
			continue
		end
		local part = d :: BasePart
		local cf, size = part.CFrame, part.Size
		local halfSpan = 0.5
			* (
				math.abs(cf.RightVector:Dot(up)) * size.X
				+ math.abs(cf.UpVector:Dot(up)) * size.Y
				+ math.abs(cf.LookVector:Dot(up)) * size.Z
			)
		local y = containerCF:PointToObjectSpace(part.Position).Y - halfSpan
		if not lowest or y < lowest then
			lowest = y
		end
	end
	return lowest
end

-- The spawned model keeps its template's name, so `modelName` is the equipped skin's id
-- ("Kart1_HoverKart") or just the kartId when none is on.
--
-- A skin RESTYLES its kart's trail rather than replacing it: its entry holds a `TrailColor`
-- ColorSequence and no Trail children, so the ribbons themselves — textures, widths, lifetimes, how
-- many layers — still come from the kart. Retexture Kart1's trail in Studio and HoverKart follows
-- it. Returns (trail source, colour override).
--
-- A skin that needs genuinely different ribbons can author Trail children instead; those win
-- outright and it stops tracking the kart. Neither = the kart's own trail, unchanged.
local function assetFor(kartId: string, modelName: string?): (Attachment?, ColorSequence?)
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local folder = assets and assets:FindFirstChild("WheelTrails")
	if not folder then
		warn("[WheelTrails] Assets.WheelTrails missing; wheel trails off")
		return nil, nil
	end
	local function entry(name: string?): Attachment?
		local e = name and folder:FindFirstChild(name)
		return if e and e:IsA("Attachment") then e :: Attachment else nil
	end
	local base = entry(kartId) or entry("Default")
	local skin = if modelName ~= kartId then entry(modelName) else nil
	if not skin then
		return base, nil
	end
	if skin:FindFirstChildWhichIsA("Trail") then
		return skin, nil
	end
	local tint = skin:GetAttribute("TrailColor")
	return base, if typeof(tint) == "ColorSequence" then tint :: ColorSequence else nil
end

-- Everything `attach` needs in place. Callers that attach to a streamed-in world prop rather than a
-- freshly spawned kart poll this first: streaming hands over the model before its VFX parts, and
-- attach can only return the silent noop for a kart that is still missing them.
function WheelTrails.ready(kartModel: Model): boolean
	local container = kartModel:FindFirstChild("VFXContainer") :: BasePart?
	if not (container and anchorFolder(container)) then
		return false
	end
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	return assets ~= nil and assets:FindFirstChild("WheelTrails") ~= nil
end

type Entry = { kartModel: Model, state: Types.KartState, setOn: (boolean) -> () }

-- ONE Heartbeat for every trailing kart rather than one per kart: a full grid opened a dozen
-- connections that each did the gate's three attribute reads on the same frame, and the lobby held
-- four open for showcase props whose answer never changed. Bound only while something is watching.
local watched: { [Entry]: boolean } = {}
local heartbeat: RBXScriptConnection? = nil
-- The decision is a speed threshold crossing and a trail's lifetime is measured in whole seconds, so
-- re-deciding it at render rate buys nothing anybody can see.
local EVAL_INTERVAL = 1 / 20
local lastEvalAt = 0

local function evaluate()
	for entry in watched do
		local kartModel = entry.kartModel
		if not kartModel.Parent then
			continue
		end
		-- Cross-layer kart (another match): don't trail for it.
		if VfxGate.suppressed(kartModel) then
			entry.setOn(false)
		else
			local state = entry.state
			entry.setOn(state.onGround and math.abs(state.velocity) > VELOCITY_THRESHOLD)
		end
	end
end

local function refreshWatch()
	local want = next(watched) ~= nil
	if want == (heartbeat ~= nil) then
		return
	end
	if want then
		heartbeat = RunService.Heartbeat:Connect(function()
			local now = os.clock()
			if now - lastEvalAt < EVAL_INTERVAL then
				return
			end
			lastEvalAt = now
			evaluate()
		end)
	else
		(heartbeat :: RBXScriptConnection):Disconnect()
		heartbeat = nil
	end
end

-- `static` = this kart is always driving and its gate never moves (a lobby showcase prop): the trails
-- are switched on once and nothing is watched.
function WheelTrails.attach(kartModel: Model, state: Types.KartState, kartId: string, static: boolean?): Handle
	local noop: Handle = { detach = function() end }

	local container = kartModel:FindFirstChild("VFXContainer") :: BasePart?
	local anchors = container and anchorFolder(container)
	if not (container and anchors) then
		return noop
	end

	local asset, tint = assetFor(kartId, kartModel.Name)
	if not asset then
		return noop
	end
	local authoredSpan = asset:FindFirstChildWhichIsA("Attachment")
	local span = if authoredSpan then authoredSpan.CFrame.Position.Magnitude else 0
	local rideY = contactPlaneY(kartModel, container)
	if rideY then
		rideY += RIDE_HEIGHT
	end

	local created: { Attachment } = {}
	local trails: { Trail } = {}

	for _, name in ANCHORS do
		local anchor = anchors:FindFirstChild(name) :: Attachment?
		local anchorSpan = anchor and anchor:FindFirstChildWhichIsA("Attachment")
		if not (anchor and anchor:IsA("Attachment") and anchorSpan) then
			continue
		end

		-- Parented straight to VFXContainer, NOT into the anchor's folder: KartFX gathers every
		-- emitter under those and would drive these against this module's gating. Wheel-parented
		-- attachments are unusable -- Motor6D spins the wheels, whirling a two-point trail.
		local base = anchor.CFrame
		if rideY then
			local p = base.Position
			base = base - p + Vector3.new(p.X, rideY, p.Z)
		end

		local a0 = Instance.new("Attachment")
		a0.Name = "WheelTrail"
		a0.CFrame = base
		a0.Parent = container

		-- Anchor's span direction (already correct for this kart) at the authored length, so each
		-- kart keeps the trail thickness it was built with.
		local dir = anchorSpan.CFrame.Position
		local offset = if dir.Magnitude > 1e-3 and span > 0 then dir.Unit * span else dir
		local a1 = Instance.new("Attachment")
		a1.Name = "WheelTrailEnd"
		a1.CFrame = base * CFrame.new(offset)
		a1.Parent = container

		for _, c in asset:GetChildren() do
			if c:IsA("Trail") then
				local t = c:Clone()
				if tint then
					t.Color = tint
				end
				t.Attachment0 = a0
				t.Attachment1 = a1
				t.Enabled = false
				t.Parent = a0
				table.insert(trails, t)
			end
		end
		table.insert(created, a0)
		table.insert(created, a1)
	end

	if #trails == 0 then
		for _, a in created do
			a:Destroy()
		end
		return noop
	end

	local on = false
	local bound = true

	local function setOn(v: boolean)
		if on == v then
			return
		end
		on = v
		for _, t in trails do
			t.Enabled = v
		end
	end

	local entry: Entry? = nil
	-- A prop that is always driving (the lobby showcase karts) has no state to watch: the answer was
	-- settled when it was built, and re-asking cost a Heartbeat and the gate's attribute reads every
	-- frame to arrive back at "on".
	if static then
		setOn(true)
	else
		entry = { kartModel = kartModel, state = state, setOn = setOn }
		watched[entry :: Entry] = true
		refreshWatch()
	end

	local function detach()
		if not bound then
			return
		end
		bound = false
		if entry then
			watched[entry :: Entry] = nil
			refreshWatch()
		end
		for _, a in created do
			if a.Parent then
				a:Destroy()
			end
		end
	end
	return { detach = detach }
end

return WheelTrails
