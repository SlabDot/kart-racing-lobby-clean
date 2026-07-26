--!strict
--@title: AbilityShopDisplay
--[[@description:
	Paints the two displays on the lobby AbilityShop stand.

	  * The panels (AbilityPanelDisplay): the server (Services/World/AbilityShopDisplay) decides which
	    ability each one advertises and writes it as an AbilityId / PriceRobux attribute; this repaints
	    title, art and the Robux figure whenever that changes.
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
local DataController = require(Controllers.DataController)
local Keybinds = require(Controllers:WaitForChild("Shared"):WaitForChild("Keybinds"))

local PANEL_NAME = "AbilityPanelDisplay"
local SHOP_NAME = "AbilityShop"
local SLOT_ATTR = "LoadoutSlot"

local AbilityShopDisplay = {}

type Slots = { title: TextLabel?, icon: ImageLabel?, amount: TextLabel? }

local function slotsOf(panel: BasePart): Slots?
	local surface = panel:FindFirstChild("DisplaySurface")
	local gui = (surface or panel):FindFirstChild("AbilityDisplay")
	local holder = gui and gui:FindFirstChild("Holder")
	if not holder then
		return nil
	end
	local price = holder:FindFirstChild("Price")
	return {
		title = holder:FindFirstChild("Title") :: TextLabel?,
		icon = holder:FindFirstChild("Icon") :: ImageLabel?,
		amount = price and price:FindFirstChild("Amount") :: TextLabel?,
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
	if slots.amount then
		local price = panel:GetAttribute("PriceRobux")
		slots.amount.Text = if typeof(price) == "number" then tostring(price) else ""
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
	panel:GetAttributeChangedSignal("AbilityId"):Connect(repaint)
	panel:GetAttributeChangedSignal("PriceRobux"):Connect(repaint)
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
