--!strict
--@title: AbilityShopDisplay
--[[@description:
	Paints the two displays on the lobby AbilityShop stand.

	  * The panels (AbilityPanelDisplay): the ability the server put on them -- a fixed podium
	    headliner (Top = 1/2/3) or a rotating offer -- as AbilityId / Rarity / Stock / PriceRobux
	    attributes. This repaints when they change, and the panel is the buy button: pressing one
	    prompts its Robux product. The price shown is the storefront's (what will actually be
	    charged) rather than the attribute's, and a panel with no product behind it -- or holding an
	    ability you already own -- doesn't take presses.
	  * The loadout panels (ThreeAbillitiesDisplay): the LOCAL player's own equipped loadout, one part
	    per slot carrying a LoadoutSlot attribute, each showing the key that fires it. Client-side
	    because it is per-player.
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
local RarityConfig = require(ReplicatedStorage.Config.RarityConfig)
local DataController = require(Controllers.DataController)
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local GarageData = require(Controllers:WaitForChild("Lobby"):WaitForChild("Garage"):WaitForChild("GarageData"))
local Keybinds = require(Controllers:WaitForChild("Shared"):WaitForChild("Keybinds"))
local MenuManager = require(Controllers:WaitForChild("Shared"):WaitForChild("MenuManager"))

local PANEL_NAME = "AbilityPanelDisplay"
local SHOP_NAME = "AbilityShop"
local RING_NAME = "GroupRing"
local SLOT_ATTR = "LoadoutSlot"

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
}

local function tintShine(shine: ImageLabel?, rarity: string?)
	if not shine then
		return
	end
	shine.ImageColor3 = RarityConfig.color(rarity)
end

local function slotsOf(panel: BasePart): Slots?
	local surface = panel:FindFirstChild("DisplaySurface")
	local gui = (surface or panel):FindFirstChild("AbilityDisplay")
	local holder = gui and gui:FindFirstChild("Holder")
	if not holder then
		return nil
	end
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
	-- The storefront's price is what the prompt will actually charge; the attribute is the config's
	-- guess and only stands in until the storefront lands (or where no product exists at all).
	local live = Monetization.robuxFor("Abilities", abilityId)
	if slots.amount then
		local price = live or panel:GetAttribute("PriceRobux")
		slots.amount.Text = if typeof(price) == "number" then tostring(price) else ""
	end
	if slots.buy then
		local sellable = live ~= nil and not GarageData.owns("Abilities", abilityId)
		slots.buy.Visible = sellable
		slots.buy.Active = sellable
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
local livePanels: { [BasePart]: Slots } = {}
local liveSlots: { [BasePart]: number } = {}

local function bind(panel: BasePart)
	local slots = slotsOf(panel)
	if not slots then
		warn(string.format("[AbilityShopDisplay] %s has no AbilityDisplay gui to paint", panel:GetFullName()))
		return
	end
	livePanels[panel] = slots
	local function repaint()
		paint(panel, slots)
	end
	-- Per-instance signals only: these die with the part when it streams out.
	for _, attr in { "AbilityId", "PriceRobux", "Rarity", "Stock" } do
		panel:GetAttributeChangedSignal(attr):Connect(repaint)
	end
	if slots.buy then
		slots.buy.Activated:Connect(function()
			local abilityId = panel:GetAttribute("AbilityId")
			if typeof(abilityId) == "string" then
				Monetization:PromptCatalog("Abilities", abilityId)
			end
		end)
	end
	repaint()
end

local function repaintPanels()
	for panel, slots in livePanels do
		paint(panel, slots)
	end
end

-- THE COUNTER SLOTS: one free-standing part per loadout slot, so they can be positioned
-- independently in Studio. Found by the LoadoutSlot attribute rather than by name or parent, so
-- moving or renaming one doesn't unbind it.
local function paintLoadoutSlot(part: BasePart, slot: number)
	local gui = part:FindFirstChild("LoadoutDisplay")
	local holder = gui and gui:FindFirstChild("Holder")
	if not holder then
		return
	end
	local key = holder:FindFirstChild("Key") :: TextLabel?
	local icon = holder:FindFirstChild("Icon") :: ImageLabel?
	local name = holder:FindFirstChild("AbilityName") :: TextLabel?
	local shine = holder:FindFirstChild("Shine") :: ImageLabel?

	local loadout = DataController:Get("EquippedAbilities")
	local abilityId = if type(loadout) == "table" then loadout[slot] else nil
	local ability = if type(abilityId) == "string" then AbilityConfigs.get(abilityId) else nil
	if key then
		-- The live binding, not the part's name: slot keys are Q/E/R by default and a player can
		-- rebind them, so a hardcoded "QRT" would start wrong and drift further.
		key.Text = Keybinds.slotLabel(slot)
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
	if not (part:FindFirstChild("LoadoutDisplay") and part.LoadoutDisplay:FindFirstChild("Holder")) then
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
	if not inst:IsA("BasePart") then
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
		shop.DescendantAdded:Connect(consider)
		shop.DescendantRemoving:Connect(function(inst)
			livePanels[inst] = nil
			liveSlots[inst] = nil
		end)

		-- One subscription for the whole stand, not one per part: what a repaint covers is whatever is
		-- streamed in at the time.
		Monetization.onStorefront(repaintPanels)
		DataController:OnReady(function()
			repaintPanels()
			repaintSlots()
			DataController:OnChange("OwnedAbilities", repaintPanels)
			DataController:OnChange("EquippedAbilities", repaintSlots)
		end)
		Keybinds.onChanged(repaintSlots)
	end)
end

return AbilityShopDisplay
