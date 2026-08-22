--!nonstrict
--@title: KartStandTier
--[[@description:
	Everything on a kart pedestal that says which TIER is standing there: the LED fixtures around it
	and the authored RarityVfx rig parked on it. Private to KartStandDisplay, which owns the wiring.

	Fixtures are found by the `KartStandLed` tag + a `StandIndex` attribute and indexed as they arrive,
	because the room streams in and out all session. An untagged fixture is not part of the display.
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local RarityConfig = require(ReplicatedStorage.Config.RarityConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local RarityVfx = require(Controllers.Shared.RarityVfx)

local KartStandTier = {}

local LED_TAG = "KartStandLed"
local INDEX_ATTR = "StandIndex"
local VFX_NAME = "RarityVfx"

local UNSTOCKED_DIM = 0.72
local RAINBOW_SPEED = 0.15
-- The rainbow repaint writes every fixture on the stand, and the ramp takes seconds to travel: at
-- render rate it wrote each Color three or four times between two colours a player could tell apart.
local TINT_INTERVAL = 1 / 20

type Bucket = { parts: { BasePart }, lights: { Light } }

local lit: { [number]: Bucket } = {}
local ledIndex: { [Instance]: number } = setmetatable({}, { __mode = "k" }) :: any
-- Which stands are on the animated tier, so the repaint loop doesn't ask CollectionService and then
-- every stand's Rarity attribute on every frame.
local rainbow: { [Instance]: boolean? } = {}
local lastTintAt = 0

local function indexOf(inst: Instance): number?
	local idx = inst:GetAttribute(INDEX_ATTR)
	return if type(idx) == "number" then idx else nil
end

local function colourFor(stand: Instance): Color3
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

local function tint(stand: Instance)
	rainbow[stand] = if RarityConfig.isRainbow(stand:GetAttribute("Rarity")) then true else nil
	local bucket = lit[indexOf(stand) or -1]
	if not bucket then
		return
	end
	local colour = colourFor(stand)
	for _, p in bucket.parts do
		p.Color = colour
	end
	for _, l in bucket.lights do
		l.Color = colour
	end
end

-- THE RIG --------------------------------------------------------------------
-- Parked on the pedestal rather than played: the rigs are ambient by construction, so the tier is on
-- show for as long as that kart is on the shelf. A tier swap means a fresh clone, because RarityVfx
-- only ever disables emitters and cannot wake ones its author left off.
--
-- Aligned TOP SURFACE to top surface, measured off the template, so a stand built taller than the
-- others still lands the effect at the height it was authored at.
local vfxTier: { [Instance]: string } = {}

local function topOffset(rig: Model): number
	local vfx = rig:FindFirstChild("Vfx")
	if vfx and vfx:IsA("BasePart") then
		return (vfx.Position.Y + vfx.Size.Y / 2) - rig:GetPivot().Position.Y
	end
	local bb, size = rig:GetBoundingBox()
	return (bb.Position.Y + size.Y / 2) - rig:GetPivot().Position.Y
end

local function rig(stand: Instance)
	local kartId = stand:GetAttribute("KartId")
	local rarity = stand:GetAttribute("Rarity")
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
		vfxTier[stand] = nil -- not streamed in yet; place it on the next sweep
		return
	end
	local clone = template:Clone()
	clone.Name = VFX_NAME
	local top = platform.Position.Y + platform.Size.Y / 2
	clone:PivotTo(CFrame.new(platform.Position.X, top - topOffset(clone), platform.Position.Z))
	for _, d in clone:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
		end
	end
	clone.Parent = stand
end

-- The colour of a fixture that just streamed in is one sweep behind rather than chased here: the
-- caller repaints every stand once a second, which is what the old twenty-try retry loop was for.
local function addLed(inst: Instance)
	local idx = indexOf(inst)
	if not idx then
		warn(`[KartStandTier] {inst:GetFullName()} is tagged {LED_TAG} with no {INDEX_ATTR}`)
		return
	end
	local bucket = lit[idx]
	if not bucket then
		bucket = { parts = {}, lights = {} }
		lit[idx] = bucket
	end
	local list = if inst:IsA("Light") then bucket.lights else bucket.parts
	if not table.find(list, inst) then
		table.insert(list, inst)
		ledIndex[inst] = idx
	end
end

local function dropLed(inst: Instance)
	local bucket = lit[ledIndex[inst] or -1]
	if not bucket then
		return
	end
	ledIndex[inst] = nil
	local i = table.find(bucket.parts, inst)
	if i then
		table.remove(bucket.parts, i)
		return
	end
	i = table.find(bucket.lights, inst)
	if i then
		table.remove(bucket.lights, i)
	end
end

function KartStandTier.paint(stand: Instance)
	tint(stand)
	rig(stand)
end

-- Only the animated tier has anything to do per frame, and only at a rate a player can see.
function KartStandTier.tick(now: number)
	if now - lastTintAt < TINT_INTERVAL then
		return
	end
	lastTintAt = now
	for stand in rainbow do
		if stand.Parent then
			tint(stand)
		else
			rainbow[stand] = nil -- streamed out with the lobby
		end
	end
end

function KartStandTier.start()
	for _, inst in CollectionService:GetTagged(LED_TAG) do
		addLed(inst)
	end
	CollectionService:GetInstanceAddedSignal(LED_TAG):Connect(addLed)
	CollectionService:GetInstanceRemovedSignal(LED_TAG):Connect(dropLed)
end

return KartStandTier
