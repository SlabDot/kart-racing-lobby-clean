--!nonstrict
--@title: KartStandDisplay
--[[@description:
	Paints the billboards over the three kart pedestals in Workspace["Kart Selecting"]: each stand's
	Title + Stock, and the shared Restock countdown.

	KartStandService (server) owns WHAT is on each pedestal and stamps it on the stand folder as
	KartId / KartName / Rarity / Volts / Left / ResetsAt. This only reads those, so the sign can never
	disagree with the kart standing under it.

	Signs live on Workspace["Kart Selecting"].StockSigns as attachments (Left / Middle / Right /
	Restock); a stand says which one is its own through its Sign attribute rather than by position, so
	the room can be rearranged in Studio without touching this.

	STREAMING. The lobby streams in well after the client boots and its parts are REPLACED on every
	re-entry, so nothing is resolved once at startup — same rule AbilityShopDisplay works to.

	Client-only. Nothing found (the match place has no lobby) = nothing to bind.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local RarityConfig = require(ReplicatedStorage.Config.RarityConfig)
local KartStockConfig = require(ReplicatedStorage.Config.KartStockConfig)
local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)

local Controllers = script:FindFirstAncestor("Controllers")
local RarityText = require(Controllers.Shared.RarityText)
local RarityVfx = require(Controllers.Shared.RarityVfx)
local StateArt = require(Controllers.Shared.StateArt)
local UIAnim = require(Controllers.Shared.UIAnim)

local KartStandDisplay = {}

local TAG = "KartStand"
local ROOT = "Kart Selecting"
local HOLDERS = "Kart Holders"
local KART_NAME = "DisplayKart"
-- Stamped on the karts THIS module clones, so a pedestal can be asked what it is showing. Never on the
-- authored placeholder, which is the server's instance and not ours to claim.
local BUILT_FOR = "DisplayKartId"

-- Weak: stands die with the streamed-out room, and a bind ledger must not be what keeps them alive.
local bound: { [Instance]: boolean } = setmetatable({}, { __mode = "k" }) :: any

-- RECURSIVE, and in one place. The four copies of this were `Workspace:FindFirstChild(ROOT)` — a
-- direct-children-only lookup that works purely because the room happens to sit at the top of
-- Workspace today. Nest it under Lobby, where the rest of the lobby lives, and every sign, tint and
-- rebuild in this file silently resolves to nil forever. See docs/workspace lobby layout.
local function sceneRoot(): Instance?
	return Workspace:FindFirstChild(ROOT, true)
end

-- Which stand a thing belongs to, from its own name or its nearest named ancestor. ONE rule for the
-- whole room: the sign attachments, the LED fixtures and the pedestals are all named Stand<n>, so
-- nothing has to be kept in step with an attribute that a rename can silently invalidate.
-- Case-insensitive, because these get renamed by hand.
local function standIndexIn(inst: Instance, root: Instance): number?
	local node: Instance? = inst
	while node and node ~= root do
		local n = string.match(string.lower(node.Name), "^stand(%d+)")
		if n then
			return tonumber(n)
		end
		node = node.Parent
	end
	return nil
end

local function signFor(stand: Instance): Instance?
	local root = sceneRoot()
	local signs = root and root:FindFirstChild("StockSigns")
	if not signs then
		return nil
	end
	local want = stand:GetAttribute("StandIndex")
	for _, attachment in signs:GetChildren() do
		local n = tonumber(string.match(string.lower(attachment.Name), "^stand(%d+)") or "")
		if n and n == want then
			return attachment:FindFirstChildWhichIsA("BillboardGui")
		end
	end
	return nil
end

-- LED TINT -------------------------------------------------------------------
-- Every fixture around a pedestal wears the tier of the kart standing on it. The room groups them
-- three different ways -- inside StandN, as Limited Lights.StandNLight, as Small Lights
-- Limited.StandNUpLight -- so ownership is read from the NAME rather than from parenting or
-- proximity: an artist dragging a fixture somewhere else in the folder must not silently hand it to
-- another stand, and the names are what they were authored to be.
local UNSTOCKED_DIM = 0.72 -- how far toward black an unstocked stand's LEDs fall
local RAINBOW_SPEED = 0.15 -- cycles per second for the Mythic tier

local lit: { [number]: { parts: { BasePart }, lights: { Light } } } = {}
local litDirty = true

local function holders(): Instance?
	local root = sceneRoot()
	return root and root:FindFirstChild(HOLDERS)
end

local function collectLit()
	litDirty = false
	table.clear(lit)
	local root = holders()
	if not root then
		litDirty = true -- the lobby hasn't streamed in yet; try again next frame
		return
	end
	for _, d in root:GetDescendants() do
		local neon = d:IsA("BasePart") and d.Material == Enum.Material.Neon
		local light = d:IsA("Light")
		-- The kart's OWN neon (tail lights, engine glow) belongs to the kart, not the pedestal. It also
		-- changes identity on every swap, so tinting it would leave the tier smeared across whichever
		-- model happened to be standing there.
		if (neon or light) and not d:FindFirstAncestor(KART_NAME) then
			local idx = standIndexIn(d, root)
			if idx then
				local bucket = lit[idx]
				if not bucket then
					bucket = { parts = {}, lights = {} }
					lit[idx] = bucket
				end
				if neon then
					table.insert(bucket.parts, d :: BasePart)
				else
					table.insert(bucket.lights, d :: Light)
				end
			end
		end
	end
end

local function tintOf(stand: Instance): Color3
	local rarity = stand:GetAttribute("Rarity")
	local colour = if RarityConfig.isRainbow(rarity)
		then RarityConfig.rainbowColor((os.clock() * RAINBOW_SPEED) % 1)
		else RarityConfig.color(rarity)
	-- An empty pedestal reads as the lights going down rather than as a different colour: the tier is
	-- still what the kart IS, and swapping hue for availability would say two things with one signal.
	if stand:GetAttribute("Shelved") ~= true then
		colour = colour:Lerp(Color3.new(0, 0, 0), UNSTOCKED_DIM)
	end
	return colour
end

-- Which stands are on the animated tier, so the turntable's repaint loop doesn't have to ask
-- CollectionService and then every stand's Rarity attribute on every frame. Maintained HERE because
-- tint is what every path -- paint(), the streaming retry, the loop itself -- already goes through.
local rainbow: { [Instance]: boolean? } = {}

local function tint(stand: Instance)
	if litDirty then
		collectLit()
	end
	rainbow[stand] = if RarityConfig.isRainbow(stand:GetAttribute("Rarity")) then true else nil
	local bucket = lit[stand:GetAttribute("StandIndex") :: number]
	if not bucket then
		return
	end
	local colour = tintOf(stand)
	for _, p in bucket.parts do
		p.Color = colour
	end
	for _, l in bucket.lights do
		l.Color = colour
	end
end

-- STAND VFX ------------------------------------------------------------------
-- The authored per-tier rig (Assets.RarityVFX) is PARKED on the pedestal rather than played: these
-- rigs are ambient by construction (emitters ship Enabled=true), so the tier is on show for as long
-- as that kart is on the shelf. Swapping tier means a fresh clone, because RarityVfx only ever
-- disables emitters and a stopped rig can't be lit again without waking ones its author left off.
--
-- Alignment is TOP SURFACE to top surface: a rig's origin is the top of the stand it was drawn
-- around, and the pedestal's Platform disc is that same mesh, so a stand built a little taller than
-- the others (Stand2) still lands at the height the effect was authored at. The offset is measured
-- off the template rather than hardcoded, so re-authoring a rig doesn't leave this behind.
local VFX_NAME = "RarityVfx"

local vfxTier: { [Instance]: string } = {}

local function topOffset(rig: Model): number
	local vfx = rig:FindFirstChild("Vfx")
	if vfx and vfx:IsA("BasePart") then
		return (vfx.Position.Y + vfx.Size.Y / 2) - rig:GetPivot().Position.Y
	end
	local bb, size = rig:GetBoundingBox()
	return (bb.Position.Y + size.Y / 2) - rig:GetPivot().Position.Y
end

local function standVfx(stand: Instance)
	local kartId = stand:GetAttribute("KartId")
	local rarity = stand:GetAttribute("Rarity")
	-- An empty pedestal drops its effect with its lights: availability is one signal, said once.
	local stocked = type(kartId) == "string" and kartId ~= "" and stand:GetAttribute("Shelved") == true
	local want = if stocked and type(rarity) == "string" then rarity else ""
	if vfxTier[stand] == want then
		return
	end
	vfxTier[stand] = want

	local previous = stand:FindFirstChild(VFX_NAME)
	if previous then
		previous:Destroy()
	end
	if want == "" then
		return
	end

	local platform = stand:FindFirstChild("Platform")
	local template = RarityVfx.template(want)
	if not (platform and platform:IsA("BasePart") and template) then
		vfxTier[stand] = nil -- the lobby hasn't streamed in yet; place it on the next paint
		return
	end
	local rig = template:Clone()
	rig.Name = VFX_NAME
	local top = platform.Position.Y + platform.Size.Y / 2
	rig:PivotTo(CFrame.new(platform.Position.X, top - topOffset(rig), platform.Position.Z))
	for _, d in rig:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
		end
	end
	rig.Parent = stand
end

-- GLEAM ----------------------------------------------------------------------
-- A light passing over the signs. UIAnim.gleam rather than shine(): these labels wear the tier ramp
-- and the stock ramp, and those COLOURS are the message, so the highlight is a white streak crossing
-- them rather than the ramps themselves being slid about.
--
-- Every sign on the row catching the light at once reads as a power flicker, so each is delayed
-- against its neighbours and the light appears to travel down the room.
local GLEAM_STAGGER = 0.4

-- The signs hang in the air over the pedestals with nothing holding them up, so they HOVER: a slow
-- rise and fall, each on its own phase. It is the difference between a sign that is placed and one
-- that is floating there, and it also means the row is never completely still between gleams.
local FLOAT_RISE = 0.35 -- studs
local FLOAT_PERIOD = 3.4

local gleaming: { [BillboardGui]: { () -> () } } = {}
-- Weak keys: labels die with the streamed-out lobby, and this must not be what keeps them alive.
local sweeps: { [TextLabel]: () -> () } = setmetatable({}, { __mode = "k" }) :: any

-- World-space, so it is a hover and not a slide across the screen as the player walks around it.
-- Raw TweenService rather than a spr spring (the house rule for UI): this is a BillboardGui property
-- on a world prop, and it has to run on the same engine clock the gleam does.
local function float(gui: BillboardGui, phase: number): () -> ()
	local low = gui.StudsOffsetWorldSpace
	local info = TweenInfo.new(FLOAT_PERIOD / 2, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true)
	local tween = TweenService:Create(gui, info, { StudsOffsetWorldSpace = low + Vector3.new(0, FLOAT_RISE, 0) })
	task.delay(phase, function()
		if tween.PlaybackState ~= Enum.PlaybackState.Cancelled then
			tween:Play()
		end
	end)
	return function()
		tween:Cancel()
		gui.StudsOffsetWorldSpace = low
	end
end

-- Reconciled rather than bound once: the signs are replaced wholesale on every lobby re-entry, and a
-- tween left playing on a departed sign would hold it alive.
local function gleamSigns()
	for gui, stops in gleaming do
		if not gui:IsDescendantOf(Workspace) then
			for _, stop in stops do
				stop()
			end
			gleaming[gui] = nil
		end
	end
	local root = sceneRoot()
	local signs = root and root:FindFirstChild("StockSigns")
	-- Under Reduced Motion gleam() hands back a no-op, and recording that would leave the signs dead
	-- for the session even after the player turns the setting back off.
	if not signs or UIAnim.isReduced() then
		return
	end
	for i, attachment in signs:GetChildren() do
		local gui = attachment:FindFirstChildWhichIsA("BillboardGui")
		if gui and not gleaming[gui] then
			local stops: { () -> () } = { float(gui, (i - 1) * (FLOAT_PERIOD / 4)) }
			-- Gradient art is the selector: it takes in the kart name, the stock line, the board title and
			-- the restock clock, and leaves out the drop shadow behind the title, which is meant to be a
			-- shadow and not a second lit word.
			for _, d in gui:GetDescendants() do
				if d:IsA("TextLabel") and d:FindFirstChildOfClass("UIGradient") then
					local stop, now = UIAnim.gleam(d, { delay = (i - 1) * GLEAM_STAGGER })
					table.insert(stops, stop)
					sweeps[d] = now
				end
			end
			gleaming[gui] = stops
		end
	end
end

-- A restock is the one thing that ever happens to a sign, and text that swaps in place reads as a
-- typo being corrected rather than as new stock arriving -- so a word that CHANGES lands with a kick
-- and the light sweeps over it immediately. `kick` under 1 squashes instead, for a state going away.
-- Weak keys for the same reason as `sweeps`: the labels belong to the streamed lobby.
local shown: { [TextLabel]: string } = setmetatable({}, { __mode = "k" }) :: any

local function setText(label: TextLabel, text: string, kick: number?)
	local was = shown[label]
	if was == text then
		return
	end
	shown[label] = text
	label.Text = text
	-- The first fill is the sign being drawn, not news: without this the whole row pops on join.
	if was == nil then
		return
	end
	UIAnim.punch(label, kick or 1.16)
	local sweep = sweeps[label]
	if sweep then
		sweep()
	end
end

local function paint(stand: Instance)
	local gui = signFor(stand)
	if not gui then
		return
	end
	local title = gui:FindFirstChild("Title")
	local stock = gui:FindFirstChild("Stock")
	local kartId = stand:GetAttribute("KartId")
	local empty = not kartId or kartId == ""
	-- The kart's display name ("Golf Kart", "Truck"), not its id. Resolved from the SAME KartId that
	-- built the model rather than from the KartName the server also stamps: those are two attributes
	-- and two replication beats, so a restock lands the new id and the old name in between them — the
	-- sign naming last cycle's kart over this cycle's. KartName stays the fallback for an id this
	-- client's catalogue doesn't know.
	if title and title:IsA("TextLabel") then
		title.Visible = not empty
		if not empty then
			local desc = KartConfigs.descriptorOf(kartId)
			setText(title, (desc and desc.Name) or stand:GetAttribute("KartName") or kartId)
			-- The tier's rim ramp, the same treatment the garage card and the kill feed use, so a
			-- Legendary reads Legendary wherever it appears. RarityText owns the white-TextColor3 rule
			-- a gradient needs; the Stock label below deliberately keeps its own InStock/OutStock pair,
			-- because that says stock, not tier.
			RarityText.paint(title, stand:GetAttribute("Rarity"))
		end
	end
	if stock and stock:IsA("TextLabel") then
		stock.Visible = not empty
		if not empty then
			-- Word AND gradient both come from the garage: KartStockConfig.readout is the shared
			-- wording, InStock/OutStock are the same authored pair the garage panel switches between.
			local shelved = stand:GetAttribute("Shelved") == true
			setText(stock, KartStockConfig.readout(shelved), if shelved then 1.16 else 0.9)
			StateArt.toggle(stock, shelved, StateArt.IN_STOCK, StateArt.OUT_STOCK)
		end
	end
	tint(stand)
	standVfx(stand)
end

local function bind(stand: Instance)
	if bound[stand] then
		return
	end
	bound[stand] = true
	for _, attr in { "KartId", "KartName", "Rarity", "Shelved", "Left", "ResetsAt" } do
		stand:GetAttributeChangedSignal(attr):Connect(function()
			paint(stand)
		end)
	end
	paint(stand)
end

local function countdownText(secondsLeft: number): string
	if secondsLeft <= 0 then
		return "~ Restocking… ~"
	end
	local minutes = math.floor(secondsLeft / 60)
	local seconds = secondsLeft % 60
	return ("~ Restock in %02d:%02d ~"):format(minutes, seconds)
end

-- Nobody watches four minutes of a five-minute countdown; the end of it is the part that has to be
-- felt, so the clock takes a beat per second there and the turnover itself lands harder.
local URGENT_SECONDS = 10
local lastLeft: number? = nil

-- One clock for the whole room: every stand carries the same ResetsAt, so the sign is driven off
-- whichever stand is currently streamed in rather than a stand of its own.
local function paintClock()
	local root = sceneRoot()
	local signs = root and root:FindFirstChild("StockSigns")
	local attachment = signs and signs:FindFirstChild("Restock")
	local gui = attachment and attachment:FindFirstChildWhichIsA("BillboardGui")
	local label = gui and gui:FindFirstChild("RestockText")
	if not (label and label:IsA("TextLabel")) then
		return
	end
	local resetsAt
	for _, stand in CollectionService:GetTagged(TAG) do
		resetsAt = resetsAt or stand:GetAttribute("ResetsAt")
	end
	local left = if resetsAt then math.max(0, resetsAt - os.time()) else nil
	label.Text = if left then countdownText(left) else ""
	if left and left ~= lastLeft and left <= URGENT_SECONDS then
		UIAnim.punch(label, if left == 0 then 1.3 else 1.1)
		if left == 0 then
			local sweep = sweeps[label]
			if sweep then
				sweep()
			end
		end
	end
	lastLeft = left
end


-- BUILDING THE KART ----------------------------------------------------------
-- Client-side, from the KartId the server stamped. Everyone sees the same kart because everyone is
-- reading the same server-drawn shelf; what nobody pays for is replicating ~130 parts per pedestal
-- for a prop that can't be touched.
--
-- Facing is MEASURED, never assumed. A kart's forward is -Body.RightVector (not its LookVector), and
-- how far that sits from the model's own pivot is a property of how each template was built. Reading
-- it per kart means a template authored differently still lands nose-out instead of backwards --
-- which is exactly what a hardcoded correction got wrong.
local function forwardOffset(model: Model): number
	local body = model:FindFirstChild("Body", true)
	if not (body and body:IsA("BasePart")) then
		return 0
	end
	local local_ = model:GetPivot():VectorToObjectSpace(-body.CFrame.RightVector)
	return math.atan2(-local_.X, -local_.Z)
end

-- A pedestal kart is something to LOOK at. It is never driven, seated, collided with or given an
-- ability, so everything the drivable template carries for those jobs is dead weight on a phone --
-- and across the roster that is ~32 ParticleEmitters and ~16 Trails PER KART, cloned onto every
-- plinth and drawing for as long as the player is in the lobby. What says which kart this is, is the
-- kart; what says which TIER it is, is the RarityVfx rig parked on the stand. Neither needs the
-- exhaust plume of a kart standing still.
local STRIP_CLASSES = {
	"ParticleEmitter", "Trail", "Beam", "Smoke", "Fire", "Sparkles",
	"Highlight", "Sound", "LuaSourceContainer", "ProximityPrompt", "ClickDetector",
	-- Re-jointed as one welded assembly below, so the template's own joints are remade, not kept.
	"JointInstance", "Constraint", "WeldConstraint",
}

-- Runs BEFORE the model is measured and grounded, so the bounding box it rests on is the geometry a
-- player can actually see: the seat and the ability VFX container are invisible parts that otherwise
-- pad it and float the kart above its pedestal.
local function stripToVisual(model: Model, keep: BasePart?)
	for _, d in model:GetDescendants() do
		local drop = false
		for _, class in STRIP_CLASSES do
			if d:IsA(class) then
				drop = true
				break
			end
		end
		-- Attachments are what the stripped emitters and trails hung on; the rest are mount points for
		-- a kart that races (BackMount, NpcMountSit). Nothing visual is left anchored to one.
		drop = drop or d:IsA("Attachment")
		-- Never the root -- some shells are built around an invisible Body (see docs/skins.md).
		drop = drop or (d ~= keep and d:IsA("BasePart") and d.Transparency >= 1)
		if drop then
			d:Destroy()
		end
	end
end

-- What a kart RESTS on, which is the pedestal's own top surface -- not the bottom of SlotCFrame. That
-- slot was captured off each stand's authored placeholder kart and placed by hand, so it agrees with
-- the pedestal on one stand and buries the wheels a fraction on the others. Measuring the plinth means
-- a stand that gets moved or rebuilt still lands its kart on top of itself.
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

-- A pedestal can hold MORE THAN ONE DisplayKart at a time: ours, and the authored Studio placeholder
-- that streaming hands back every time the room reloads around it. So which kart is standing here is
-- answered by walking the children, never by FindFirstChild -- that returns whichever of the two
-- happens to be first, and reading the placeholder as "nothing built yet" is how a phone ends up
-- rebuilding the same kart every second while the prop it was meant to replace stays on show.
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
	-- What is ACTUALLY standing there, asked of the model rather than remembered in a table. The
	-- pedestal is the only honest record: our clone dies with the streamed-out room while the stand and
	-- its KartId survive, and a remembered "already built" would leave an empty plinth under a sign
	-- still naming a kart.
	clone:SetAttribute(BUILT_FOR, kartId)

	-- The one part everything else is welded to, resolved before the strip so it can be spared.
	local root = clone.PrimaryPart or clone:FindFirstChild("Body", true)
	if not (root and root:IsA("BasePart")) then
		root = clone:FindFirstChildWhichIsA("BasePart", true)
	end
	stripToVisual(clone, root)

	-- Ground on the BOUNDING BOX, not the pivot: a kart's pivot sits wherever its Body happened to be
	-- built, so pivoting to the slot buries a tall kart and floats a flat one. Matching bbox bottoms is
	-- what makes every kart in the roster rest on the pedestal the same way.
	local bb, size = clone:GetBoundingBox()
	local pivot = clone:GetPivot()
	local face = math.rad((stand:GetAttribute("FaceYaw") :: number?) or 90)
	local ground = groundY(stand) or (slot.Position.Y - slotSize.Y / 2)
	local rest = CFrame.new(slot.Position.X, ground + size.Y / 2, slot.Position.Z)
		* CFrame.fromOrientation(0, face - forwardOffset(clone), 0)
	-- PivotTo moves the PIVOT, so convert the target (a bbox-centre pose) through the model's own
	-- pivot→bbox offset before handing it over.
	clone:PivotTo(rest * pivot:ToObjectSpace(bb):Inverse())

	-- ONE assembly, not one anchored part per mesh. The turntable then turns the kart by writing a
	-- single root CFrame per frame instead of every part's, which is the whole cost of the spin:
	-- PivotTo on an anchored ~40-part model was the most expensive thing in the render step.
	for _, d in clone:GetDescendants() do
		if d:IsA("BasePart") then
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
			-- Anchored on the root ALONE: welded to it, the rest ride the assembly without being
			-- simulated. Anchoring them too would break the weld back into immovable parts.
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

	-- The authored prop is the Studio placeholder, there so the room reads in Edit.
	clone.Parent = stand
	clearOthers(stand, clone)
	return clone
end

-- TURNTABLE ------------------------------------------------------------------
-- Client-side: the pedestal karts are anchored props the server never touches again, so spinning them
-- here costs nothing on the wire and every player gets a smooth turn regardless of their ping.
--
-- The spin is about the kart's own vertical centre line, NOT its pivot: a kart's pivot sits wherever
-- its Body happened to be built, and turning around that makes the model orbit the pedestal instead
-- of rotating on the spot.
local SPIN_ATTR = "SpinDegreesPerSecond"
local DEFAULT_SPIN = 18

-- `root` is the welded assembly root build() left us (nil for the authored placeholder, which is the
-- server's model and not ours to re-joint) -- with one, a turn is a single CFrame write.
type Turntable = { model: Model, root: BasePart?, rest: CFrame, cx: number, cz: number, rate: number }
local turning: { [Instance]: Turntable } = {}
local angle = 0

-- A pedestal only turns for someone standing at it. Measured from the PLAYER rather than the camera:
-- the turntable is there for whoever walked up to read the sign, and a camera pulled back over the
-- lobby should not restart three of them.
local SPIN_CULL_DISTANCE = 250

-- Which kart is standing on this pedestal right now, or nil for an empty one / the authored Studio
-- placeholder (which carries no BUILT_FOR of ours).
local function standingId(stand: Instance): string?
	local model = ourKart(stand)
	local id = model and model:GetAttribute(BUILT_FOR)
	return if type(id) == "string" then id else nil
end

local function capture(stand: Instance)
	local model = ourKart(stand) or stand:FindFirstChild(KART_NAME)
	if not (model and model:IsA("Model")) then
		turning[stand] = nil
		return
	end
	local bb = model:GetBoundingBox()
	-- Only OUR clone is welded (see build); the placeholder keeps the whole-model path.
	local root = if model:GetAttribute(BUILT_FOR) then model.PrimaryPart else nil
	turning[stand] = {
		model = model,
		root = root,
		rest = if root then root.CFrame else model:GetPivot(),
		cx = bb.Position.X,
		cz = bb.Position.Z,
		rate = (stand:GetAttribute(SPIN_ATTR) :: number?) or DEFAULT_SPIN,
	}
end

-- The plinth is a seven-mesh model that streams in a piece at a time, so the surface measured while
-- the kart was being built can be a half-arrived pedestal -- which lands the kart a fraction inside
-- the finished one. Re-measured on the sweep and nudged in place rather than rebuilt: the model is
-- right, only its height is stale. A no-op the moment the pedestal is all there.
local GROUND_EPSILON = 0.005

local function reground(stand: Instance)
	local t = turning[stand]
	local ground = if t then groundY(stand) else nil
	if not (t and ground) then
		return
	end
	-- The spin is yaw-only, so the model's box stays upright and its bottom is the kart's lowest point
	-- whatever the turntable has done to it since.
	local bb, size = t.model:GetBoundingBox()
	local delta = ground - (bb.Position.Y - size.Y / 2)
	if math.abs(delta) < GROUND_EPSILON then
		return
	end
	local lift = Vector3.new(0, delta, 0)
	t.rest += lift
	if t.root then
		t.root.CFrame += lift
	else
		t.model:PivotTo(t.model:GetPivot() + lift)
	end
end

-- The rainbow repaint walks every fixture on the stand, and the ramp takes seconds to travel: at
-- render rate it wrote each Color three or four times between two colours a player could tell apart.
local TINT_INTERVAL = 1 / 20
local lastTintAt = 0

local function spin(dt: number)
	angle += dt
	local now = os.clock()
	-- Mythic is the one tier that isn't a fixed colour, so its stands re-tint; every other tier is
	-- written once when the shelf changes. Which stands those are is cached by tint() rather than asked
	-- of CollectionService and of every stand's Rarity attribute per frame.
	if now - lastTintAt >= TINT_INTERVAL then
		lastTintAt = now
		for stand in rainbow do
			if stand.Parent then
				tint(stand)
			else
				rainbow[stand] = nil -- streamed out with the lobby
			end
		end
	end

	local character = Players.LocalPlayer.Character
	local rootPart = character and (character.PrimaryPart or character:FindFirstChild("HumanoidRootPart"))
	local eye: Vector3?
	if rootPart then
		eye = rootPart.Position
	else
		-- No character (spectating, still spawning): fall back to where the player is LOOKING from, so
		-- a lobby cutscene that frames the shelf still shows it turning.
		local camera = Workspace.CurrentCamera
		eye = camera and camera.CFrame.Position
	end
	for stand, t in turning do
		if not t.model.Parent then
			turning[stand] = nil
			continue
		end
		if t.rate == 0 then
			continue
		end
		-- Horizontal distance only: the whole room is on one floor, so height says nothing about whether
		-- somebody is standing at this pedestal.
		if eye then
			local dx, dz = t.cx - eye.X, t.cz - eye.Z
			if dx * dx + dz * dz > SPIN_CULL_DISTANCE * SPIN_CULL_DISTANCE then
				continue
			end
		end
		-- angle is shared, so a kart culled while the player was elsewhere is back at the pose it would
		-- have held all along rather than resuming from where it stopped.
		local a = math.rad(t.rate) * angle
		local about = CFrame.new(t.cx, 0, t.cz) * CFrame.Angles(0, a, 0) * CFrame.new(-t.cx, 0, -t.cz)
		if t.root then
			t.root.CFrame = about * t.rest
		else
			t.model:PivotTo(about * t.rest)
		end
	end
end

-- Rebuild only when the KART actually changes: Left ticks down on every sale, and tearing a 130-part
-- model down and back up for a number that didn't change the model is wasted work — and would visibly
-- reset the turntable mid-spin.
--
-- "Changed" is asked of the PEDESTAL, not of a table of what we last decided to build, and that is the
-- whole point. build() returns nil whenever the room hasn't finished streaming (no SlotCFrame yet, no
-- KartTemplates yet) and the sign is painted on a separate path that cannot fail — so a build written
-- off after one attempt is exactly how a plinth ends up wearing last cycle's kart, or nothing at all,
-- under this cycle's name. Every retry is then free and the model can never disagree with the sign.
local function rebuild(stand: Instance)
	local id = stand:GetAttribute("KartId")
	if type(id) ~= "string" or id == "" or standingId(stand) == id then
		return
	end
	if build(stand, id) then
		capture(stand)
	end
end

function KartStandDisplay:Start()
	local watching: { [Instance]: boolean } = setmetatable({}, { __mode = "k" }) :: any

	-- The fixtures stream in and out with the lobby, and a kart swap adds ~130 parts at once. Both just
	-- mark the cache stale — the rebuild happens once, on the next tint, rather than per instance.
	--
	-- Hooked off a STAND rather than looked up when Start runs: on a phone the room streams in long
	-- after boot, so the folder isn't there to connect to yet, and connecting to nothing left the LEDs
	-- wearing whichever half of the room had arrived for the rest of the session.
	local function watchHolders()
		local root = holders()
		if not root or watching[root] then
			return
		end
		watching[root] = true
		local function stale()
			litDirty = true
		end
		root.DescendantAdded:Connect(stale)
		root.DescendantRemoving:Connect(stale)
		litDirty = true
	end

	local function attach(stand: Instance)
		if bound[stand] then
			return
		end
		bind(stand)
		watchHolders()
		stand:GetAttributeChangedSignal("KartId"):Connect(function()
			rebuild(stand)
		end)
		-- The spin rate is read once into the turntable rather than per frame, so a live edit needs a
		-- re-capture to land.
		stand:GetAttributeChangedSignal(SPIN_ATTR):Connect(function()
			capture(stand)
		end)
		-- The placeholder does not only arrive BEFORE we replace it. On a phone the room streams in a
		-- piece at a time and every re-entry hands the server's copy back, landing a second DisplayKart
		-- on a pedestal that was already correct — so the arrival itself is what re-runs the swap,
		-- rather than the plinth wearing the Studio prop until the next sweep gets to it.
		stand.ChildAdded:Connect(function(child)
			if child.Name ~= KART_NAME then
				return
			end
			rebuild(stand)
			local mine = ourKart(stand)
			if mine then
				clearOthers(stand, mine)
			else
				capture(stand)
			end
		end)
		rebuild(stand)
		capture(stand) -- spin the authored placeholder until the first KartId lands
	end
	CollectionService:GetInstanceAddedSignal(TAG):Connect(attach)
	for _, stand in CollectionService:GetTagged(TAG) do
		attach(stand)
	end
	RunService.RenderStepped:Connect(spin)
	-- The lobby usually streams in after this runs, so the first tint has nothing to colour. Re-apply
	-- until the fixtures actually exist rather than leaving them on their authored colours forever.
	task.spawn(function()
		for _ = 1, 20 do
			task.wait(0.5)
			local found = false
			for _, stand in CollectionService:GetTagged(TAG) do
				tint(stand)
				standVfx(stand)
				found = found or lit[stand:GetAttribute("StandIndex") :: number] ~= nil
			end
			if found then
				break
			end
		end
	end)

	-- Off the lifecycle thread: the lobby streams in, and the boot must never wait on world content.
	-- The rebuild sweep rides along because the room is exactly what it is waiting for: KartId lands
	-- once, but the pedestal it needs can stream in (and back out) any number of times after that, and
	-- nothing else re-asks. A no-op the moment every plinth is showing the kart its sign names.
	task.spawn(function()
		while true do
			paintClock()
			gleamSigns()
			for _, stand in CollectionService:GetTagged(TAG) do
				-- THE SIGN RIDES THE SWEEP TOO. paint() resolves its billboard through StockSigns, which
				-- streams in and out like everything else here, and its only other trigger is a KartId
				-- change — one per restock cycle. So a sign that painted while its billboard was still
				-- arriving stayed blank for the rest of the hour, while the kart under it (rebuilt here)
				-- recovered in a second. Idempotent: it writes text and gradients, nothing animated.
				paint(stand)
				rebuild(stand)
				reground(stand)
				local mine = ourKart(stand)
				if mine then
					clearOthers(stand, mine)
				end
			end
			task.wait(1)
		end
	end)
end

return KartStandDisplay
