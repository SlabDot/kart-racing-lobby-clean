--!strict
--@title: AbilityShopDisplay
--[[@description:
	Drives the lobby AbilityShop stand panels. Each panel picks its mode from its own attributes:

	  * Top = 1/2/3  -> PODIUM: the Nth featured ability from AbilityStandConfig.Podium. Fixed, not
	    rotating -- these are the hand-picked headliners.
	  * otherwise    -> OFFER: the rotating ability advertisement (kept for the skins shop that will
	    reuse it; dormant while every panel carries a Top).

	Either way the panel gets attributes and the client controller of the same name repaints the
	authored SurfaceGui off them.

	Every knob -- how long an offer lasts, which rarities appear, prices -- lives in
	Config/AbilityStandConfig. The offers come from its rotationAt(now, ...), a pure function of the
	clock, so this service stores no cursor: it just writes what the current instant implies and sleeps
	until the next boundary. Consequences worth keeping:
	  * every server shows the same stand at the same moment (the old task.wait loop drifted per
	    server and reset on restart),
	  * a restart resumes mid-rotation instead of starting the cycle over,
	  * one panel changes at a time, Period/panelCount apart, so there is always something new soon
	    rather than the whole stand flipping at once.

	No panels (match place, or the lobby model absent) = silently does nothing.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Config = ReplicatedStorage.Config
local AbilityStandConfig = require(Config.AbilityStandConfig)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)

local PANEL_NAME = "AbilityPanelDisplay"
local SHOP_NAME = "AbilityShop"
local TOP_ATTR = "Top"

local AbilityShopDisplay = {}

local offerPanels: { BasePart } = {}
local podiumPanels: { BasePart } = {}
local pool: { string } = {}

-- Ordered by the part's height then depth so the rotation walks the stand predictably rather than in
-- GetDescendants order, which is arbitrary. Sorted into the two modes by the Top attribute.
local function findPanels()
	local shop = Workspace:FindFirstChild(SHOP_NAME, true)
	offerPanels, podiumPanels = {}, {}
	if not shop then
		return
	end
	local found: { BasePart } = {}
	for _, inst in shop:GetDescendants() do
		if inst.Name == PANEL_NAME and inst:IsA("BasePart") then
			table.insert(found, inst)
		end
	end
	table.sort(found, function(a, b)
		if math.abs(a.Position.Y - b.Position.Y) > 0.1 then
			return a.Position.Y > b.Position.Y
		end
		return a.Position.Z < b.Position.Z
	end)
	for _, panel in found do
		if typeof(panel:GetAttribute(TOP_ATTR)) == "number" then
			table.insert(podiumPanels, panel)
		else
			table.insert(offerPanels, panel)
		end
	end
end

-- Which abilities are eligible is the stand config's call (rarity filters, exclusions, an event
-- pin-list); playerIds() has already dropped the disabled and admin-only ones.
local function buildPool(): { string }
	return AbilityStandConfig.poolFrom(AbilityConfigs.playerIds())
end

local function show(panel: BasePart, offer: AbilityStandConfig.Offer, changesAt: number)
	local function write(target: any)
		target:SetAttribute("AbilityId", offer.abilityId)
		target:SetAttribute("PriceRobux", offer.robux)
		target:SetAttribute("Rarity", offer.rarity)
		target:SetAttribute("Stock", offer.stock)
		-- The rotation slot, so a purchase can be tied to the exact offer it was made against.
		target:SetAttribute("OfferSlot", offer.slot)
		-- Unix time of this panel's next flip, so a client can run a countdown without a second timer.
		target:SetAttribute("ChangesAt", changesAt)
	end
	write(panel)
	-- The gui lives on a DisplaySurface child (the panel mesh itself is angled), and the controller
	-- reads whichever it finds, so keep both in step.
	local surface = panel:FindFirstChild("DisplaySurface")
	if surface then
		write(surface)
	end
end

-- Writes whatever the current instant implies. Idempotent: re-running it mid-period changes nothing,
-- which is what makes a restart harmless.
local function apply(): number
	if #pool == 0 then
		return AbilityStandConfig.Timing.SecondsPerOffer
	end
	local now = os.time()
	local offers, secondsToNext = AbilityStandConfig.rotationAt(now, #offerPanels, pool)
	local step = AbilityStandConfig.Timing.SecondsPerOffer / #offerPanels
	for index, panel in offerPanels do
		local offer = offers[index]
		if offer then
			-- Each panel's own flip is a full period away, staggered from its neighbours' by the step.
			show(panel, offer, now + secondsToNext + (index - 1) * step)
		end
	end
	return secondsToNext
end

-- PODIUM: the Nth entry of AbilityStandConfig.Podium. Written once at startup -- the list only
-- changes when the config does, and a config change means a server restart anyway.
local function paintPodium()
	for _, panel in podiumPanels do
		local rank = panel:GetAttribute(TOP_ATTR) :: number
		local abilityId = AbilityStandConfig.Podium[rank]
		if not abilityId then
			warn(string.format("[AbilityShopDisplay] %s wants Top=%d but the Podium list has %d entries",
				panel:GetFullName(), rank, #AbilityStandConfig.Podium))
			continue
		end
		local function write(target: any)
			target:SetAttribute("AbilityId", abilityId)
			target:SetAttribute("PriceRobux", AbilityStandConfig.robuxOf(abilityId))
			target:SetAttribute("Rarity", AbilityStandConfig.rarityOf(abilityId))
			-- Podium entries are permanent stock-wise; the offer panels are the ones with counts.
			target:SetAttribute("Stock", -1)
		end
		write(panel)
		local surface = panel:FindFirstChild("DisplaySurface")
		if surface then
			write(surface)
		end
	end
end

function AbilityShopDisplay:Init() end

function AbilityShopDisplay:Start()
	findPanels()
	if #podiumPanels == 0 and #offerPanels == 0 then
		return
	end

	paintPodium()

	if #offerPanels > 0 then
		pool = buildPool()
		if #pool == 0 then
			warn("[AbilityShopDisplay] no purchasable abilities to advertise")
			return
		end
		task.spawn(function()
			while true do
				-- Sleep to the next boundary rather than for a fixed period, so every server flips on the
				-- same wall-clock instants no matter when it booted.
				local secondsToNext = apply()
				task.wait(math.max(1, secondsToNext))
			end
		end)
	end
end

return AbilityShopDisplay
