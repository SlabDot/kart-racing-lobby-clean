--!strict
--@title: ShopBundles
--[[@description:
	The Bundles shelf: the two authored bundle cards (Slime, VIP), each one gamepass, each priced from
	the dashboard rather than from the authored number on the chip. Robux only -- a bundle is a
	permanent unlock and there is no Volts path into it.

	Bound by ExclusiveShopController; not a lifecycle module.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local ShopConfig = require(ReplicatedStorage.Config.ShopConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local Money = require(SharedUI:WaitForChild("Money"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local Telemetry = require(SharedUI:WaitForChild("Telemetry"))
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local DataController = require(Controllers:WaitForChild("DataController"))

local ShopBundles = {}

-- Both cards are named "Frame", so the pass is read off the authored Title. Order is the fallback,
-- for a card whose copy has been reworded.
local PASS_BY_TITLE = {
	["Slime Bundle"] = "SlimeBundle",
	["VIP Bundle"] = "VIPBundle",
}
local PASS_ORDER = { "SlimeBundle", "VIPBundle" }

local BUY_MOTION = { hover = 1.06, press = 0.94, wobble = 5 }
-- The card's art is one hue told four ways (body, halo, rim, inner rim). Sliding those ramps together
-- is what makes the card read as lit rather than printed; the rim ALSO swirls, on a period that does
-- not divide the slide's, so the highlight never retraces the same path.
local BODY_SHINE = { amount = 0.26, period = 3.6 }
local RIM_SWIRL = { arc = 30, period = 5.3 }
local HALO_PULSE, HALO_PERIOD = 1.035, 3.9
-- The bundle art is a KART. It floats and banks rather than breathing: a scale pulse on a vehicle
-- reads as the image zooming, while a rise with a little tilt reads as the thing itself hovering.
local ICON_BOB = { rise = 0.02, period = 2.1, tilt = 5 }
local SHEEN_PULSE, SHEEN_PERIOD = 1.05, 2.7
local CHIP_GLEAM_GAP = 3.4
local CHIP_SHINE = { amount = 0.22, period = 3.1 }

type Card = {
	root: GuiObject,
	pass: string,
	chip: GuiObject?,
	label: TextLabel?,
	icon: GuiObject?,
	sheen: GuiObject?,
	halo: GuiObject?,
	body: { UIGradient },
	rim: { UIGradient },
	phase: number,
}
local cards: { Card } = {}
local motionStops: { () -> () } = {}
local animating = false

local function passRow(name: string): any
	for _, row in ShopConfig.Gamepasses do
		if row.name == name then
			return row
		end
	end
	return nil
end

local function owns(name: string): boolean
	local owned = DataController:Get("OwnedGamepasses")
	local record = if type(owned) == "table" then owned[name] else nil
	return type(record) == "table" and record.owned == true
end

-- The dashboard's price for the pass, or nil when it is not on sale. GetPriceById publishes 0 for a
-- pass with no price, and 0 here has to mean "can't be bought" rather than "free".
local function robuxFor(name: string): number?
	local store = Monetization.storefront()
	if not (type(store) == "table" and type(store.passes) == "table") then
		return nil
	end
	for _, row in store.passes do
		if row.name == name and type(row.robux) == "number" and row.robux > 0 then
			return row.robux
		end
	end
	return nil
end

local function gradientsUnder(root: GuiObject, names: { string }): { UIGradient }
	local out: { UIGradient } = {}
	for _, name in names do
		local node = root:FindFirstChild(name)
		local gradient = node and node:FindFirstChildOfClass("UIGradient")
		if gradient then
			table.insert(out, gradient)
		end
		-- The rim ships a second stroke ("Inner") with a ramp of its own; without it the outline
		-- brightens on one edge only and the swing reads as a glitch rather than as light.
		local inner = node and node:FindFirstChild("Inner")
		local innerGradient = inner and inner:FindFirstChildOfClass("UIGradient")
		if innerGradient then
			table.insert(out, innerGradient)
		end
	end
	return out
end

function ShopBundles.refreshPrices()
	for _, card in cards do
		if not card.label then
			continue
		end
		local price = robuxFor(card.pass)
		;(card.label :: TextLabel).Text = if owns(card.pass)
			then "OWNED"
			elseif price then Money.robux(price)
			else "SOON" -- the pass exists but is off sale; a price we can't charge must not be printed
	end
end

-- Ambient motion, held to the frames the shelf is on screen. Called by the controller from the
-- panel's setOpen; safe to call twice with the same state.
function ShopBundles.setActive(on: boolean)
	if on == animating then
		return
	end
	animating = on
	for _, stop in motionStops do
		stop()
	end
	table.clear(motionStops)
	if not on then
		return
	end
	for _, card in cards do
		table.insert(motionStops, UIAnim.shine(card.body, { amount = BODY_SHINE.amount, period = BODY_SHINE.period, phase = card.phase }))
		table.insert(motionStops, UIAnim.shine(card.rim, { amount = BODY_SHINE.amount, period = BODY_SHINE.period, phase = card.phase }))
		table.insert(motionStops, UIAnim.swirl(card.rim, { arc = RIM_SWIRL.arc, period = RIM_SWIRL.period, phase = card.phase }))
		if card.halo then
			table.insert(motionStops, UIAnim.pulse(card.halo, HALO_PULSE, HALO_PERIOD))
		end
		if card.icon then
			local opts = table.clone(ICON_BOB) :: any
			-- The two karts hover out of step; in step they read as one image cut in half.
			opts.tilt = if card.pass == PASS_ORDER[1] then ICON_BOB.tilt else -ICON_BOB.tilt
			opts.phase = card.phase
			table.insert(motionStops, UIAnim.bob(card.icon, opts))
		end
		if card.sheen then
			table.insert(motionStops, UIAnim.pulse(card.sheen, SHEEN_PULSE, SHEEN_PERIOD))
		end
		-- gleam returns (stop, playNow); both would reach table.insert as a 3-arg call, which throws and
		-- took the rest of this loop -- every card after the first -- down with it.
		local stopGleam = UIAnim.gleam(card.label, { gap = CHIP_GLEAM_GAP, delay = card.phase * 2 })
		table.insert(motionStops, stopGleam)
		local plate = card.chip and card.chip:FindFirstChild("Background")
		local ramp = plate and plate:FindFirstChildOfClass("UIGradient")
		if ramp then
			local opts = table.clone(CHIP_SHINE) :: any
			opts.phase = card.phase
			table.insert(motionStops, UIAnim.shine({ ramp }, opts))
		end
	end
end

local function bindCard(root: GuiObject, pass: string, index: number)
	local title = root:FindFirstChild("Title")
	local chip = root:FindFirstChild("Buy")
	local hit = chip and chip:FindFirstChild("Main")
	local label = chip and chip:FindFirstChild("Title")
	local icon = root:FindFirstChild("Icon")
	local sheen = root:FindFirstChild("Shine")
	local halo = root:FindFirstChild("Glow")

	local row = passRow(pass)
	if row and title and title:IsA("TextLabel") then
		title.Text = row.title -- the config owns the name; the art is where it is drawn
	end
	if not row then
		warn(`[ShopBundles] no ShopConfig.Gamepasses row named {pass}; its card cannot be bought`)
	end

	local card: Card = {
		root = root,
		pass = pass,
		chip = if chip and chip:IsA("GuiObject") then chip else nil,
		label = if label and label:IsA("TextLabel") then label else nil,
		icon = if icon and icon:IsA("GuiObject") then icon else nil,
		sheen = if sheen and sheen:IsA("GuiObject") then sheen else nil,
		halo = if halo and halo:IsA("GuiObject") then halo else nil,
		body = gradientsUnder(root, { "Background", "Glow" }),
		rim = gradientsUnder(root, { "Outline" }),
		-- Golden-ratio spacing, the same trick the ability grid uses: two cards land far apart in the
		-- cycle instead of breathing together.
		phase = (index * 0.618) % 1,
	}
	table.insert(cards, card)

	if not (hit and hit:IsA("GuiButton") and chip and chip:IsA("GuiObject")) then
		warn(`[ShopBundles] {pass} card has no Buy.Main button; it cannot be purchased`)
		return
	end

	UIAnim.bindButton(hit, {
		target = chip,
		hover = BUY_MOTION.hover,
		press = BUY_MOTION.press,
		wobble = BUY_MOTION.wobble,
		card = root,
		lights = if halo and halo:IsA("GuiObject") then { halo } else nil,
	})
	hit.Activated:Connect(function()
		if owns(pass) then
			Notice.ok(row and row.title or pass, "You already own this bundle.")
			return
		end
		local price = robuxFor(pass)
		if not price then
			Notice.fail("Not on sale yet", "This bundle isn't buyable right now.")
			return
		end
		UIAnim.punch(root, 1.05)
		UiSound.play(UiSound.TICK, 0.45, 1.6)
		Telemetry.step("Purchase", "ItemViewed", { itemId = pass })
		Monetization:PromptGamepass(pass)
	end)
end

function ShopBundles.bind(section: GuiObject)
	ShopBundles.setActive(false)
	table.clear(cards)
	local index = 0
	for _, root in section:GetChildren() do
		if not root:IsA("GuiObject") then
			continue
		end
		index += 1
		local title = root:FindFirstChild("Title")
		local titled = if title and title:IsA("TextLabel") then PASS_BY_TITLE[title.Text] else nil
		local pass = titled or PASS_ORDER[index]
		if not pass then
			root.Visible = false
			continue
		end
		if not titled then
			warn(`[ShopBundles] card {index} is not a known bundle by title; falling back to order -> {pass}`)
		end
		root.Visible = true
		bindCard(root, pass, index)
	end
	ShopBundles.refreshPrices()
end

return ShopBundles
