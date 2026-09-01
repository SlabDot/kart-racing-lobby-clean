--!nonstrict
--@title: KartStandKarts
--[[@description:
	The kart standing on a pedestal: built client-side from the KartId the server stamped, stripped to
	what a prop needs, grounded on the plinth, welded into one assembly and turned on the spot. Private
	to KartStandDisplay, which owns the wiring.

	Client-side because everyone reads the same server-drawn shelf: what nobody pays for is replicating
	~130 parts per pedestal for a model that cannot be touched.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Controllers = script:FindFirstAncestor("Controllers")
local MotionTuning = require(Controllers.Shared.MotionTuning)
local Conns = require(Controllers.Shared.Conns)

local KartStandKarts = {}

local KART_NAME = "DisplayKart"
-- Stamped on the karts THIS module clones, so a pedestal can be asked what it is showing. Never on the
-- authored placeholder, which is the server's instance and not ours to claim.
local BUILT_FOR = "DisplayKartId"
local SPIN_ATTR = "SpinDegreesPerSecond"

-- BUILD ----------------------------------------------------------------------
-- Facing is MEASURED, never assumed: a kart's forward is -Body.RightVector (not its LookVector), and
-- how far that sits from the model's pivot is a property of how each template was built.
local function forwardOffset(model: Model): number
	local body = model:FindFirstChild("Body", true)
	if not (body and body:IsA("BasePart")) then
		return 0
	end
	local local_ = model:GetPivot():VectorToObjectSpace(-body.CFrame.RightVector)
	return math.atan2(-local_.X, -local_.Z)
end

-- A pedestal kart is something to LOOK at: never driven, seated, collided with or given an ability. The
-- roster carries ~32 ParticleEmitters and ~16 Trails PER KART for those jobs, cloned onto every plinth
-- and drawing for as long as the player is in the lobby.
local STRIP_CLASSES = {
	"ParticleEmitter", "Trail", "Beam", "Smoke", "Fire", "Sparkles",
	"Highlight", "Sound", "LuaSourceContainer", "ProximityPrompt", "ClickDetector",
	-- Re-jointed as one welded assembly below, so the template's own joints are remade, not kept.
	"JointInstance", "Constraint", "WeldConstraint",
}

-- Runs BEFORE the model is measured, so the bounding box it rests on is geometry a player can see: the
-- seat and the ability VFX container are invisible parts that otherwise float the kart above its plinth.
local function stripToVisual(model: Model, keep: BasePart?)
	for _, d in model:GetDescendants() do
		local drop = false
		for _, class in STRIP_CLASSES do
			if d:IsA(class) then
				drop = true
				break
			end
		end
		-- Attachments are what the stripped emitters hung on; the rest are mount points for a kart that
		-- races. Nothing visual is left anchored to one.
		drop = drop or d:IsA("Attachment")
		-- Never the root: some shells are built around an invisible Body (see docs/skins.md).
		drop = drop or (d ~= keep and d:IsA("BasePart") and d.Transparency >= 1)
		if drop then
			d:Destroy()
		end
	end
end

-- What a kart RESTS on is the pedestal's own top surface, not the bottom of SlotCFrame: that slot was
-- captured off each stand's authored placeholder and placed by hand, so it agrees with the pedestal on
-- one stand and buries the wheels a fraction on the others.
local function groundY(stand: Instance): number?
	local pedestal = stand:FindFirstChild("Stand")
	if pedestal and pedestal:IsA("Model") then
		local bb, size = pedestal:GetBoundingBox()
		return bb.Position.Y + size.Y / 2
	end
	local slot = stand:GetAttribute("SlotCFrame") :: CFrame?
	local slotSize = stand:GetAttribute("SlotSize") :: Vector3?
	return if slot and slotSize then slot.Position.Y - slotSize.Y / 2 else nil
end

-- A pedestal can hold MORE THAN ONE DisplayKart: ours, and the authored Studio placeholder that
-- streaming hands back every time the room reloads. FindFirstChild returns whichever is first, and
-- reading the placeholder as "nothing built yet" is how a phone rebuilds the same kart every second.
local function ourKart(stand: Instance): Model?
	for _, child in stand:GetChildren() do
		if child.Name == KART_NAME and child:IsA("Model") and child:GetAttribute(BUILT_FOR) then
			return child
		end
	end
	return nil
end

-- The placeholder is the server's instance and not ours to destroy, so it is unparented; a leftover
-- clone of OURS is ours, and leaving one behind leaks a ~130-part kart per restock.
local function clearOthers(stand: Instance, keep: Model?)
	for _, child in stand:GetChildren() do
		if child.Name == KART_NAME and child ~= keep then
			if child:GetAttribute(BUILT_FOR) then
				child:Destroy()
			else
				child.Parent = nil
			end
		end
	end
end

local function build(stand: Instance, kartId: string): Model?
	local templates = ReplicatedStorage:FindFirstChild("KartTemplates")
	local base = templates and templates:FindFirstChild("Base")
	local template = base and base:FindFirstChild(kartId)
	local slot = stand:GetAttribute("SlotCFrame") :: CFrame?
	local slotSize = stand:GetAttribute("SlotSize") :: Vector3?
	if not (template and template:IsA("Model") and slot and slotSize) then
		return nil
	end
	local clone = (template :: Model):Clone()
	clone.Name = KART_NAME
	-- What is ACTUALLY standing there, asked of the model rather than remembered in a table: our clone
	-- dies with the streamed-out room while the stand and its KartId survive.
	clone:SetAttribute(BUILT_FOR, kartId)

	local root = clone.PrimaryPart or clone:FindFirstChild("Body", true)
	if not (root and root:IsA("BasePart")) then
		root = clone:FindFirstChildWhichIsA("BasePart", true)
	end
	stripToVisual(clone, root)

	-- Grounded on the BOUNDING BOX, not the pivot: a kart's pivot sits wherever its Body happened to be
	-- built, so pivoting to the slot buries a tall kart and floats a flat one.
	local bb, size = clone:GetBoundingBox()
	local pivot = clone:GetPivot()
	local face = math.rad((stand:GetAttribute("FaceYaw") :: number?) or 90)
	local ground = groundY(stand) or (slot.Position.Y - slotSize.Y / 2)
	local rest = CFrame.new(slot.Position.X, ground + size.Y / 2, slot.Position.Z)
		* CFrame.fromOrientation(0, face - forwardOffset(clone), 0)
	clone:PivotTo(rest * pivot:ToObjectSpace(bb):Inverse())

	-- ONE welded assembly, not one anchored part per mesh: the turntable then turns the kart by writing
	-- a single root CFrame per frame. PivotTo on an anchored ~40-part model was the most expensive thing
	-- in the render step.
	for _, d in clone:GetDescendants() do
		if d:IsA("BasePart") then
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
			d.Anchored = d == root or root == nil
			if root and d ~= root then
				local weld = Instance.new("WeldConstraint")
				weld.Part0 = root
				weld.Part1 = d
				weld.Parent = root
			end
		end
	end
	clone.PrimaryPart = root

	clone.Parent = stand
	clearOthers(stand, clone)
	return clone
end

-- TURNTABLE ------------------------------------------------------------------
-- The spin is about the kart's own vertical centre line, NOT its pivot: a kart's pivot sits wherever
-- its Body happened to be built, and turning about that makes the model orbit the pedestal.
local DEFAULT_SPIN = 18
-- A pedestal only turns for someone standing at it. Measured from the PLAYER rather than the camera: a
-- camera pulled back over the lobby should not restart three of them.
local SPIN_CULL_SQ = 250 * 250

-- `root` is the welded assembly root build() left us, nil for the authored placeholder (the server's
-- model, not ours to re-joint). The pivot pair, the radians and the kart's lowest point are folded in
-- here because they are otherwise recomputed per stand per frame -- or per second -- for values that
-- only change on a re-capture.
type Turntable = {
	model: Model,
	root: BasePart?,
	rest: CFrame,
	pivot: CFrame,
	unpivot: CFrame,
	cx: number,
	cz: number,
	radians: number,
	bottom: number,
	grounded: boolean,
}
-- Strong on purpose (a weak Instance key is collectable while the stand is alive); Conns.onRelease
-- in `watch` is what empties it. `spin`'s prune only fires when the KART dies, not when the stand does.
local turning: { [Instance]: Turntable } = {}

local function capture(stand: Instance)
	local model = ourKart(stand) or stand:FindFirstChild(KART_NAME)
	if not (model and model:IsA("Model")) then
		turning[stand] = nil
		return
	end
	local bb, size = model:GetBoundingBox()
	-- Only OUR clone is welded (see build); the placeholder keeps the whole-model path.
	local root = if model:GetAttribute(BUILT_FOR) then model.PrimaryPart else nil
	local cx, cz = bb.Position.X, bb.Position.Z
	turning[stand] = {
		model = model,
		root = root,
		rest = if root then root.CFrame else model:GetPivot(),
		pivot = CFrame.new(cx, 0, cz),
		unpivot = CFrame.new(-cx, 0, -cz),
		cx = cx,
		cz = cz,
		radians = math.rad((stand:GetAttribute(SPIN_ATTR) :: number?) or DEFAULT_SPIN),
		bottom = bb.Position.Y - size.Y / 2,
		grounded = false,
	}
end

-- Re-resolved only when the character is replaced, which is what a respawn does.
local knownCharacter: Model? = nil
local knownRoot: BasePart? = nil

local function eye(): Vector3?
	local character = Players.LocalPlayer.Character
	if character ~= knownCharacter then
		knownCharacter = character
		local part = character and (character.PrimaryPart or character:FindFirstChild("HumanoidRootPart"))
		knownRoot = if part and part:IsA("BasePart") then part :: BasePart else nil
	end
	if knownRoot then
		return knownRoot.Position
	end
	-- No character (spectating, still spawning): fall back to where the player is LOOKING from, so a
	-- lobby cutscene that frames the shelf still shows it turning.
	local camera = Workspace.CurrentCamera
	return camera and camera.CFrame.Position
end

-- Rebuild only when the KART changes: Left ticks down on every sale, and tearing a 130-part model down
-- for a number that did not change the model would visibly reset the turntable.
--
-- "Changed" is asked of the PEDESTAL, not of a table of what we last decided to build. build() returns
-- nil whenever the room has not finished streaming, and the sign is painted on a path that cannot fail
-- -- so a build written off after one attempt is how a plinth ends up wearing last cycle's kart under
-- this cycle's name. Every retry is free and the model can never disagree with the sign.
function KartStandKarts.rebuild(stand: Instance)
	local id = stand:GetAttribute("KartId")
	if type(id) ~= "string" or id == "" then
		return
	end
	local standing = ourKart(stand)
	if standing and standing:GetAttribute(BUILT_FOR) == id then
		return
	end
	if build(stand, id) then
		capture(stand)
	end
end

-- The plinth is a seven-mesh model that streams in a piece at a time, so the surface measured while the
-- kart was being built can be a half-arrived pedestal, landing the kart a fraction inside the finished
-- one. Nudged in place rather than rebuilt, and LATCHED once it lands: the spin is yaw-only, so the
-- kart's own lowest point never moves again, and re-measuring it every second was two bounding boxes
-- per stand for a no-op. Re-armed by anything arriving under the stand.
local GROUND_EPSILON = 0.005

function KartStandKarts.reground(stand: Instance)
	local t = turning[stand]
	if not t or t.grounded then
		return
	end
	local ground = groundY(stand)
	if not ground then
		return
	end
	local delta = ground - t.bottom
	if math.abs(delta) < GROUND_EPSILON then
		t.grounded = true
		return
	end
	local lift = Vector3.new(0, delta, 0)
	t.rest += lift
	t.bottom += delta
	if t.root then
		t.root.CFrame += lift
	else
		t.model:PivotTo(t.model:GetPivot() + lift)
	end
end

-- Drops the leftovers a restock or a stream-in left on the plinth.
function KartStandKarts.tidy(stand: Instance)
	local mine = ourKart(stand)
	if mine then
		clearOthers(stand, mine)
	end
end

-- The angle is read off the clock rather than accumulated, so a pedestal that was culled, stopped by
-- the motion ladder or left behind for a race comes back at the pose it would have held all along.
function KartStandKarts.spin(now: number)
	if MotionTuning.lobbyStops("stands") then
		return
	end
	local at = eye()
	for stand, t in turning do
		if not t.model.Parent then
			turning[stand] = nil
			continue
		end
		if t.radians == 0 then
			continue
		end
		-- Horizontal only: the whole room is on one floor, so height says nothing about whether somebody
		-- is standing at this pedestal.
		if at then
			local dx, dz = t.cx - at.X, t.cz - at.Z
			if dx * dx + dz * dz > SPIN_CULL_SQ then
				continue
			end
		end
		local about = t.pivot * CFrame.Angles(0, t.radians * now, 0) * t.unpivot
		if t.root then
			t.root.CFrame = about * t.rest
		else
			t.model:PivotTo(about * t.rest)
		end
	end
end

function KartStandKarts.watch(stand: Instance)
	-- The rate is read once into the turntable, so a live edit needs a re-capture to land.
	Conns.instance(stand, stand:GetAttributeChangedSignal(SPIN_ATTR):Connect(function()
		capture(stand)
	end))
	-- Anything arriving means the plinth may have grown under the kart standing on it.
	Conns.instance(stand, stand.DescendantAdded:Connect(function()
		local t = turning[stand]
		if t then
			t.grounded = false
		end
	end))
	-- The placeholder does not only arrive BEFORE we replace it: every re-entry hands the server's copy
	-- back, landing a second DisplayKart on a pedestal that was already correct.
	Conns.instance(stand, stand.ChildAdded:Connect(function(child)
		if child.Name ~= KART_NAME then
			return
		end
		KartStandKarts.rebuild(stand)
		if ourKart(stand) then
			KartStandKarts.tidy(stand)
		else
			capture(stand)
		end
	end))
	Conns.onRelease(stand, function()
		turning[stand] = nil
	end)
	KartStandKarts.rebuild(stand)
	capture(stand) -- spin the authored placeholder until the first KartId lands
end

return KartStandKarts
