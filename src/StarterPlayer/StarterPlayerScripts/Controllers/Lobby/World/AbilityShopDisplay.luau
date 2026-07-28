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
	  * The counter bar (AbilityShowcaseQRT): the LOCAL player's own equipped loadout, one cell per
	    slot, each showing the key that fires it. Client-side because it is per-player.

	Both guis sit on a DisplaySurface part rather than the mesh: those screens are angled (~40 deg on
	the panels, ~16 on the bar), so a canvas on the bounding-box face never lines up.

	Client-only. Nothing found (match place) = nothing to bind.
]]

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

local PANEL_NAME = "AbilityPanelDisplay"
local SHOP_NAME = "AbilityShop"
local SLOT_ATTR = "LoadoutSlot"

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

local function bind(panel: BasePart)
	local slots = slotsOf(panel)
	if not slots then
		warn(string.format("[AbilityShopDisplay] %s has no AbilityDisplay gui to paint", panel:GetFullName()))
		return
	end
	local function repaint()
		paint(panel, slots)
	end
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
	-- Both change what the panel offers: the storefront decides whether it can be sold at all, and
	-- buying one is what takes it off sale.
	Monetization.onStorefront(repaint)
	DataController:OnReady(function()
		repaint()
		DataController:OnChange("OwnedAbilities", repaint)
	end)
	repaint()
end

-- THE COUNTER SLOTS: one free-standing part per loadout slot, so they can be positioned
-- independently in Studio. Found by the LoadoutSlot attribute rather than by name or parent, so
-- moving or renaming one doesn't unbind it.
local function bindLoadoutSlot(part: BasePart, slot: number)
	local gui = part:FindFirstChild("LoadoutDisplay")
	local holder = gui and gui:FindFirstChild("Holder")
	if not holder then
		warn(string.format("[AbilityShopDisplay] %s has no LoadoutDisplay gui", part:GetFullName()))
		return
	end
	local key = holder:FindFirstChild("Key") :: TextLabel?
	local icon = holder:FindFirstChild("Icon") :: ImageLabel?
	local name = holder:FindFirstChild("AbilityName") :: TextLabel?
	local shine = holder:FindFirstChild("Shine") :: ImageLabel?

	local function repaint()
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

	DataController:OnReady(function()
		repaint()
		DataController:OnChange("EquippedAbilities", repaint)
	end)
	Keybinds.onChanged(repaint)
end

function AbilityShopDisplay:Init() end

function AbilityShopDisplay:Start()
	-- Off the lifecycle thread: the lobby model streams in, and the boot must never wait on world
	-- content that may not exist in this place at all.
	task.spawn(function()
		local shop = Workspace:FindFirstChild(SHOP_NAME, true)
		if not shop then
			return
		end
		for _, inst in shop:GetDescendants() do
			if inst.Name == PANEL_NAME and inst:IsA("BasePart") then
				bind(inst)
			elseif inst:IsA("BasePart") then
				local slot = inst:GetAttribute(SLOT_ATTR)
				if typeof(slot) == "number" then
					bindLoadoutSlot(inst, slot)
				end
			end
		end
	end)
end

return AbilityShopDisplay
