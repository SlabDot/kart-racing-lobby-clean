--!strict
--@title: ShopBundles
--[[@description:
	The Bundles shelf: the two authored bundle cards (Slime, VIP), each one gamepass, each priced from
	the dashboard rather than from the authored number on the chip. Robux only -- a bundle is a
	permanent unlock and there is no Volts path into it.

	Bound by ExclusiveShopController; not a lifecycle module.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local IconConfig = require(ReplicatedStorage.Config.IconConfig)
local NoticeConfig = require(ReplicatedStorage.Config.NoticeConfig)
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
local ShopAudio = require(script.Parent:WaitForChild("ShopAudio"))
local ShopGift = require(script.Parent:WaitForChild("ShopGift"))

local ShopBundles = {}

-- Which card is which pass, by instance NAME first (the contract), then by the authored Title copy
-- (which is the designer's and moves), then by order. The cards were once both called "Frame", which is
-- why the title was the primary key; they carry real names now and the name is the safer one.
local PASS_BY_NAME = {
	["Slime Bundle"] = "SlimeBundle",
	["Vip Bundle"] = "VIPBundle",
	["VIP Bundle"] = "VIPBundle",
}
local PASS_BY_TITLE = PASS_BY_NAME
local PASS_ORDER = { "SlimeBundle", "VIPBundle" }

-- The WHOLE card lifts, so the numbers are gentler than a chip's: 6% on a full card is a lurch.
local CARD_MOTION = { hover = 1.04, press = 0.97, wobble = 2 }
-- The card's art is one hue told several ways (body, rim, inner rim). Sliding those ramps together is
-- what makes the card read as lit rather than printed; the rim ALSO swirls, on a period that does not
-- divide the slide's, so the highlight never retraces the same path.
--
-- `Glow` IS NOT ONE OF THEM AND IS NEVER TOUCHED. Despite the name it is the card's own silhouette one
-- size up sitting behind it, so only a thin ring of it shows: scaling it thickens that ring and sliding
-- its ramp drags light through a sliver nobody can read. Leave the shape exactly as drawn.
local BODY_SHINE = { amount = 0.26, period = 3.6 }
local RIM_SWIRL = { arc = 30, period = 5.3 }
-- The bundle art is a KART. It floats and banks rather than breathing: a scale pulse on a vehicle
-- reads as the image zooming, while a rise with a little tilt reads as the thing itself hovering.
local ICON_BOB = { rise = 0.02, period = 2.1, tilt = 5 }
local SHEEN_PULSE, SHEEN_PERIOD = 1.05, 2.7
local CHIP_GLEAM_GAP = 3.4
local CHIP_SHINE = { amount = 0.22, period = 3.1 }
-- What an owned card's art is tinted to. Shared value with StockShopController and ShopHourly, so
-- "already yours" looks the same wherever it is said.
local OWNED_TINT = Color3.fromRGB(122, 123, 123)
local WHITE = Color3.new(1, 1, 1)

type Card = {
	root: GuiObject,
	pass: string,
	chip: GuiObject?,
	ownedPlate: GuiObject?, -- the authored "Owned" stamp that takes the buy chip's place
	label: TextLabel?,
	icon: GuiObject?,
	sheen: GuiObject?,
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

-- What each card was last painted as, so only the FLIP celebrates. refreshPrices runs on every
-- storefront push and every profile change, and a toast per repaint would fire for someone else's
-- purchase, on reopening the shop, and on a price refresh.
local ownedSeen: { [string]: boolean } = {}
-- Declared here, defined below: refreshPrices has to rebind the motion when a card flips to owned, and
-- it is written above the loops it restarts.
local startMotion: () -> ()

function ShopBundles.refreshPrices()
	-- Until the profile has replicated, "you don't own it" is a GUESS -- and recording that guess is
	-- what made a bundle bought weeks ago congratulate you, unlock chime and all, every time you
	-- rejoined and opened the shop: the guess lands as false, the real answer arrives a moment later,
	-- and false -> true is indistinguishable from a purchase. bind() runs at BUILD time, well before
	-- the replica, so this is the ordinary path rather than a race.
	--
	-- An unknown card still paints (as unowned, which is what it looks like anyway); it just remembers
	-- nothing, so the first paint that KNOWS is the one that seeds the seen-set.
	local known = DataController:IsReady()
	-- OWNED is about YOU, and in gift mode the card is not about you: a pass you already have is one you
	-- can still send, so the chip stays and the plate stands down. Whether the RECIPIENT owns it is the
	-- server's answer, and it words that refusal itself.
	local gifting = ShopGift.active()
	for _, card in cards do
		local owned = known and owns(card.pass)
		if owned and ownedSeen[card.pass] == false then
			local row = passRow(card.pass)
			Notice.ok(NoticeConfig.fill(NoticeConfig.Say.Unlocked, { name = row and row.title or card.pass }), { icon = IconConfig.SHOP })
			if card.ownedPlate then
				-- The stamp POPS on: it is arriving, where the card underneath is only changing state.
				UIAnim.popIn(card.ownedPlate :: GuiObject)
			end
			UIAnim.punch(card.root, 1.06)
			-- The big one: a bundle is bought once and kept, so it gets the unlock payoff rather than the
			-- everyday buy chime every other card on the page plays.
			ShopAudio.unlocked()
			-- Rebound, not left running: setActive early-outs on an unchanged on/off state, so the loops
			-- this card owns would otherwise keep advertising it until the panel was reopened.
			task.defer(startMotion)
		end
		if known then
			ownedSeen[card.pass] = owned
		end
		-- OWNED is a state of the CARD, not a word where the price goes: the buy chip steps aside and
		-- the authored plate takes its place, so a bundle you have offers nothing to press. The chip
		-- reading "OWNED" left a button that still looked pressable and still prompted the pass.
		if card.chip then
			(card.chip :: GuiObject).Visible = gifting or not owned
		end
		if card.ownedPlate then
			(card.ownedPlate :: GuiObject).Visible = owned and not gifting
		end
		-- The art greys with it, on the same OWNED_TINT the ability wall and the hourly cards use. A
		-- TINT, not a fade: transparency reads as half-loaded, where desaturating reads as spent.
		if card.icon and card.icon:IsA("ImageLabel") then
			(card.icon :: ImageLabel).ImageColor3 = if owned then OWNED_TINT else WHITE
		end
		if card.label and (gifting or not owned) then
			local price = robuxFor(card.pass)
			-- A price we cannot charge must not be printed: an off-sale pass publishes 0, and 0 on a
			-- card reads as free.
			;(card.label :: TextLabel).Text = if price then Money.robux(price) else "SOON"
		end
	end
end

-- Rebuild the loops for whatever the cards are NOW. Split out of setActive because that one early-outs
-- when the on/off state hasn't changed -- so a bundle bought with the shop already open would have kept
-- its motion running until the panel was closed and reopened.
function startMotion()
	for _, stop in motionStops do
		stop()
	end
	table.clear(motionStops)
	if not animating then
		return
	end
	for _, card in cards do
		-- An owned bundle sits still. All of this -- the shine, the swirl, the hovering kart -- is
		-- there to pull the eye toward something you can buy, and a card advertising
		-- itself to someone who already paid is the shelf shouting at the wrong person. It keeps its
		-- Owned plate and its grey art, both of which are static by design.
		if owns(card.pass) then
			continue
		end
		table.insert(motionStops, UIAnim.shine(card.body, { amount = BODY_SHINE.amount, period = BODY_SHINE.period, phase = card.phase }))
		table.insert(motionStops, UIAnim.shine(card.rim, { amount = BODY_SHINE.amount, period = BODY_SHINE.period, phase = card.phase }))
		table.insert(motionStops, UIAnim.swirl(card.rim, { arc = RIM_SWIRL.arc, period = RIM_SWIRL.period, phase = card.phase }))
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
		local plate = card.chip and card.chip:FindFirstChild("Background", true)
		-- ...or the chip's own ramp, where the art paints the button itself rather than a plate behind it.
		local ramp = (plate and plate:FindFirstChildOfClass("UIGradient"))
			or (card.chip and card.chip:FindFirstChildOfClass("UIGradient"))
		if ramp then
			local opts = table.clone(CHIP_SHINE) :: any
			opts.phase = card.phase
			table.insert(motionStops, UIAnim.shine({ ramp }, opts))
		end
	end
end

-- Ambient motion, held to the frames the shelf is on screen. Called by the controller from the
-- panel's setOpen; safe to call twice with the same state.
function ShopBundles.setActive(on: boolean)
	if on == animating then
		return
	end
	animating = on
	startMotion()
end

local function bindCard(root: GuiObject, pass: string, index: number)
	local title = root:FindFirstChild("Title")
	local chip = root:FindFirstChild("Buy")
	local label = chip and chip:FindFirstChild("Title", true)
	local icon = root:FindFirstChild("Icon")
	local sheen = root:FindFirstChild("Shine")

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
		ownedPlate = root:FindFirstChild("Owned") :: GuiObject?,
		label = if label and label:IsA("TextLabel") then label else nil,
		icon = if icon and icon:IsA("GuiObject") then icon else nil,
		sheen = if sheen and sheen:IsA("GuiObject") then sheen else nil,
		body = gradientsUnder(root, { "Background" }),
		rim = gradientsUnder(root, { "Outline" }),
		-- Golden-ratio spacing, the same trick the ability grid uses: two cards land far apart in the
		-- cycle instead of breathing together.
		phase = (index * 0.618) % 1,
	}
	table.insert(cards, card)

	-- The whole card is the button. A bundle is one product told over an entire tile, so the chip was
	-- never the thing being pointed at -- pressing the art and having nothing happen reads as broken.
	local hit = UIAnim.cardHit(root)
	UIAnim.bindButton(hit, {
		target = root,
		hover = CARD_MOTION.hover,
		press = CARD_MOTION.press,
		wobble = CARD_MOTION.wobble,
		card = if chip and chip:IsA("GuiObject") then chip else nil,
		-- The hover light is the SHEEN and only the sheen: `Shine` is an actual highlight, so flaring it
		-- reads, while fading `Glow` moved it off the opaque the designer drew for a change nobody sees.
		lights = if sheen and sheen:IsA("GuiObject") then { sheen } else nil,
	})
	hit.Activated:Connect(function()
		local giftTo = ShopGift.to()
		if not giftTo and owns(pass) then
			Notice.ok(NoticeConfig.fill(NoticeConfig.Say.AlreadyYours, { name = row and row.title or pass }), { icon = IconConfig.SHOP })
			return
		end
		local price = robuxFor(pass)
		if not price then
			ShopAudio.denied()
			Notice.fail(NoticeConfig.Text.BundleNotOnSale, { icon = IconConfig.LOCK })
			return
		end
		UIAnim.punch(root, 1.05)
		UiSound.play(UiSound.TICK, 0.45, 1.6)
		Telemetry.step("Purchase", "ItemViewed", { itemId = pass })
		-- A pass cannot be bought for someone else, so the gift path prompts the paired gift PRODUCT
		-- instead (ShopConfig.giftProductId); the server owns that resolution and every refusal.
		if giftTo then
			Monetization:GiftGamepass(giftTo.userId, pass)
			return
		end
		Monetization:PromptGamepass(pass)
	end)
end

function ShopBundles.bind(section: GuiObject)
	ShopBundles.setActive(false)
	table.clear(cards)
	-- Not cleared with the cards: a rebind is the shop being rebuilt, not the player un-owning a
	-- bundle, and wiping this would toast every pass they already have on the next paint.
	local index = 0
	for _, root in section:GetChildren() do
		if not root:IsA("GuiObject") then
			continue
		end
		index += 1
		local title = root:FindFirstChild("Title")
		local titled = PASS_BY_NAME[root.Name]
			or (if title and title:IsA("TextLabel") then PASS_BY_TITLE[title.Text] else nil)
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
