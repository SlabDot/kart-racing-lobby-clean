--!strict
--@title: AbilityShopDisplay
--[[@description:
	Paints the lobby AbilityShop stand. Three concerns, one per module:
	  * Panels  -- the AbilityPanelDisplay screens and the press that buys.
	  * Loadout -- the counter showing the local player's last RACED abilities.
	  * Ring    -- the GroupRing floor circle and the restock clock on the sign.

	The shop guis sit on a DisplaySurface part rather than the mesh: those screens are angled (~40 deg),
	so a canvas on the bounding-box face never lines up.

	STREAMING. Every part here arrives long after the client boots and is REPLACED by a new instance
	each time it leaves and re-enters range, so nothing may be resolved once at startup: the stand is
	followed by DescendantAdded and each arrival painted as it lands. Data and storefront subscriptions
	are made ONCE for the whole stand rather than per part, so walking the lobby all session does not
	stack up a listener per streaming cycle.

	Client-only. Nothing found (match place) = nothing to bind.
]]

local Workspace = game:GetService("Workspace")

local Controllers = script:FindFirstAncestor("Controllers")
local Shared = Controllers:WaitForChild("Shared")
local DataController = require(Controllers:WaitForChild("DataController"))
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local Keybinds = require(Shared:WaitForChild("Keybinds"))
local InputMode = require(Shared:WaitForChild("InputMode"))
local Loop = require(Shared:WaitForChild("Loop"))
local PlayerState = require(Shared:WaitForChild("PlayerState"))

local Panels = require(script:WaitForChild("Panels"))
local Loadout = require(script:WaitForChild("Loadout"))
local Ring = require(script:WaitForChild("Ring"))

local AbilityShopDisplay = {}

local SHOP_NAME = "AbilityShop"
local PANEL_NAME = "AbilityPanelDisplay"
local RING_NAME = "GroupRing"
local SLOT_ATTR = "LoadoutSlot"
-- Adopted BY THE LABEL'S NAME, not by walking down to it: it hangs off an attachment on a part whose
-- name is a typo ("TImer"), and the sign should still work after somebody fixes that.
local CLOCK_LABEL = "RestockText"
-- How long a panel gets to finish streaming before an unbound one is reported. Comfortably past a slow
-- join; short enough that a genuinely broken stand is still named while someone is looking.
local BIND_REPORT_AFTER = 30
local SHOP_WAIT = 20

local function consider(inst: Instance)
	if inst:IsA("TextLabel") and inst.Name == CLOCK_LABEL then
		Ring.setClockLabel(inst)
		Ring.paintClock(CLOCK_LABEL)
		return
	end
	if not inst:IsA("BasePart") then
		-- THE GUI ARRIVING IS ALSO A BINDING EVENT. A panel's part replicates before the SurfaceGui and
		-- Holder inside it, so the bind that fired on the part found nothing to paint -- and with only
		-- BaseParts considered here, the pieces landing afterwards went unnoticed and the panel stayed
		-- blank for the whole session.
		local owner = inst:FindFirstAncestor(PANEL_NAME)
		if owner and owner:IsA("BasePart") and not Panels.isBound(owner) then
			Panels.bind(owner :: BasePart)
		end
		-- The loadout counter splits the same way: its part carries the slot attribute and its
		-- LoadoutDisplay gui lands after it, so the bind that fired on the part found no cards and the
		-- row stayed on whatever it was authored with for the session.
		local slotOwner = inst:FindFirstAncestorWhichIsA("BasePart")
		if slotOwner and typeof(slotOwner:GetAttribute(SLOT_ATTR)) == "number" and not Loadout.isBound(slotOwner) then
			Loadout.bind(slotOwner, slotOwner:GetAttribute(SLOT_ATTR) :: number)
		end
		return
	end
	if inst.Name == PANEL_NAME then
		if not Panels.isBound(inst) then
			Panels.bind(inst)
		end
	elseif inst.Name == RING_NAME then
		Ring.adopt(inst)
	else
		local slot = inst:GetAttribute(SLOT_ATTR)
		if typeof(slot) == "number" and not Loadout.isBound(inst) then
			Loadout.bind(inst, slot :: number)
		end
	end
end

-- The stand's container replicates whole, but its parts do not: they arrive when the player walks
-- over. Waited for by SIGNAL rather than polled -- the poll this replaces re-scanned the entire
-- Workspace recursively every half second for twenty seconds before giving up.
local function awaitShop(): Instance?
	local found = Workspace:FindFirstChild(SHOP_NAME, true)
	if found then
		return found
	end
	local done = false
	local conn: RBXScriptConnection
	conn = Workspace.DescendantAdded:Connect(function(inst)
		if inst.Name == SHOP_NAME then
			found = inst
			done = true
		end
	end)
	local deadline = os.clock() + SHOP_WAIT
	while not done and os.clock() < deadline do
		task.wait(0.25)
	end
	conn:Disconnect()
	return found
end

-- The only place a missing panel is worth reporting. bind() cannot tell "not here yet" from "not here
-- at all", and warning on the early look meant a line in every console on a slow join for something
-- that painted itself a second later.
local function reportUnbound(shop: Instance)
	for _, inst in shop:GetDescendants() do
		if inst:IsA("BasePart") and inst.Name == PANEL_NAME and not Panels.isBound(inst) then
			warn(string.format("[AbilityShopDisplay] %s still has no AbilityDisplay gui to paint after %ds"
				.. " — expected DisplaySurface.AbilityDisplay.Holder", inst:GetFullName(), BIND_REPORT_AFTER))
		end
	end
end

function AbilityShopDisplay:Init() end

function AbilityShopDisplay:Start()
	-- Off the lifecycle thread: the lobby streams in, and the boot must never wait on world content
	-- that may not exist in this place at all.
	task.spawn(function()
		local shop = awaitShop()
		if not shop then
			return
		end
		Ring.setShop(shop)
		for _, inst in shop:GetDescendants() do
			consider(inst)
		end

		-- Started before the wiring below rather than after it: parked at the tail, the clock was hostage
		-- to every call in front of it, and one throw anywhere above stopped the countdown for good.
		Loop.every(1, function()
			Ring.paintClock(CLOCK_LABEL)
		end, { active = PlayerState.isLobby })

		shop.DescendantAdded:Connect(consider)
		shop.DescendantRemoving:Connect(function(inst)
			Panels.forget(inst)
			Loadout.forget(inst)
		end)

		task.delay(BIND_REPORT_AFTER, function()
			reportUnbound(shop :: Instance)
		end)

		-- One subscription for the whole stand, not one per part: a repaint covers whatever is streamed
		-- in at the time.
		Monetization.onStorefront(Panels.repaintAll)
		DataController:OnReady(function()
			Panels.repaintAll()
			Loadout.repaintAll()
			DataController:OnChange("OwnedAbilities", Panels.repaintAll)
			-- Written once per race, at GO, so this lands while the player is out on the track and the
			-- stand already shows the new row by the time they walk back to it.
			DataController:OnChange("LastMatchAbilities", Loadout.repaintAll)
			-- An equip changes the ability SKIN a card wears (AbilityIcon is skin-aware), so the row still
			-- repaints on a loadout change even though that is not what it displays.
			DataController:OnChange("EquippedAbilitySkins", Loadout.repaintAll)
		end)
		Keybinds.onChanged(Loadout.repaintAll)
		-- Also on a DEVICE swap, not just a rebind: the bind has not changed when a controller is picked
		-- up, but which of its device columns the badge should show has.
		InputMode.changed(Loadout.repaintAll)
	end)
end

return AbilityShopDisplay
