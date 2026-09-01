--@title: EventBadgeController
--[[@description: The corner badges for running events: an icon, a countdown, and a hover panel.
	Three sources -- the Disco Party, an admin Force event, and each shop stock pin. Up to BADGE_SLOTS
	are on screen at once; past that they page through every ROTATE_SECONDS.
	Read off Workspace attributes the services already write. In SharedUI, so the countdown survives the
	lobby, training and the race alike. ]]

local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Controllers = script:FindFirstAncestor("Controllers")
local Import = require(Controllers:WaitForChild("Shared"):WaitForChild("Import"))
local UI = Import("UI")
local UIAnim = Import("UIAnim")
local Loop = Import("Loop")
local ShadowText = Import("ShadowText")
local InputMode = Import("InputMode")

local Format = require(ReplicatedStorage.Scripts.Format)
local CatalogKinds = require(ReplicatedStorage.Config.CatalogKinds)
local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local Config = require(ReplicatedStorage.Config.DiscoPartyConfig)
local DiscoFever = require(ReplicatedStorage.Scripts.Abilities.DiscoFever)
local AbilityIcon = Import("AbilityIcon")

-- Written by AdminForceLoadout onto Workspace. Spelled out here the way AdminPageForce spells them:
-- the module is server-side, so there is nothing for a client to require.
local FORCE_ENDS_ATTR = "ForceLoadoutEnds"
local FORCE_KART_ATTR = "ForceLoadoutKart"
local FORCE_ABILITY_ATTR = "ForceLoadoutAbility"
local FORCE_QUIET_ATTR = "ForceLoadoutQuiet"
-- AdminActions publishes every live shop pin here as JSON.
local STOCK_LIST_ATTR = "StockPinList"

local BADGE_SLOTS = 3
local ROTATE_SECONDS = 15
local SLOT_GAP = 0.02 -- of viewport width; the NAME under a badge is wider than the badge

local EventBadgeController = {}

type Live = {
	key: string, -- what the badge is showing; its words are rewritten only when this changes
	icon: string?,
	tile: string, -- the word on the badge itself
	title: string,
	blurb: string,
	endsAt: number,
	-- A shop pin has a deadline but no countdown: when the shelf rotates is not what the player is
	-- being told, the item being on it is.
	clock: boolean?,
}

type Slot = {
	root: GuiObject,
	info: GuiObject?,
	countdown: TextLabel?,
	tileTitle: Instance?,
	tileIcon: ImageLabel?,
	timer: GuiObject?,
	infoIcon: ImageLabel?,
	infoTitle: TextLabel?,
	infoBlurb: TextLabel?,
	painted: string?,
}

local template: GuiObject? = nil
local basePosition: UDim2 = UDim2.new()
local slots: { Slot } = {}
-- Where the paging window starts, and when it last moved. Only advances while there are more events
-- than slots.
local page = 0
local pagedAt = 0

local function attrString(name: string): string?
	local value = Workspace:GetAttribute(name)
	return if typeof(value) == "string" and #value > 0 then value else nil
end

local function endsFrom(name: string): number?
	local ends = Workspace:GetAttribute(name)
	return if typeof(ends) == "number" and os.time() < ends then ends else nil
end

local function discoLive(): Live?
	local ends = endsFrom(Config.EndsAttr)
	if not (ends and Workspace:GetAttribute(Config.Attr) ~= nil) then
		return nil
	end
	return {
		key = `disco:{ends}`,
		icon = DiscoFever.Image,
		tile = "Disco!",
		title = Config.Title,
		blurb = Config.Blurb,
		endsAt = ends,
	}
end

local function nameOf(kind: string, id: string): string
	return CatalogKinds.look({ kind = kind, id = id }).name
end

local function kartImage(kartId: string): string?
	local desc = KartConfigs.descriptorOf(kartId)
	return if desc then desc.Image else nil
end

-- The wording is built from the event rather than configured, for the same reason the toast composer's
-- is: a second copy of "everyone gets X" drifts from what the event actually does the first time one of
-- them is edited. The KART leads when there are two halves; it is the one the player is sitting on.
local function forceLive(): Live?
	local ends = endsFrom(FORCE_ENDS_ATTR)
	if not ends or Workspace:GetAttribute(FORCE_QUIET_ATTR) == true then
		return nil
	end
	local kartId, abilityId = attrString(FORCE_KART_ATTR), attrString(FORCE_ABILITY_ATTR)
	local kart = if kartId then nameOf("Karts", kartId) else nil
	local ability = if abilityId then nameOf("Abilities", abilityId) else nil
	local lead = kart or ability
	if not lead then
		return nil
	end

	local both = if kart and ability then `{kart} + {ability}` else lead
	local blurb: string
	if kart and ability then
		blurb = `Everyone drives the {kart} with {ability} while it runs. Your own loadout comes back when it ends.`
	elseif kart then
		blurb = `Everyone drives the {kart} while it runs. Your own kart comes back when it ends.`
	else
		blurb = `Everyone gets {ability} in their last ability slot while it runs.`
	end
	return {
		key = `force:{kartId or ""}:{abilityId or ""}:{ends}`,
		icon = if kartId then kartImage(kartId) else AbilityIcon.image(abilityId),
		tile = lead,
		title = string.upper(`Everyone gets {both}`),
		blurb = blurb,
		endsAt = ends,
	}
end

local function stockLive(): { Live }
	local out: { Live } = {}
	local raw = attrString(STOCK_LIST_ATTR)
	if not raw then
		return out
	end
	local ok, list = pcall(function()
		return HttpService:JSONDecode(raw)
	end)
	if not (ok and type(list) == "table") then
		return out
	end
	for _, row in list do
		local kind = if row.k == "kart" then "Karts" else "Abilities"
		local id, ends = row.i, row.e
		if type(id) == "string" and type(ends) == "number" and os.time() < ends then
			local name = nameOf(kind, id)
			table.insert(out, {
				key = `stock:{id}:{ends}`,
				icon = if row.k == "kart" then kartImage(id) else AbilityIcon.image(id),
				tile = name,
				title = string.upper(`{name} in the stock`),
				blurb = `{name} is in the stock. Buy it while it is there.`,
				endsAt = ends,
				clock = false,
			})
		end
	end
	return out
end

-- Disco first: it is the richer event (a ball, music, a pinned shelf) and the only one with wording of
-- its own. A force event reaches the list only when it is not the disco's own.
local function liveEvents(): { Live }
	local out: { Live } = {}
	local disco = discoLive()
	if disco then
		table.insert(out, disco)
	end
	local force = forceLive()
	if force then
		table.insert(out, force)
	end
	for _, pin in stockLive() do
		table.insert(out, pin)
	end
	return out
end

local function setInfo(slot: Slot, on: boolean)
	if slot.info then
		slot.info.Visible = on
	end
end

local function describe(slot: Slot, live: Live)
	if live.key == slot.painted then
		return
	end
	slot.painted = live.key
	if slot.tileIcon and live.icon then
		slot.tileIcon.Image = live.icon
	end
	if slot.infoIcon and live.icon then
		slot.infoIcon.Image = live.icon
	end
	ShadowText.set(slot.tileTitle, live.tile)
	ShadowText.set(slot.infoTitle, live.title)
	ShadowText.set(slot.infoBlurb, live.blurb)
end

local makeSlot: (root: GuiObject) -> Slot

-- Laid out LEFTWARD from the authored corner, a badge's own width apart. The badge is square (its
-- aspect constraint), so its width in SCALE is its height scaled by the viewport's aspect -- read that
-- way rather than off AbsoluteSize, which a UIScale would move under us.
local function slotPosition(index: number): UDim2
	local view = workspace.CurrentCamera.ViewportSize
	local height = if template then template.Size.Y.Scale else 0
	local step = height * (view.Y / math.max(view.X, 1)) + SLOT_GAP
	return UDim2.new(basePosition.X.Scale - step * (index - 1), basePosition.X.Offset,
		basePosition.Y.Scale, basePosition.Y.Offset)
end

local function ensureSlots(want: number)
	local first = template
	if not first then
		return
	end
	while #slots > want do
		local last = table.remove(slots)
		if last and last.root ~= first then
			last.root:Destroy()
		elseif last then
			last.root.Visible = false
		end
	end
	while #slots < want do
		local index = #slots + 1
		local root = if index == 1 then first else first:Clone()
		if root ~= first then
			root.Name = `EventBadge{index}`
			root.Parent = first.Parent
		end
		root.Position = slotPosition(index)
		local slot = makeSlot(root)
		table.insert(slots, slot)
		UI.own(root, function()
			return #liveEvents() >= index
		end)
	end
end

local function paint()
	if not template then
		return
	end
	local live = liveEvents()
	local shown = math.min(#live, BADGE_SLOTS)
	ensureSlots(math.max(shown, 1))

	-- Paging only exists when there is something to page. Anchored to a clock rather than a counter so
	-- the window moves at the same rate however often paint runs.
	if #live > shown then
		if os.clock() - pagedAt >= ROTATE_SECONDS then
			pagedAt = os.clock()
			page = (page + shown) % #live
		end
	else
		page, pagedAt = 0, os.clock()
	end

	for i, slot in slots do
		local event = if i <= shown then live[((page + i - 1) % #live) + 1] else nil
		if (event ~= nil) ~= slot.root.Visible then
			slot.root.Visible = event ~= nil
			if not event then
				setInfo(slot, false)
				slot.painted = nil -- the next event rewrites the words even if it ends on the same second
			end
		end
		if event then
			describe(slot, event)
			local clock = event.clock ~= false
			if slot.timer then
				slot.timer.Visible = clock
			end
			if clock then
				-- The shop's own clock format, so an event's countdown and the restock countdown read
				-- as the same widget rather than two dialects of the same minute.
				ShadowText.set(slot.countdown, Format.clock(math.max(0, event.endsAt - os.time())))
			end
		end
	end
end

function makeSlot(root: GuiObject): Slot
	local timer = root:FindFirstChild("Timer") :: GuiObject?
	local digits = timer and timer:FindFirstChild("Countdown")
	local tile = root:FindFirstChild("Tile")
	local icon = tile and tile:FindFirstChild("Icon", true)
	local info = root:FindFirstChild("Info") :: GuiObject?
	local slot: Slot = {
		root = root,
		info = info,
		countdown = if digits and digits:IsA("TextLabel") then digits else nil,
		timer = timer,
		tileIcon = if icon and icon:IsA("ImageLabel") then icon else nil,
		-- The FRAME, not the lit label inside it: ShadowText.set writes every text descendant, which is
		-- how the word and its shadow twin stay the same string.
		tileTitle = tile and tile:FindFirstChild("Title"),
		infoIcon = nil,
		infoTitle = nil,
		infoBlurb = nil,
		painted = nil,
	}
	if not slot.countdown then
		warn("[EventBadge] Timer has no Countdown label; the event clock is off")
	end

	if info then
		local title = info:FindFirstChild("Title")
		slot.infoTitle = if title and title:IsA("TextLabel") then title else nil
		local blurb = info:FindFirstChild("Description")
		slot.infoBlurb = if blurb and blurb:IsA("TextLabel") then blurb else nil
		local art = info:FindFirstChild("Icon")
		slot.infoIcon = if art and art:IsA("ImageLabel") then art else nil
		-- Authored "99%" from the Chances slot this panel was cloned out of. An event has no odds.
		local chance = info:FindFirstChild("Chance")
		if chance and chance:IsA("TextLabel") then
			chance.Visible = false
		end
		setInfo(slot, false)
	end

	local hit = tile and tile:FindFirstChild("Button")
	if hit and hit:IsA("GuiButton") then
		UIAnim.bindButton(hit, { target = tile :: GuiObject })
		-- GuiState is the engine's own hit test: MouseEnter/Leave miss the edges of a moving button,
		-- and this one grows under the cursor the moment it is hovered.
		hit:GetPropertyChangedSignal("GuiState"):Connect(function()
			local state = hit.GuiState
			if state == Enum.GuiState.Idle or state == Enum.GuiState.NonInteractable then
				setInfo(slot, false)
			elseif state == Enum.GuiState.Hover then
				setInfo(slot, true)
			end
		end)
		-- A phone has no hover, so there the tap is what opens it -- and closes it again.
		hit.Activated:Connect(function()
			if InputMode.isTouch() then
				setInfo(slot, not (info ~= nil and info.Visible))
			end
		end)
	end
	return slot
end

local function bind(root: GuiObject)
	template = root
	basePosition = root.Position
	slots = {}
	paint()
end

function EventBadgeController:Start()
	-- NO UI.Huds policy: a policy DRIVES Visible, and this controller already does. Two owners on one
	-- Visible is what showed the badge reading 00:00 in an eventless lobby on every context flip.
	--
	-- `UI.own` is the other half, and it is required now the badge sits in SharedUI rather than under
	-- LobbyHUD. It is a top-level frame in a container, so the exclusive pass treats it as a unit and
	-- blanks it for the garage/shop/profile -- then hands it back when the context clears. The claim is
	-- what it asks at restore time, so an event that ended while the shop was open stays down.
	UI.observe("EventBadge", function(root)
		if root:IsA("GuiObject") then
			bind(root)
		end
	end)

	-- Parked between events, which for almost every session is the whole session. The attribute wakes
	-- it so the badge lands with the announcement rather than up to a second after it.
	Loop.every(1, paint, { active = function()
		return template ~= nil and (template.Visible or #liveEvents() > 0)
	end, idle = 2 })
	-- Both arming attributes, so the badge lands with the announcement rather than up to a second after
	-- it. Each service writes its ENDS in the same breath, and a stop clears them together.
	Workspace:GetAttributeChangedSignal(Config.Attr):Connect(paint)
	Workspace:GetAttributeChangedSignal(FORCE_ENDS_ATTR):Connect(paint)
	Workspace:GetAttributeChangedSignal(STOCK_LIST_ATTR):Connect(paint)
	-- The row's spacing is derived from the viewport's aspect, so a resize has to re-place it.
	workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(function()
		for i, slot in slots do
			slot.root.Position = slotPosition(i)
		end
	end)
end

return EventBadgeController
