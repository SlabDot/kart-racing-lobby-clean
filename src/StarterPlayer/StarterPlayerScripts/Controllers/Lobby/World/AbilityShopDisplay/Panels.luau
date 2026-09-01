--!strict
--@title: AbilityShopDisplay.Panels
--[[@description:
	The AbilityPanelDisplay screens: the ability the server put on each one (AbilityId / Rarity /
	Stock / PriceRobux attributes), and the press that buys it. Owned, or no product behind it, and
	the press deep-links into the garage's ability rail instead.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Controllers = script:FindFirstAncestor("Controllers")
local Shared = Controllers:WaitForChild("Shared")
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local AbilityStandConfig = require(ReplicatedStorage.Config.AbilityStandConfig)
local RarityConfig = require(ReplicatedStorage.Config.RarityConfig)
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local Garage = Controllers:WaitForChild("Lobby"):WaitForChild("Garage")
local KartShowcaseController = require(Garage:WaitForChild("KartShowcaseController"))
local GarageData = require(Garage:WaitForChild("GarageData"))
local Money = require(Shared:WaitForChild("Money"))
local UIAnim = require(Shared:WaitForChild("UIAnim"))
local UiSound = require(Shared:WaitForChild("UiSound"))
local WorldPanelInput = require(Shared:WaitForChild("WorldPanelInput"))
local Conns = require(Shared:WaitForChild("Conns"))
local Telemetry = require(Shared:WaitForChild("Telemetry"))

local Panels = {}

export type Slots = {
	title: TextLabel?,
	icon: ImageLabel?,
	amount: TextLabel?,
	stock: TextLabel?,
	robux: ImageLabel?,
	shine: ImageLabel?,
	buy: TextButton?, -- transparent hit area over the whole panel, created below
	holder: GuiObject?, -- the art the press target sits over; this is what moves on hover
	canvas: BasePart, -- the part the gui is raycast against; owns whether the panel takes input
}

-- Hover flares the sheen BELOW its authored rest rather than lifting a dimmed node up to it, so the
-- tier colour reads at full strength from across the lobby.
local SHINE_HOVER_GAIN = 0.35
local SHINE_FLARE = TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)

-- All weak-keyed: the stand streams out and back all session, and DescendantRemoving must not be the
-- only thing keeping dead instances out of these.
local live: { [BasePart]: Slots } = setmetatable({}, { __mode = "k" }) :: any
local shineRest: { [ImageLabel]: number } = setmetatable({}, { __mode = "k" }) :: any

function Panels.tintShine(shine: ImageLabel?, rarity: string?)
	if not shine then
		return
	end
	shine.ImageColor3 = RarityConfig.color(rarity)
	shine.Visible = true
end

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

-- Input can stop without a MouseLeave (a menu opening drops the whole surface's CanQuery), which would
-- leave whichever panel was hovered stuck at its hover scale.
local function releaseHovers()
	for _, slots in live do
		if slots.holder then
			UIAnim.scaleTo(slots.holder :: GuiObject, 1)
		end
		flareShine(slots.shine, false)
	end
end

local function slotsOf(panel: BasePart): Slots?
	local surface = panel:FindFirstChild("DisplaySurface")
	local gui = (surface or panel):FindFirstChild("AbilityDisplay")
	local holder = gui and gui:FindFirstChild("Holder")
	if not holder then
		return nil
	end
	-- A SurfaceGui takes input through a RAYCAST at its part, so a part with CanQuery off swallows every
	-- press aimed at the gui on it -- the buttons light up fine and never fire. The art ships these
	-- non-queryable, so the binder turns it back on, every streaming cycle, because the part is new.
	local canvas = if surface and surface:IsA("BasePart") then surface :: BasePart else panel
	canvas.CanQuery = true
	-- Two authored layouts are in the wild: "Price" as a plain TextLabel, or as a row holding "Amount"
	-- next to a "RobuxIcon". Accept either, so re-authoring in Studio can't silently stop the price.
	local price = holder:FindFirstChild("Price")
	
	local amount = if price and price:IsA("TextLabel") then price else price and price:FindFirstChild("Amount")
	
	-- The whole panel is the button; the authored design has no press target of its own.
	local buy = holder:FindFirstChild("BuyHit") :: TextButton?
	
	if not buy then
		local hit = Instance.new("TextButton")
		hit.Name = "BuyHit"
		hit.Size = UDim2.fromScale(1, 1)
		hit.BackgroundTransparency = 1
		hit.Text = ""
		hit.ZIndex = 50 -- above everything, so a label can't eat the press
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
		slots.icon.Image = (ability and (ability :: any).Image) or "" -- blank rather than the last one's art
	end
	-- Storefront only, never the PriceRobux attribute: that is PriceConfig's guess at the DASHBOARD
	-- price, and under regional pricing the player is charged their region's instead. A blank panel
	-- until the storefront lands beats one advertising a price nothing will honour.
	local price = Monetization.robuxFor("Abilities", abilityId)
	if slots.amount then
		-- The inline Robux glyph rather than a bare number, so it reads as a PRICE from across the lobby
		-- instead of as a quantity. That makes the authored RobuxIcon a duplicate symbol, so it stands down.
		slots.amount.Text = if typeof(price) == "number" then Money.robux(price :: number) else ""
		if slots.robux then
			slots.robux.Visible = false
		end
	end
	if slots.buy then
		-- Always pressable: presses that can't charge go to the garage instead, and an ability you already
		-- own is still worth walking up to (skins, equipping).
		slots.buy.Visible = true
		slots.buy.Active = true
	end
	local rarity = panel:GetAttribute("Rarity")
	Panels.tintShine(slots.shine, if typeof(rarity) == "string" then rarity else nil)
	if slots.stock then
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

local function onPressed(panel: BasePart)
	if WorldPanelInput.blocked() then
		return -- a press already in flight when a menu opened
	end
	local abilityId = panel:GetAttribute("AbilityId")
	if typeof(abilityId) ~= "string" then
		return
	end
	UiSound.play(UiSound.TICK, 0.3, 1.35)
	-- The panel IS the offer -- it carries the price, so pressing it buys. The two cases with nothing to
	-- charge for fall through to the garage rail: already owned, or no product behind it.
	if GarageData.ownsOutright("Abilities", abilityId) or not Monetization.robuxFor("Abilities", abilityId) then
		KartShowcaseController.OpenTo("abilities", abilityId)
		return
	end
	Telemetry.step("Purchase", "ItemViewed", { itemId = abilityId })
	Monetization:PromptCatalog("Abilities", abilityId)
end

function Panels.isBound(panel: Instance): boolean
	return live[panel :: BasePart] ~= nil
end

function Panels.forget(panel: Instance)
	live[panel :: BasePart] = nil
end

function Panels.bind(panel: BasePart)
	local slots = slotsOf(panel)
	if not slots then
		-- NOT a fault: the panel's PART streams in before the gui inside it, so on most joins the first
		-- look is simply early. init's `consider` re-offers the panel when any piece of its gui lands.
		return
	end
	live[panel] = slots
	-- Ownership of the canvas's CanQuery passes here: a wall panel that still lights up and deep-links
	-- from behind an open garage reads as a bug, so the stand goes inert while a lobby menu is up.
	WorldPanelInput.register(slots.canvas, releaseHovers)

	local function repaint()
		paint(panel, slots)
	end
	-- `repaint` closes over the panel AND its slots, so a stream-out (Parent = nil, never Destroy)
	-- would keep this generation of the wall alive for the session. Conns owns every one of them.
	for _, attr in { "AbilityId", "PriceRobux", "Rarity", "Stock" } do
		Conns.instance(panel, panel:GetAttributeChangedSignal(attr):Connect(repaint))
	end
	Conns.onRelease(panel, function()
		live[panel] = nil
	end)

	if slots.buy then
		-- Motion goes on the ART under the transparent overlay (opts.target); scaling the overlay would
		-- animate nothing. Shine is deliberately NOT a bindButton light -- those rest DIMMER than
		-- authored, and the tier sheen has to read from across the lobby. It flares past authored instead.
		UIAnim.bindButton(slots.buy, { target = slots.holder, hover = 1.06 })
		Conns.instance(panel, slots.buy.MouseEnter:Connect(function()
			if not WorldPanelInput.blocked() then
				flareShine(slots.shine, true)
			end
		end))
		Conns.instance(panel, slots.buy.MouseLeave:Connect(function()
			flareShine(slots.shine, false)
		end))
		Conns.instance(panel, slots.buy.Activated:Connect(function()
			onPressed(panel)
		end))
	end
	repaint()
end

function Panels.repaintAll()
	for panel, slots in live do
		paint(panel, slots)
	end
end

return Panels
