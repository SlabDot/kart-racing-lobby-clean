--!strict
--@title: AbilityShopDisplay
--[[@description:
	Paints the two displays on the lobby AbilityShop stand.

	  * The panels (AbilityPanelDisplay): the ability the server put on them -- a fixed podium
	    headliner (Top = 1/2/3) or a rotating offer -- as AbilityId / Rarity / Stock / PriceRobux
	    attributes. This repaints when they change, and the whole panel is a button: pressing one opens
	    the Robux prompt for that ability. Owned, or no product behind it, and it deep-links into the
	    garage's ability rail instead. The price shown is the storefront's (what will actually be
	    charged) rather than the attribute's.
	  * The loadout panels (ThreeAbillitiesDisplay): the LOCAL player's last RACED loadout, on parts
	    carrying a LoadoutSlot attribute -- either the authored three-card AbilityBar or the older
	    one-part-per-slot Holder. Client-side because it is per-player: every client repaints the same
	    world gui and sees only its own answer. Races only, never training (AbilityService writes
	    LastMatchAbilities at GO, and nothing in the training area calls it); a profile that has never
	    raced still carries the starter three, which is what a new player sees.
	  * The floor ring (GroupRing): always lit, brightens while the local player stands in it, and is
	    what opens the stock shelf -- stepping in opens the StockShop panel, stepping out closes it.

	The shop guis sit on a DisplaySurface part rather than the mesh: those screens are angled (~40 deg),
	so a canvas on the bounding-box face never lines up.

	STREAMING. Every part here arrives long after the client boots and is REPLACED by a new instance
	each time it leaves and re-enters range, so nothing may be resolved once at startup: the stand is
	followed by DescendantAdded and each arrival painted as it lands. Data/storefront subscriptions are
	made once for the whole stand rather than per part, so a player who walks the lobby all session
	does not stack up a listener per streaming cycle.

	Client-only. Nothing found (match place) = nothing to bind.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Controllers = script:FindFirstAncestor("Controllers")
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local AbilityStandConfig = require(ReplicatedStorage.Config.AbilityStandConfig)
local AbilityShopConfig = require(ReplicatedStorage.Config.AbilityShopConfig)
local StockShopConfig = require(ReplicatedStorage.Config.StockShopConfig)
local RarityConfig = require(ReplicatedStorage.Config.RarityConfig)
local DataController = require(Controllers.DataController)
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local KartShowcaseController =
	require(Controllers:WaitForChild("Lobby"):WaitForChild("Garage"):WaitForChild("KartShowcaseController"))
local Keybinds = require(Controllers:WaitForChild("Shared"):WaitForChild("Keybinds"))
local PadHint = require(Controllers:WaitForChild("Shared"):WaitForChild("PadHint"))
local Money = require(Controllers:WaitForChild("Shared"):WaitForChild("Money"))
local InputMode = require(Controllers:WaitForChild("Shared"):WaitForChild("InputMode"))
local KeybindConfig = require(game:GetService("ReplicatedStorage").Config.KeybindConfig)
local MenuManager = require(Controllers:WaitForChild("Shared"):WaitForChild("MenuManager"))
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local UiSound = require(Controllers:WaitForChild("Shared"):WaitForChild("UiSound"))
local WorldPanelInput = require(Controllers:WaitForChild("Shared"):WaitForChild("WorldPanelInput"))
local AbilityIcon = require(Controllers:WaitForChild("Shared"):WaitForChild("AbilityIcon"))
local AbilityCard = require(Controllers:WaitForChild("Shared"):WaitForChild("AbilityCard"))
local Telemetry = require(Controllers:WaitForChild("Shared"):WaitForChild("Telemetry"))
local GarageData = require(Controllers:WaitForChild("Lobby"):WaitForChild("Garage"):WaitForChild("GarageData"))

local PANEL_NAME = "AbilityPanelDisplay"
-- How long a panel gets to finish streaming before an unbound one is reported. Comfortably past a slow
-- join; short enough that a genuinely broken stand is still named while someone is looking.
local BIND_REPORT_AFTER = 30
local SHOP_NAME = "AbilityShop"
local RING_NAME = "GroupRing"
local SLOT_ATTR = "LoadoutSlot"
-- The countdown label inside the stand's billboard. Adopted BY THE LABEL'S NAME, not by walking down
-- to it: it hangs off an attachment on a part whose name is a typo ("TImer"), and the sign is the one
-- thing in the room that should still work after somebody fixes that.
local CLOCK_LABEL = "RestockText"

local SHOP_MENU = "StockShop" -- the panel StockShopController registers with MenuManager

local RING_GLOW_GAIN = 1.8 -- beam brightness multiplier at full glow
local RING_GLOW_WHITEN = 0.5 -- how far the neon colour lerps to white at full glow
local RING_GLOW_HEIGHT = 12 -- studs above/below the ring that still count as standing in it
local RING_GLOW_RATE = 6 -- exponential approach per second, so entering fades rather than snaps

local AbilityShopDisplay = {}

type Slots = {
	title: TextLabel?,
	icon: ImageLabel?,
	amount: TextLabel?,
	stock: TextLabel?,
	robux: ImageLabel?,
	shine: ImageLabel?,
	buy: TextButton?, -- a transparent hit area over the whole panel, added below
	holder: GuiObject?, -- the art the press target sits over; this is what actually moves on hover
	canvas: BasePart, -- the part the gui is raycast against; owns whether the panel takes input at all
}

local function tintShine(shine: ImageLabel?, rarity: string?)
	if not shine then
		return
	end
	shine.ImageColor3 = RarityConfig.color(rarity)
	shine.Visible = true
end

local function slotsOf(panel: BasePart): Slots?
	local surface = panel:FindFirstChild("DisplaySurface")
	local gui = (surface or panel):FindFirstChild("AbilityDisplay")
	local holder = gui and gui:FindFirstChild("Holder")
	if not holder then
		return nil
	end
	-- A SurfaceGui takes input through a RAYCAST at its part, so a part with CanQuery off swallows every
	-- press aimed at the gui on it -- the buttons look and light up fine and simply never fire. The art
	-- ships these panels non-queryable (they are decoration until something binds them), so the binder
	-- turns it back on. Local-only, and re-applied on every streaming cycle because the part is new.
	local canvas = if surface and surface:IsA("BasePart") then surface :: BasePart else panel
	canvas.CanQuery = true
	-- Two authored layouts are in the wild: "Price" as a plain TextLabel, or as a row holding an
	-- "Amount" label next to a "RobuxIcon". Accept either so re-authoring the gui in Studio doesn't
	-- silently stop the price from painting.
	local price = holder:FindFirstChild("Price")
	local amount = if price and price:IsA("TextLabel")
		then price
		else price and price:FindFirstChild("Amount")
	-- The whole panel is the button; the authored design has no press target of its own, and a
	-- transparent overlay keeps the art untouched. Above everything so a label can't eat the press.
	local buy = holder:FindFirstChild("BuyHit") :: TextButton?
	if not buy then
		local hit = Instance.new("TextButton")
		hit.Name = "BuyHit"
		hit.Size = UDim2.fromScale(1, 1)
		hit.BackgroundTransparency = 1
		hit.Text = ""
		hit.ZIndex = 50
		hit.Visible = false
		hit.Parent = holder
		buy = hit
	end
	return {
		title = holder:FindFirstChild("Title") :: TextLabel?,
		icon = holder:FindFirstChild("Icon") :: ImageLabel?,
		amount = amount :: TextLabel?,
		stock = holder:FindFirstChild("Stock") :: TextLabel?,
		robux = price and price:FindFirstChild("RobuxIcon") :: ImageLabel?,
		shine = holder:FindFirstChild("Shine") :: ImageLabel?,
		buy = buy,
		holder = holder :: GuiObject,
		canvas = canvas,
	}
end

local function paint(panel: BasePart, slots: Slots)
	local abilityId = panel:GetAttribute("AbilityId")
	if typeof(abilityId) ~= "string" then
		return
	end
	local ability = AbilityConfigs.get(abilityId)
	if slots.title then
		slots.title.Text = string.upper(if ability then ability.Name else abilityId)
	end
	if slots.icon then
		-- Blank rather than stale: an ability with no art should not wear the last one's.
		slots.icon.Image = (ability and (ability :: any).Image) or ""
	end
	-- Storefront only, never the PriceRobux attribute behind it: that number is PriceConfig's guess at
	-- the DASHBOARD price, and under regional pricing the player is charged their region's instead. A
	-- blank panel until the storefront lands beats one advertising a price nothing will honour.
	local price = Monetization.robuxFor("Abilities", abilityId)
	if slots.amount then
		local has = typeof(price) == "number"
		-- The inline Robux glyph rather than a bare number, so the price reads as a PRICE from across
		-- the lobby instead of as a quantity of something.
		slots.amount.Text = if has then Money.robux(price :: number) else ""
		-- The authored RobuxIcon becomes a duplicate symbol once the glyph is in the text, so it stands
		-- down. Kept in the design (just hidden) — dropping back to the icon is one line if the glyph
		-- ever renders wrong on a platform.
		if slots.robux then
			slots.robux.Visible = false
		end
	end
	if slots.buy then
		-- Always pressable: the presses that can't charge go to the garage instead, and an ability you
		-- already own is still worth walking up to (skins, equipping).
		slots.buy.Visible = true
		slots.buy.Active = true
	end
	local rarity = panel:GetAttribute("Rarity")
	tintShine(slots.shine, if typeof(rarity) == "string" then rarity else nil)
	if slots.stock then
		-- Optional label: only drawn if the stand is configured to show counts.
		local left = panel:GetAttribute("Stock")
		local show = AbilityStandConfig.Stock.Enabled
			and AbilityStandConfig.Show.Stock
			and typeof(left) == "number"
			and (left :: number) >= 0 -- podium headliners write -1: permanent, so no "N LEFT" line
		slots.stock.Visible = show
		if show then
			slots.stock.Text = string.format("%d LEFT", left :: number)
		end
	end
end

-- The parts currently streamed in. Repainting walks these rather than each part owning a data
-- subscription, so a streaming cycle costs a table entry instead of a permanent listener.
-- Weak keyed for the same reason the shine cache below is: the stand streams out and back in all
-- session, and DescendantRemoving clearing these is the path that must not be the only one.
local livePanels: { [BasePart]: Slots } = setmetatable({}, { __mode = "k" }) :: any
local liveSlots: { [BasePart]: number } = setmetatable({}, { __mode = "k" }) :: any

-- The sheen's resting transparency, read off the art the first time a panel binds. Hover flares
-- BELOW it rather than lifting a dimmed node up to it, so the shine reads at full authored strength
-- from across the lobby and pointing at one is a bonus on top.
local SHINE_HOVER_GAIN = 0.35
local SHINE_FLARE = TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
-- Weak keys: a panel that streams out takes its Shine with it, and nothing here should hold the
-- dead instance alive for the rest of the session.
local shineRest: { [ImageLabel]: number } = setmetatable({}, { __mode = "k" }) :: any

local function flareShine(shine: ImageLabel?, on: boolean)
	if not shine then
		return
	end
	local rest = shineRest[shine]
	if not rest then
		rest = shine.ImageTransparency
		shineRest[shine] = rest
	end
	UIAnim.tween(shine, SHINE_FLARE, {
		ImageTransparency = if on then math.max(0, rest - SHINE_HOVER_GAIN) else rest,
	})
end

-- Input can stop without a MouseLeave (a menu opening drops the whole surface's CanQuery), which
-- would leave whichever panel was hovered stuck at its hover scale. Put every live panel back.
local function releasePanelHovers()
	for _, slots in livePanels do
		if slots.holder then
			UIAnim.scaleTo(slots.holder :: GuiObject, 1)
		end
		flareShine(slots.shine, false)
	end
end

local function bind(panel: BasePart)
	local slots = slotsOf(panel)
	if not slots then
		-- NOT a fault, and not warned here: the panel's PART streams in before the gui inside it, so on
		-- most joins the first look is simply early. `consider` re-offers the panel when any piece of
		-- its gui lands; the sweep at the end of Start is what reports one that never arrived.
		return
	end
	livePanels[panel] = slots
	-- Ownership of the canvas's CanQuery passes here: a wall panel that still lights up and deep-links
	-- from behind an open garage reads as a bug, so the stand goes inert while a lobby menu is up.
	WorldPanelInput.register(slots.canvas, releasePanelHovers)
	local function repaint()
		paint(panel, slots)
	end
	-- Per-instance signals only: these die with the part when it streams out.
	for _, attr in { "AbilityId", "PriceRobux", "Rarity", "Stock" } do
		panel:GetAttributeChangedSignal(attr):Connect(repaint)
	end
	if slots.buy then
		-- The hit area is a transparent overlay, so the motion goes on the ART under it (opts.target) --
		-- scaling the overlay would animate nothing. The Shine is deliberately NOT passed as a bindButton
		-- light: those rest DIMMER than authored, and the tier sheen has to read from across the lobby.
		-- It flares past authored on hover instead (flareShine), on top of the scale.
		UIAnim.bindButton(slots.buy, {
			target = slots.holder,
			hover = 1.06,
		})
		slots.buy.MouseEnter:Connect(function()
			if not WorldPanelInput.blocked() then
				flareShine(slots.shine, true)
			end
		end)
		slots.buy.MouseLeave:Connect(function()
			flareShine(slots.shine, false)
		end)
		slots.buy.Activated:Connect(function()
			if WorldPanelInput.blocked() then
				return -- a press already in flight when a menu opened
			end
			local abilityId = panel:GetAttribute("AbilityId")
			if typeof(abilityId) ~= "string" then
				return
			end
			UiSound.play(UiSound.TICK, 0.3, 1.35)
			-- The panel IS the offer -- it carries the price, so pressing it buys. Only the two cases with
			-- nothing to charge for fall through to the garage rail: already owned (skins and equipping live
			-- there), or no product behind it, where a prompt would open on nothing.
			if GarageData.owns("Abilities", abilityId) or not Monetization.robuxFor("Abilities", abilityId) then
				KartShowcaseController.OpenTo("abilities", abilityId)
				return
			end
			Telemetry.step("Purchase", "ItemViewed", { itemId = abilityId })
			Monetization:PromptCatalog("Abilities", abilityId)
		end)
	end
	repaint()
end

local function repaintPanels()
	for panel, slots in livePanels do
		paint(panel, slots)
	end
end

-- THE COUNTER SLOTS: free-standing parts carrying a LoadoutSlot attribute, so they can be positioned
-- independently in Studio. Found by that attribute rather than by name or parent, so moving or
-- renaming one doesn't unbind it.
--
-- What they show is the loadout the player last RACED with (LastMatchAbilities), not what is equipped
-- right now: the stand is a record of the last round, and a profile that has never raced carries the
-- starter three, so "hasn't played yet" needs no special case here.
local function lastRaced(): { any }
	local loadout = DataController:Get("LastMatchAbilities")
	return if type(loadout) == "table" then loadout else {}
end

-- The shine tweens hold their gradients alive, so a repaint has to stop the previous dressing first --
-- and so does a part streaming out, or a lap of the lobby leaves a looping tween per streaming cycle.
local barShines: { [GuiObject]: () -> () } = {}

local function releaseBarShines(root: Instance)
	for card, stop in barShines do
		if card:IsDescendantOf(root) or card == root then
			stop()
			barShines[card] = nil
		end
	end
end

-- One part, the whole row: the authored AbilityBar ships the same card art the in-race bar does, so
-- the cards are painted through the shared AbilityCard/AbilityIcon pair rather than re-resolving icon
-- and tier here.
-- The slot's key badge, in whatever the player can actually press. On a pad that is the engine's own
-- button artwork rather than a letter: Keybinds.slotLabel answers for the KEYBOARD, so these panels
-- read "Q / E / R" to someone holding a controller — and slotLabel's gamepad names are Xbox-lettered
-- anyway, so "X" on a DualSense would name Cross while the bind is actually Square.
--
-- `chip` is what the glyph is drawn into, `label` the text it replaces. On the older one-part layout
-- they are the same node, which is fine: the glyph simply centres on the label it blanked.
-- Declared above both callers — a function defined below them would be captured as a nil global.
local function setSlotKey(chip: GuiObject, label: TextLabel, slot: number)
	local pad = Keybinds.get(KeybindConfig.abilityAction(slot), "gamepad")[1]
	local showing = PadHint.setKeyGlyph(chip, pad :: any)
	label.Text = if showing then "" else Keybinds.slotLabel(slot)
end

local function paintLoadoutBar(bar: GuiObject)
	local loadout = lastRaced()
	print(string.format("[AbilityShopDisplay] painting loadout bar: [%s] (ready=%s)",
		table.concat(loadout :: any, ", "), tostring(DataController:Get("LastMatchAbilities") ~= nil)))
	-- All three cards share the name "Ability", so slot order is the UIListLayout's, not GetChildren's:
	-- the leftmost card has to be the one the leftmost key fires.
	local cards: { GuiObject } = {}
	for _, card in bar:GetChildren() do
		if card:IsA("GuiObject") and card.Name == "Ability" then
			table.insert(cards, card)
		end
	end
	table.sort(cards, function(a, b)
		return a.LayoutOrder < b.LayoutOrder
	end)
	for index, card in cards do
		local abilityId = loadout[index]
		if type(abilityId) ~= "string" then
			abilityId = nil
		end
		-- The in-race card ships a cooldown sheet, Visible in the design so it can be authored; nothing
		-- here ever counts down, so a copy of that art would sit on the wall reading "30s" forever.
		local cooldown = card:FindFirstChild("Cooldown")
		if cooldown and cooldown:IsA("GuiObject") then
			cooldown.Visible = false
		end
		local label = card:FindFirstChild("Ability") :: TextLabel?
		if label then
			label.Text = AbilityIcon.name(abilityId) or "—"
		end
		local icon = card:FindFirstChild("AbilityIcon", true) :: ImageLabel?
		if icon then
			local image = if abilityId then AbilityIcon.image(abilityId) else nil
			icon.Image = if type(image) == "string" then image else ""
			-- Some abilities are emoji-only: hide the placeholder rather than show a broken square.
			icon.ImageTransparency = if icon.Image == "" then 1 else 0
		end
		-- The live binding, not the authored glyph: slot keys are Q/E/R by default and a player can
		-- rebind them, so the authored "SHIFT" would start wrong and drift further.
		local keybind = card:FindFirstChild("Keybind")
		local keyLabel = keybind and keybind:FindFirstChildWhichIsA("TextLabel", true)
		if keyLabel then
			setSlotKey(keybind :: GuiObject, keyLabel, index)
		end
		local stop = barShines[card :: GuiObject]
		if stop then
			stop()
		end
		barShines[card :: GuiObject] =
			AbilityCard.dress(card :: GuiObject, AbilityIcon.rarity(abilityId))
	end
end

local function paintLoadoutSlot(part: BasePart, slot: number)
	local gui = part:FindFirstChild("LoadoutDisplay")
	if not gui then
		return
	end
	local bar = gui:FindFirstChild("AbilityBar")
	if bar and bar:IsA("GuiObject") then
		return paintLoadoutBar(bar)
	end
	-- The older authored layout: one part per slot, one ability each.
	local holder = gui:FindFirstChild("Holder")
	if not holder then
		return
	end
	local key = holder:FindFirstChild("Key") :: TextLabel?
	local icon = holder:FindFirstChild("Icon") :: ImageLabel?
	local name = holder:FindFirstChild("AbilityName") :: TextLabel?
	local shine = holder:FindFirstChild("Shine") :: ImageLabel?

	local abilityId = lastRaced()[slot]
	local ability = if type(abilityId) == "string" then AbilityConfigs.get(abilityId) else nil
	if key then
		setSlotKey(key, key, slot)
	end
	if icon then
		icon.Image = (ability and (ability :: any).Image) or ""
	end
	if name then
		name.Text = if ability then string.upper(ability.Name) else "-"
	end
	tintShine(shine, if ability then AbilityShopConfig.rarityOf(abilityId :: string) else nil)
end

local function bindLoadoutSlot(part: BasePart, slot: number)
	local gui = part:FindFirstChild("LoadoutDisplay")
	if not (gui and (gui:FindFirstChild("AbilityBar") or gui:FindFirstChild("Holder"))) then
		warn(string.format("[AbilityShopDisplay] %s has no LoadoutDisplay gui", part:GetFullName()))
		return
	end
	liveSlots[part] = slot
	paintLoadoutSlot(part, slot)
end

local function repaintSlots()
	for part, slot in liveSlots do
		paintLoadoutSlot(part, slot)
	end
end

-- THE FLOOR RING: lit at all times, brighter while you are stood inside it, so the shop reads as a
-- place you are in rather than a prop you walk past. Purely local -- another player in the ring must
-- not light up yours.
-- Returns a release: the glow writes to authored properties, so handing the ring back means restoring
-- them. Without it a part let go mid-glow keeps a brightened colour as its "authored" value, and the
-- next bind captures that as its baseline and brightens again from there.
local function bindRing(ring: BasePart): () -> ()
	local baseColor = ring.Color
	local beams: { { beam: Beam, brightness: number } } = {}
	for _, inst in ring:GetDescendants() do
		if inst:IsA("Beam") then
			table.insert(beams, { beam = inst, brightness = inst.Brightness })
		end
	end
	local radius = tonumber(ring:GetAttribute("GlowRadius")) or math.max(ring.Size.X, ring.Size.Z) / 2
	local player = Players.LocalPlayer
	local glow, applied = 0, -1
	local wasInside = false

	local connection = RunService.Heartbeat:Connect(function(dt)
		local root = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
		local inside = false
		if root and root:IsA("BasePart") then
			local delta = root.Position - ring.Position
			inside = math.abs(delta.Y) <= RING_GLOW_HEIGHT
				and Vector2.new(delta.X, delta.Z).Magnitude <= radius
		end
		-- The shelf opens on the crisp crossing, not the eased glow, so the panel can't flicker with it.
		-- Only the leaving edge closes it: pressing X while still stood in the ring must stay closed
		-- rather than be reopened on the next frame.
		if inside ~= wasInside then
			wasInside = inside
			if inside then
				MenuManager.open(SHOP_MENU)
			elseif MenuManager.isOpen(SHOP_MENU) then
				MenuManager.close(SHOP_MENU)
			end
		end

		local target = if inside then 1 else 0
		glow += (target - glow) * math.min(1, dt * RING_GLOW_RATE)
		if math.abs(glow - target) < 0.01 then
			glow = target
		end
		if math.abs(glow - applied) < 0.005 then
			return
		end
		applied = glow
		ring.Color = baseColor:Lerp(Color3.new(1, 1, 1), RING_GLOW_WHITEN * glow)
		for _, entry in beams do
			entry.beam.Brightness = entry.brightness * (1 + (RING_GLOW_GAIN - 1) * glow)
		end
	end)

	return function()
		connection:Disconnect()
		ring.Color = baseColor
		for _, entry in beams do
			entry.beam.Brightness = entry.brightness
		end
	end
end

-- Only one ring can be live at a time, and it comes back as a new instance after every streaming
-- cycle, so the previous glow loop is dropped rather than left driving a part that no longer exists.
local releaseRing: (() -> ())? = nil
local boundRing: BasePart? = nil

-- RESTOCK CLOCK --------------------------------------------------------------
-- What the stand's billboard counts down to: the shelf the GroupRing opens, not the panels behind it
-- (those are fixed podium headliners and never rotate).
--
-- Read straight off the CLOCK, with no remote and no attribute to wait on. StockShopService decides
-- the shelf the same way -- StockShopConfig.cycleAt is a pure function of the instant -- so the sign
-- and the shelf cannot disagree, and it is already right the first time a player walks past instead of
-- blank until they have opened the panel once.
--
-- Held STRONGLY, and re-found the moment it goes away. A weak-keyed cache is wrong here even though
-- the label belongs to the streamed lobby: nothing else in Lua references it, and Roblox is free to
-- collect the wrapper while the instance is still happily parented in the world — which leaves the
-- clock ticking over an empty table and the sign frozen on whatever it last said.
local clockLabel: TextLabel? = nil

local function findClockLabel(): TextLabel?
	local held = clockLabel
	if held and held.Parent then
		return held
	end
	clockLabel = nil
	-- Only reached after streaming took the sign away; `consider` hands the new one over directly, so
	-- this walk is the fallback rather than the every-second path.
	local shop = Workspace:FindFirstChild(SHOP_NAME, true)
	for _, inst in if shop then shop:GetDescendants() else {} do
		if inst:IsA("TextLabel") and inst.Name == CLOCK_LABEL then
			clockLabel = inst
			break
		end
	end
	return clockLabel
end

-- Nobody watches nine minutes of a ten-minute countdown; the end is the part that has to be felt.
local URGENT_SECONDS = 10
local lastLeft: number? = nil

local function paintClock()
	local label = findClockLabel()
	if not label then
		return
	end
	local now = os.time()
	local _, endsAt = StockShopConfig.cycleAt(now)
	local left = math.max(0, endsAt - now)
	-- The roll is instant (both sides derive it), so this only shows if a client's clock has run past
	-- the boundary the server is still on.
	label.Text = if left <= 0
		then "~ Restocking… ~"
		else ("~ Restock in %02d:%02d ~"):format(math.floor(left / 60), left % 60)
	if left ~= lastLeft and left <= URGENT_SECONDS then
		UIAnim.punch(label, 1.1)
	end
	lastLeft = left
end

local function adoptRing(ring: BasePart)
	if ring == boundRing then
		return
	end
	if releaseRing then
		releaseRing()
	end
	boundRing = ring
	releaseRing = bindRing(ring)
end

local function consider(inst: Instance)
	if inst:IsA("TextLabel") and inst.Name == CLOCK_LABEL then
		clockLabel = inst
		paintClock()
		return
	end
	if not inst:IsA("BasePart") then
		-- THE GUI ARRIVING IS ALSO A BINDING EVENT. A panel's part replicates before the SurfaceGui and
		-- Holder inside it, so the bind that fired on the part found nothing to paint — and with only
		-- BaseParts considered here, the pieces landing afterwards went unnoticed and the panel stayed
		-- blank for the whole session. Re-offer the panel any descendant of it belongs to.
		local owner = inst:FindFirstAncestor(PANEL_NAME)
		if owner and owner:IsA("BasePart") and not livePanels[owner] then
			bind(owner :: BasePart)
		end
		return
	end
	if inst.Name == PANEL_NAME then
		if not livePanels[inst] then
			bind(inst)
		end
	elseif inst.Name == RING_NAME then
		adoptRing(inst)
	else
		local slot = inst:GetAttribute(SLOT_ATTR)
		if typeof(slot) == "number" and not liveSlots[inst] then
			bindLoadoutSlot(inst, slot :: number)
		end
	end
end

function AbilityShopDisplay:Init() end

function AbilityShopDisplay:Start()
	-- Off the lifecycle thread: the lobby streams in, and the boot must never wait on world content
	-- that may not exist in this place at all.
	task.spawn(function()
		-- The stand's container replicates whole, but its parts do not: they arrive when the player
		-- walks over, which is why the sweep this replaces found an empty folder and bound nothing.
		local shop = Workspace:FindFirstChild(SHOP_NAME, true)
		local deadline = os.clock() + 20
		while not shop and os.clock() < deadline do
			task.wait(0.5)
			shop = Workspace:FindFirstChild(SHOP_NAME, true)
		end
		if not shop then
			return
		end
		for _, inst in shop:GetDescendants() do
			consider(inst)
		end

		-- ITS OWN THREAD, and started before the wiring below rather than after it. Parked at the tail of
		-- this one, the clock was hostage to every call in front of it: one throw anywhere above (a
		-- storefront repaint, a keybind hook) and the countdown silently never ticks again. Only reached
		-- where a stand exists, so the match place spawns nothing.
		task.spawn(function()
			while true do
				paintClock()
				task.wait(1)
			end
		end)

		shop.DescendantAdded:Connect(consider)
		shop.DescendantRemoving:Connect(function(inst)
			livePanels[inst] = nil
			if liveSlots[inst] then
				liveSlots[inst] = nil
				releaseBarShines(inst)
			end
		end)

		-- The only place a missing panel is worth reporting. bind() cannot tell "not here yet" from
		-- "not here at all", and warning on the early look meant a line in every console on a slow join
		-- for something that painted itself a second later. A panel still unbound this long after the
		-- stand replicated is genuinely mis-authored.
		task.delay(BIND_REPORT_AFTER, function()
			for _, inst in shop:GetDescendants() do
				if inst:IsA("BasePart") and inst.Name == PANEL_NAME and not livePanels[inst] then
					warn(string.format("[AbilityShopDisplay] %s still has no AbilityDisplay gui to paint"
						.. " after %ds — expected DisplaySurface.AbilityDisplay.Holder",
						inst:GetFullName(), BIND_REPORT_AFTER))
				end
			end
		end)

		-- One subscription for the whole stand, not one per part: what a repaint covers is whatever is
		-- streamed in at the time.
		Monetization.onStorefront(repaintPanels)
		DataController:OnReady(function()
			repaintPanels()
			repaintSlots()
			DataController:OnChange("OwnedAbilities", repaintPanels)
			-- Written once per race, at GO, so this lands while the player is out on the track and the
			-- stand is already showing the new row by the time they walk back to it.
			DataController:OnChange("LastMatchAbilities", repaintSlots)
			-- An equip changes the ability SKIN a card wears (AbilityIcon is skin-aware), so the row still
			-- has to repaint on a loadout change even though it isn't what it displays.
			DataController:OnChange("EquippedAbilitySkins", repaintSlots)
		end)
		Keybinds.onChanged(repaintSlots)
		-- Also on a DEVICE swap, not just a rebind: the bind has not changed when a controller is picked
		-- up, but which of its device columns the badge should be showing has.
		InputMode.changed(repaintSlots)
	end)
end

return AbilityShopDisplay
