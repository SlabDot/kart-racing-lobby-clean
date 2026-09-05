--!strict
--@title: ShopLimited
--[[@description:
	The Limited shelf: the finite kart skins (a KartSkinConfig row carrying `Limited`), one authored
	card each. Robux only, because a Volts price would let the shelf economy drain a supply that never
	comes back -- see docs/skins.md.

	The remaining count is LimitedStock's and is advisory: it moves on other servers between pushes, so
	the card greys the press and the SERVER refuses the last copy. Bound by ExclusiveShopController;
	not a lifecycle module.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local IconConfig = require(ReplicatedStorage.Config.IconConfig)
local KartSkinConfig = require(ReplicatedStorage.Config.KartSkinConfig)
local NoticeConfig = require(ReplicatedStorage.Config.NoticeConfig)
local StockText = require(ReplicatedStorage.Config.StockText)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local Money = require(SharedUI:WaitForChild("Money"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local Telemetry = require(SharedUI:WaitForChild("Telemetry"))
local LimitedStock = require(SharedUI:WaitForChild("LimitedStock"))
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local DataController = require(Controllers:WaitForChild("DataController"))
local ShopAudio = require(script.Parent:WaitForChild("ShopAudio"))
local ShopGift = require(script.Parent:WaitForChild("ShopGift"))

local ShopLimited = {}

local KIND = "ModelSkins"
-- STUDIO CONTRACT. The card is a bundle card with two extra lines, so the two names that would
-- otherwise collide with the ones it already had (`Amount`, `Title`) are the two this owns.
local STOCK_LABEL = "Left" -- "137/250 LEFT", or SOLD OUT
local BADGE = "Limited" -- the corner flash; authored copy, never written here
-- Which skin a card sells, when the shelf grows past one row and the order stops being the answer.
local SKIN_ATTR = "Skin"

local CARD_MOTION = { hover = 1.04, press = 0.97, wobble = 2 }
local BODY_SHINE = { amount = 0.26, period = 3.6 }
local RIM_SWIRL = { arc = 30, period = 5.3 }
local ICON_BOB = { rise = 0.02, period = 2.1, tilt = 5 }
local SHEEN_PULSE, SHEEN_PERIOD = 1.05, 2.7
local CHIP_GLEAM_GAP = 3.4
-- Shared with ShopBundles and ShopHourly, so "already yours" greys the same everywhere.
local OWNED_TINT = Color3.fromRGB(122, 123, 123)
local WHITE = Color3.new(1, 1, 1)

type Card = {
	root: GuiObject,
	skinId: string,
	chip: GuiObject?,
	ownedPlate: GuiObject?,
	price: TextLabel?,
	stock: TextLabel?,
	icon: GuiObject?,
	sheen: GuiObject?,
	body: { UIGradient },
	rim: { UIGradient },
	phase: number,
}

local cards: { Card } = {}
local motionStops: { () -> () } = {}
local animating = false
local following = false

local function owns(skinId: string): boolean
	local owned = DataController:Get("OwnedKartModelSkins")
	if type(owned) == "table" then
		for _, id in owned do
			if id == skinId then
				return true
			end
		end
	end
	return false
end

local function gradientsUnder(root: GuiObject, names: { string }): { UIGradient }
	local out: { UIGradient } = {}
	for _, name in names do
		local node = root:FindFirstChild(name)
		local gradient = node and node:FindFirstChildOfClass("UIGradient")
		if gradient then
			table.insert(out, gradient)
		end
		local inner = node and node:FindFirstChild("Inner")
		local innerGradient = inner and inner:FindFirstChildOfClass("UIGradient")
		if innerGradient then
			table.insert(out, innerGradient)
		end
	end
	return out
end

local startMotion: () -> ()

function ShopLimited.refresh()
	local gifting = ShopGift.active()
	local known = DataController:IsReady()
	for _, card in cards do
		local owned = known and owns(card.skinId) and not gifting
		local total = KartSkinConfig.limitOf(card.skinId)
		local left = LimitedStock.remaining(card.skinId)
		local goneForGood = left ~= nil and left <= 0
		local stock, chip, plate, icon, price = card.stock, card.chip, card.ownedPlate, card.icon, card.price
		if stock then
			-- Painted from the count the server last pushed. Until one arrives there is no honest
			-- number to draw, so the line says what the item IS rather than inventing a remainder.
			stock.Text = if left and total
				then StockText.limitedRatio(left, total)
				elseif total then StockText.limitedTotal(total)
				else ""
		end
		if chip then
			chip.Visible = not owned
		end
		if plate then
			plate.Visible = owned
		end
		if icon and icon:IsA("ImageLabel") then
			icon.ImageColor3 = if owned or goneForGood then OWNED_TINT else WHITE
		end
		if price and not owned then
			local robux = Monetization.robuxFor(KIND, card.skinId)
			price.Text = if goneForGood
				then StockText.SOLD_OUT
				elseif robux then Money.robux(robux)
				else "SOON"
		end
	end
	task.defer(startMotion)
end

-- A sold-out card sits still for the same reason an owned bundle does: the motion is there to pull the
-- eye toward something that can be bought, and there is nothing left to sell.
function startMotion()
	for _, stop in motionStops do
		stop()
	end
	table.clear(motionStops)
	if not animating then
		return
	end
	for _, card in cards do
		if owns(card.skinId) or LimitedStock.isSoldOut(card.skinId) then
			continue
		end
		local shine = { amount = BODY_SHINE.amount, period = BODY_SHINE.period, phase = card.phase }
		table.insert(motionStops, UIAnim.shine(card.body, shine))
		table.insert(motionStops, UIAnim.shine(card.rim, shine))
		table.insert(motionStops, UIAnim.swirl(card.rim, { arc = RIM_SWIRL.arc, period = RIM_SWIRL.period, phase = card.phase }))
		if card.icon then
			local opts = table.clone(ICON_BOB) :: any
			opts.phase = card.phase
			table.insert(motionStops, UIAnim.bob(card.icon, opts))
		end
		if card.sheen then
			table.insert(motionStops, UIAnim.pulse(card.sheen, SHEEN_PULSE, SHEEN_PERIOD))
		end
		local stopGleam = UIAnim.gleam(card.price, { gap = CHIP_GLEAM_GAP, delay = card.phase * 2 })
		table.insert(motionStops, stopGleam)
	end
end

function ShopLimited.setActive(on: boolean)
	if on == animating then
		return
	end
	animating = on
	startMotion()
end

-- THE BUY, card or no card: the training podium's pad prompts the same purchase with no shelf in
-- between (the room you came to drive in is a bad place to open a full-screen shop, which is the same
-- call the golden wheels make). Every refusal is worded here, so the two surfaces cannot disagree.
function ShopLimited.buy(skinId: string)
	local skin = KartSkinConfig.findSkin(skinId)
	local name = if skin then skin.Name else skinId
	local giftTo = ShopGift.to()
	if not giftTo and owns(skinId) then
		Notice.ok(NoticeConfig.fill(NoticeConfig.Say.AlreadyYours, { name = name }), { icon = IconConfig.SHOP })
		return
	end
	-- Advisory, and deliberately still asked: the server refuses the last copy itself, but offering a
	-- prompt for something already gone is a Robux dialog that can only end in a refund.
	if LimitedStock.isSoldOut(skinId) then
		ShopAudio.denied()
		Notice.fail(NoticeConfig.Text.LimitedGone, { icon = IconConfig.LOCK })
		return
	end
	if not Monetization.robuxFor(KIND, skinId) then
		ShopAudio.denied()
		Notice.fail(NoticeConfig.Text.BundleNotOnSale, { icon = IconConfig.LOCK })
		return
	end
	UiSound.play(UiSound.TICK, 0.45, 1.6)
	Telemetry.step("Purchase", "ItemViewed", { itemId = skinId })
	if giftTo then
		Monetization:GiftCatalog(giftTo.userId, KIND, skinId)
		return
	end
	Monetization:PromptCatalog(KIND, skinId)
end

-- The only limited skin there is, for a surface that shows one without being told which.
function ShopLimited.firstId(): string?
	return KartSkinConfig.limitedIds()[1]
end

local function press(card: Card)
	UIAnim.punch(card.root, 1.05)
	ShopLimited.buy(card.skinId)
end

local function bindCard(root: GuiObject, skinId: string, index: number)
	local skin = KartSkinConfig.findSkin(skinId)
	local chip = root:FindFirstChild("Buy")
	local price = chip and chip:FindFirstChild("Title", true)
	local icon = root:FindFirstChild("Icon")
	local sheen = root:FindFirstChild("Shine")
	local stock = root:FindFirstChild(STOCK_LABEL)
	local title = root:FindFirstChild("Title")
	local blurb = root:FindFirstChild("Amount")

	if skin then
		-- The config owns the words; the art is only where they are drawn.
		if title and title:IsA("TextLabel") then
			title.Text = skin.Name
		end
		-- Both optional on a skin row, and an absent one keeps the authored copy rather than blanking
		-- the card: a row with no blurb is not a row that wants an empty line.
		if blurb and blurb:IsA("TextLabel") and skin.Description then
			blurb.Text = skin.Description
		end
		if icon and icon:IsA("ImageLabel") and skin.Icon then
			icon.Image = skin.Icon
		end
	else
		warn(`[ShopLimited] no KartSkinConfig row for {skinId}; its card cannot be bought`)
	end
	if not root:FindFirstChild(BADGE) then
		warn(`[ShopLimited] card {root.Name} has no {BADGE} flash; it reads as an ordinary skin`)
	end

	local card: Card = {
		root = root,
		skinId = skinId,
		chip = if chip and chip:IsA("GuiObject") then chip else nil,
		ownedPlate = root:FindFirstChild("Owned") :: GuiObject?,
		price = if price and price:IsA("TextLabel") then price else nil,
		stock = if stock and stock:IsA("TextLabel") then stock else nil,
		icon = if icon and icon:IsA("GuiObject") then icon else nil,
		sheen = if sheen and sheen:IsA("GuiObject") then sheen else nil,
		body = gradientsUnder(root, { "Background" }),
		rim = gradientsUnder(root, { "Outline" }),
		phase = (index * 0.618) % 1,
	}
	table.insert(cards, card)

	local hit = UIAnim.cardHit(root)
	UIAnim.bindButton(hit, {
		target = root,
		hover = CARD_MOTION.hover,
		press = CARD_MOTION.press,
		wobble = CARD_MOTION.wobble,
		card = card.chip,
		lights = if card.sheen then { card.sheen :: GuiObject } else nil,
	})
	hit.Activated:Connect(function()
		press(card)
	end)
end

function ShopLimited.bind(section: GuiObject)
	ShopLimited.setActive(false)
	table.clear(cards)
	local ids = KartSkinConfig.limitedIds()
	local index = 0
	for _, root in section:GetChildren() do
		if not root:IsA("GuiObject") then
			continue
		end
		index += 1
		local pinned = root:GetAttribute(SKIN_ATTR)
		local skinId = if type(pinned) == "string" then pinned :: string else ids[index]
		if not skinId then
			-- More cards than limited skins: the shelf is authored for a drop that hasn't been written
			-- yet, and an empty card is worse than no card.
			root.Visible = false
			continue
		end
		root.Visible = true
		bindCard(root, skinId, index)
	end
	if #ids > index then
		warn(`[ShopLimited] {#ids} limited skins but only {index} authored cards; the rest are unreachable`)
	end
	if not following then
		following = true
		LimitedStock.onChange(ShopLimited.refresh)
	end
	ShopLimited.refresh()
end

return ShopLimited
