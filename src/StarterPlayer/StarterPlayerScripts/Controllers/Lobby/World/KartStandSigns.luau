--!nonstrict
--@title: KartStandSigns
--[[@description:
	The billboards over the kart pedestals: each stand's Title + Stock, the shared restock countdown,
	and the hover + gleam that keep the row alive. Private to KartStandDisplay, which owns the wiring.

	Signs are found by the `KartStandSign` tag (+ a `StandIndex` attribute) and `KartRestockSign`, and
	re-indexed as they arrive: a sign is replaced wholesale on every lobby re-entry.
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local KartStockConfig = require(ReplicatedStorage.Config.KartStockConfig)
local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)

local Controllers = script:FindFirstAncestor("Controllers")
local RarityText = require(Controllers.Shared.RarityText)
local StateArt = require(Controllers.Shared.StateArt)
local UIAnim = require(Controllers.Shared.UIAnim)
local MotionTuning = require(Controllers.Shared.MotionTuning)

local KartStandSigns = {}

local SIGN_TAG = "KartStandSign"
local CLOCK_TAG = "KartRestockSign"
local INDEX_ATTR = "StandIndex"

local signOf: { [number]: BillboardGui } = {}
-- Every tagged plate, not the last one to arrive: the ranked sign was a copy of this one and kept the
-- tag, so a single slot handed the countdown to whichever streamed in second -- and that one carries no
-- RestockText, which is a clock that silently stops.
local clockLabels: { [BillboardGui]: TextLabel } = setmetatable({}, { __mode = "k" }) :: any

local function indexOf(inst: Instance): number?
	local idx = inst:GetAttribute(INDEX_ATTR)
	return if type(idx) == "number" then idx else nil
end

-- GLEAM ----------------------------------------------------------------------
-- UIAnim.gleam rather than shine(): these labels wear the tier ramp and the stock ramp, and those
-- COLOURS are the message, so the highlight is a white streak crossing them rather than the ramps
-- themselves being slid about. Staggered by StandIndex, or the whole row catching the light at once
-- reads as a power flicker instead of light travelling down the room.
local GLEAM_STAGGER = 0.4
local FLOAT_RISE = 0.35
local FLOAT_PERIOD = 3.4

local gleaming: { [BillboardGui]: { () -> () } } = {}
-- Weak: labels die with the streamed-out lobby, and this must not be what keeps them alive.
local sweeps: { [TextLabel]: () -> () } = setmetatable({}, { __mode = "k" }) :: any

-- World-space, so it is a hover and not a slide across the screen as the player walks around it. Raw
-- TweenService rather than a spr spring (the house rule for UI): this is a BillboardGui property on a
-- world prop and has to run on the same engine clock the gleam does.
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

local function light(gui: BillboardGui, slot: number)
	if gleaming[gui] then
		return
	end
	local stops: { () -> () } = { float(gui, slot * (FLOAT_PERIOD / 4)) }
	-- Gradient art is the selector: the kart name, the stock line, the board title and the restock
	-- clock, but not the drop shadow behind the title, which is meant to be a shadow and not a second
	-- lit word.
	for _, d in gui:GetDescendants() do
		if d:IsA("TextLabel") and d:FindFirstChildOfClass("UIGradient") then
			local stop, now = UIAnim.gleam(d, { delay = slot * GLEAM_STAGGER })
			table.insert(stops, stop)
			sweeps[d] = now
		end
	end
	gleaming[gui] = stops
end

local function unlight(gui: BillboardGui)
	for _, stop in gleaming[gui] do
		stop()
	end
	gleaming[gui] = nil
end

-- Reconciled rather than bound once: a tween left playing on a departed sign would hold it alive.
-- Re-run every second, so a motion rung walked back down relights the row with nothing else asked.
function KartStandSigns.gleam()
	local stopped = MotionTuning.lobbyStops("stands") or UIAnim.isReduced()
	for gui in gleaming do
		if stopped or not gui:IsDescendantOf(Workspace) then
			unlight(gui)
		end
	end
	if stopped then
		return
	end
	for idx, gui in signOf do
		light(gui, idx - 1)
	end
	for gui in clockLabels do
		light(gui, 0)
	end
end

-- TEXT -----------------------------------------------------------------------
-- A restock is the one thing that ever happens to a sign, and text that swaps in place reads as a typo
-- being corrected rather than as new stock arriving -- so a word that CHANGES lands with a kick and the
-- light sweeps over it immediately. `kick` under 1 squashes instead, for a state going away.
local shown: { [TextLabel]: string } = setmetatable({}, { __mode = "k" }) :: any

local function setText(label: TextLabel, text: string, kick: number?)
	local was = shown[label]
	if was == text then
		return
	end
	shown[label] = text
	label.Text = text
	if was == nil then
		return -- the first fill is the sign being drawn, not news
	end
	UIAnim.punch(label, kick or 1.16)
	local sweep = sweeps[label]
	if sweep then
		sweep()
	end
end

-- What the sign was last painted FROM, so the once-a-second sweep can skip a repaint that would say
-- the same thing -- a tier repaint re-registers the label's scroll rail, which is not free. Keyed on
-- the billboard as well as the values: a sign that streamed in since is a different instance wearing
-- none of it, and that is the case the sweep exists for.
local painted: { [Instance]: { [string]: any } } = setmetatable({}, { __mode = "k" }) :: any

function KartStandSigns.paint(stand: Instance)
	local idx = indexOf(stand)
	local gui = idx and signOf[idx]
	if not gui then
		return
	end
	local kartId = stand:GetAttribute("KartId")
	local rarity = stand:GetAttribute("Rarity")
	local name = stand:GetAttribute("KartName")
	local shelved = stand:GetAttribute("Shelved") == true
	local was = painted[stand]
	if was and was.gui == gui and was.id == kartId and was.rarity == rarity and was.name == name and was.shelved == shelved then
		return
	end
	painted[stand] = { gui = gui, id = kartId, rarity = rarity, name = name, shelved = shelved }

	local title = gui:FindFirstChild("Title")
	local stock = gui:FindFirstChild("Stock")
	local empty = not kartId or kartId == ""
	-- The kart's display name, resolved from the SAME KartId that built the model rather than from the
	-- KartName the server also stamps: those are two attributes and two replication beats, so a restock
	-- lands the new id and the old name in between them. KartName stays the fallback for an id this
	-- client's catalogue doesn't know.
	if title and title:IsA("TextLabel") then
		title.Visible = not empty
		if not empty then
			local desc = KartConfigs.descriptorOf(kartId)
			setText(title, (desc and desc.Name) or name or kartId)
			RarityText.paint(title, rarity)
		end
	end
	if stock and stock:IsA("TextLabel") then
		stock.Visible = not empty
		if not empty then
			setText(stock, KartStockConfig.readout(shelved), if shelved then 1.16 else 0.9)
			StateArt.toggle(stock, shelved, StateArt.IN_STOCK, StateArt.OUT_STOCK)
		end
	end
end

-- CLOCK ----------------------------------------------------------------------
-- Nobody watches four minutes of a five-minute countdown; the end of it is the part that has to be
-- felt, so the clock takes a beat per second there.
local URGENT_SECONDS = 10
local lastLeft: number? = nil

local function countdownText(secondsLeft: number): string
	if secondsLeft <= 0 then
		return "~ Restocking… ~"
	end
	return ("~ Restock in %02d:%02d ~"):format(math.floor(secondsLeft / 60), secondsLeft % 60)
end

-- One clock for the whole room: every stand carries the same ResetsAt, so `resetsAt` is whichever
-- stand is currently streamed in rather than a stand of its own.
function KartStandSigns.clock(resetsAt: number?)
	local left = if resetsAt then math.max(0, resetsAt - os.time()) else nil
	if left == lastLeft then
		return
	end
	lastLeft = left
	local text = if left then countdownText(left) else ""
	for _, label in clockLabels do
		label.Text = text
		if left and left <= URGENT_SECONDS then
			UIAnim.punch(label, if left == 0 then 1.3 else 1.1)
			if left == 0 then
				local sweep = sweeps[label]
				if sweep then
					sweep()
				end
			end
		end
	end
end

function KartStandSigns.start()
	local function addSign(gui: Instance)
		local idx = indexOf(gui)
		if idx and gui:IsA("BillboardGui") then
			signOf[idx] = gui :: BillboardGui
		else
			warn(`[KartStandSigns] {gui:GetFullName()} is tagged {SIGN_TAG} with no {INDEX_ATTR}`)
		end
	end
	for _, gui in CollectionService:GetTagged(SIGN_TAG) do
		addSign(gui)
	end
	CollectionService:GetInstanceAddedSignal(SIGN_TAG):Connect(addSign)
	CollectionService:GetInstanceRemovedSignal(SIGN_TAG):Connect(function(gui)
		local idx = indexOf(gui)
		if idx and signOf[idx] == gui then
			signOf[idx] = nil
		end
	end)

	-- The label is what makes a plate a clock, so a sign wearing the tag by inheritance (a copy of this
	-- art with different text in it) is named rather than silently taking the countdown.
	local function addClock(gui: Instance)
		if not gui:IsA("BillboardGui") then
			return
		end
		local label = gui:FindFirstChild("RestockText")
		if not (label and label:IsA("TextLabel")) then
			warn(`[KartStandSigns] {gui:GetFullName()} is tagged {CLOCK_TAG} with no RestockText label`)
			return
		end
		clockLabels[gui :: BillboardGui] = label :: TextLabel
		lastLeft = nil
	end
	for _, gui in CollectionService:GetTagged(CLOCK_TAG) do
		addClock(gui)
	end
	CollectionService:GetInstanceAddedSignal(CLOCK_TAG):Connect(addClock)
	CollectionService:GetInstanceRemovedSignal(CLOCK_TAG):Connect(function(gui)
		if gui:IsA("BillboardGui") then
			clockLabels[gui :: BillboardGui] = nil
		end
	end)
end

return KartStandSigns
