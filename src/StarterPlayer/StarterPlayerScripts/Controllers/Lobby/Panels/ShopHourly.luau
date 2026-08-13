--!strict
--@title: ShopHourly
--[[@description:
	The Hourly section of the shop: two authored rows of five cards -- paid skins and abilities on top,
	sprays below -- over a countdown and a paid "Refresh Now".

	Bound by ExclusiveShopController; not a lifecycle module. The shelf is the server's
	(HourlyShopService); nothing here decides what is on sale, only how it reads.

	Two currencies share one row. A skin is a dashboard product and prompts through Monetization; an
	ability or a spray is Volts and goes over the buy remote. The card says which by what its price
	wears -- Robux rides its own inline glyph, Volts wears the Volt mark.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local CatalogKinds = require(Config.CatalogKinds)
local HourlyShopConfig = require(Config.HourlyShopConfig)
local IconConfig = require(Config.IconConfig)
local RarityConfig = require(Config.RarityConfig)
local Network = require(ReplicatedStorage.Scripts.Network)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local Money = require(SharedUI:WaitForChild("Money"))
local IconBadge = require(SharedUI:WaitForChild("IconBadge"))
local AbilityCard = require(SharedUI:WaitForChild("AbilityCard"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local Telemetry = require(SharedUI:WaitForChild("Telemetry"))
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local PrizeModel = require(Controllers:WaitForChild("Rewards"):WaitForChild("PrizeModel"))
local DataController = require(Controllers:WaitForChild("DataController"))

local ShopHourly = {}

-- The authored rows, and which shelf each one paints. Named from the art rather than renamed in
-- Studio: the layout is the designer's, and a row this code cannot find is a shelf that silently
-- never binds.
local ROWS = {
	{ frame = "Kart Ability Skins", shelf = HourlyShopConfig.PAID },
	{ frame = "Kart Spray", shelf = HourlyShopConfig.SPRAYS },
}

local CARD_MOTION = { hover = 1.05, press = 0.95, wobble = 5 }
local REFRESH_MOTION = { hover = 1.08, press = 0.92, wobble = 7 }
-- A card that has just been replaced rises into place. Staggered along the row so a reset reads as the
-- shelf turning over rather than as ten things blinking at once.
local DEAL_STAGGER = 0.05
local DEAL_LIFT = 18
local DIM = 0.5 -- unaffordable, or already owned

type Card = {
	frame: GuiObject,
	name: TextLabel?,
	rarity: TextLabel?,
	icon: ImageLabel?,
	glyph: TextLabel?,
	price: TextLabel?,
	button: GuiButton?,
	glow: GuiObject?, -- the card's own halo, behind the body
	buyGlow: GuiObject?, -- the light on the buy plate, which is what hover drives
	gradients: { UIGradient },
	offer: any,
	owned: boolean,
}
type Row = { shelf: string, cards: { Card } }

local rows: { Row } = {}
local countdown: TextLabel? = nil
local refreshButton: GuiButton? = nil
local refreshPrice: TextLabel? = nil
local refreshRoot: GuiObject? = nil
local shelf: any = nil
local resetsAt = 0
local clockStop: (() -> ())? = nil
local bound = false

local function guiChildren(parent: Instance): { GuiObject }
	local out: { GuiObject } = {}
	for _, c in parent:GetChildren() do
		if c:IsA("GuiObject") then
			table.insert(out, c)
		end
	end
	return out
end

-- Whether the local player already has it. Read off the same owned-field the server writes, so an
-- OWNED card and a refused buy can never disagree.
local function ownsOffer(offer: any): boolean
	local kind = CatalogKinds.Kinds[offer.kind]
	if not kind then
		return false
	end
	local owned = DataController:Get(kind.ownedField)
	if type(owned) ~= "table" then
		return false
	end
	for _, id in owned do
		if id == offer.id then
			return true
		end
	end
	return false
end

local function clockText(seconds: number): string
	local s = math.max(0, math.floor(seconds))
	return string.format("%02d:%02d", s // 60, s % 60)
end

-- What the buy chip says. Three states in ONE label, because the art has one: a price, OWNED, or the
-- dash that means the shelf hasn't answered yet. A separate owned plate would need art that isn't there.
local function paintPrice(card: Card)
	local label = card.price
	if not label then
		return
	end
	local offer = card.offer
	if not offer then
		IconBadge.prefix(label, nil, nil, "—")
		return
	end
	if card.owned then
		IconBadge.prefix(label, nil, nil, "OWNED")
	elseif offer.volts > 0 then
		IconBadge.prefix(label, IconConfig.VOLTS, IconConfig.VOLTS_GLYPH, Money.comma(offer.volts))
	else
		-- Robux rides Roblox's own inline glyph, so it needs no mark parked beside it.
		IconBadge.prefix(label, nil, nil, Money.robux(offer.robux))
	end
end

-- The tier's palette, through RarityConfig.tierRamp -- which is itself the authored sheet at
-- ReplicatedStorage.Assets.Gradients, read once at require with hand-transcribed stops as a boot
-- fallback. Asked for through the config rather than read off the folder here: reading the sheet
-- directly works, but it makes this the SECOND thing that knows where the palettes live, and the
-- fallback would not apply to it.
--
-- Deliberately NOT AbilityCard.paint, which is built for the ability tile: it looks up "Main"
-- RECURSIVELY, and on this card that finds the Buy button, so the tier landed on the buy plate and the
-- card itself never changed colour at all.

-- WHICH parts of a card wear the tier is the ART'S decision, not this file's: every UIGradient named
-- `Tier` gets the ramp, wherever it hangs. Adding the tier to a new piece of the card is renaming its
-- gradient in Studio, and needs no edit here.
--
-- Colour only. Rotation belongs to the element -- the body runs at 74, the rim at 55, the rarity word
-- at 0 -- and stamping one angle over all of them turns three deliberate looks into one.
local TIER_RAMP = "Tier"

local function paintTier(card: Card, rarity: string)
	local ramps: { UIGradient } = {}
	local tier = RarityConfig.tierRamp(rarity)
	-- Colour only. Rotation and Offset stay the ELEMENT'S -- the body runs at 74 and the rim at 55,
	-- while the sheet ships every ramp flat at 0, so copying the angle would flatten two deliberate
	-- looks into one.
	for _, node in card.frame:GetDescendants() do
		if node:IsA("UIGradient") and node.Name == TIER_RAMP then
			node.Color = tier.color
			table.insert(ramps, node)
		end
	end
	card.gradients = ramps
end

local function paintCard(card: Card, offer: any, deal: boolean, index: number)
	card.offer = offer
	if not offer then
		card.frame.Visible = false
		return
	end
	card.frame.Visible = true
	card.owned = ownsOffer(offer)

	local look = CatalogKinds.look({ kind = offer.kind, id = offer.id })
	if card.name then
		card.name.Text = look.name
	end
	if card.rarity then
		card.rarity.Text = offer.rarity
	end
	if card.icon then
		-- A spray has no image of its own -- its Pattern is a tiling wrap, anonymous at card size -- so
		-- it falls through to the authored Glyph rather than wearing whatever art the template shipped.
		local image = PrizeModel.icon({ kind = offer.kind, id = offer.id })
		card.icon.Image = image or ""
		card.icon.ImageTransparency = if image then 0 else 1
		if card.glyph then
			(card.glyph :: TextLabel).Text = look.icon or "❔"
			;(card.glyph :: TextLabel).Visible = image == nil
		end
	end
	paintPrice(card)
	paintTier(card, offer.rarity)
	UIAnim.fadeTree(card.frame, if card.owned then DIM else 0, 0.12)

	if deal then
		-- Only on a genuine turnover. Re-dealing on every repaint would make a single buy look like the
		-- whole shelf had reset.
		task.delay(index * DEAL_STAGGER, function()
			if card.frame.Parent then
				UIAnim.riseIn(card.frame, DEAL_LIFT)
			end
		end)
	end
end

local function paintShelf(deal: boolean)
	for _, row in rows do
		local list = if shelf then shelf[if row.shelf == HourlyShopConfig.SPRAYS then "sprays" else "paid"] else nil
		for i, card in row.cards do
			paintCard(card, if list then list[i] else nil, deal, i)
		end
	end
	if refreshPrice and shelf then
		IconBadge.prefix(refreshPrice, IconConfig.VOLTS, IconConfig.VOLTS_GLYPH, Money.comma(shelf.rerollCost))
	end
end

-- The payoff for a paid refresh, played only once the SERVER has taken the Volts. The icon makes one
-- full turn under a kick while the cards deal back in behind it, so the spin and the new shelf read as
-- the same event rather than two things that happened at once.
local REFRESH_SPIN = 0.45
local function playRefresh()
	UiSound.play(UiSound.TICK, 0.6, 1.2)
	if refreshRoot then
		UIAnim.punch(refreshRoot :: GuiObject, 1.16)
	end
	local icon = refreshButton and (refreshButton :: GuiButton):FindFirstChild("Icon")
	if icon and icon:IsA("GuiObject") then
		local spun = icon :: GuiObject
		local from = spun.Rotation
		local t0 = os.clock()
		task.spawn(function()
			while true do
				local a = (os.clock() - t0) / REFRESH_SPIN
				if a >= 1 then
					break
				end
				-- Eased out, so it arrives rather than stopping dead on the last frame.
				spun.Rotation = from + 360 * (1 - (1 - a) ^ 3)
				task.wait()
			end
			spun.Rotation = from
		end)
	end
end

local function pressCard(card: Card)
	local offer = card.offer
	if not offer then
		return
	end
	UIAnim.punch(card.frame, 1.08)
	UiSound.play(UiSound.TICK, 0.45, 1.6)
	if card.owned then
		return Notice.ok("Already yours", `You already own {CatalogKinds.look({ kind = offer.kind, id = offer.id }).name}.`)
	end
	if offer.volts > 0 then
		Network:FireServer("HourlyBuyRequest", (card :: any).row, (card :: any).slot)
		return
	end
	-- Robux: a dashboard product, prompted straight rather than round-tripped through a remote that
	-- could only tell the client to prompt it anyway.
	Telemetry.step("Purchase", "ItemViewed", { itemId = offer.id })
	Monetization:PromptCatalog(offer.kind, offer.id)
end

local function bindCard(frame: GuiObject, rowShelf: string, slot: number): Card
	local buy = frame:FindFirstChild("Buy")
	local icon = frame:FindFirstChild("Icon")
	local card: Card = {
		frame = frame,
		glow = frame:FindFirstChild("Glow") :: GuiObject?,
		name = frame:FindFirstChild("Name") :: TextLabel?,
		rarity = frame:FindFirstChild("Rarity") :: TextLabel?,
		icon = icon :: ImageLabel?,
		glyph = icon and icon:FindFirstChild("Glyph") :: TextLabel?,
		price = buy and buy:FindFirstChild("Title") :: TextLabel?,
		button = buy and buy:FindFirstChild("Main") :: GuiButton?,
		buyGlow = buy and buy:FindFirstChild("Glow") :: GuiObject?,
		gradients = {},
		offer = nil,
		owned = false,
	} :: any
	;(card :: any).row = rowShelf
	;(card :: any).slot = slot

	if card.button then
		UIAnim.bindButton(card.button, {
			target = frame,
			hover = CARD_MOTION.hover,
			press = CARD_MOTION.press,
			wobble = CARD_MOTION.wobble,
			lights = if card.buyGlow then { card.buyGlow } else nil,
		})
		card.button.Activated:Connect(function()
			pressCard(card)
		end)
	end
	return card
end

function ShopHourly.bind(section: GuiObject)
	table.clear(rows)
	local main = section:FindFirstChild("Main")
	if not main then
		warn("[ShopHourly] the Hourly section has no Main; the shelf will not bind")
		return
	end
	for _, spec in ROWS do
		local frame = main:FindFirstChild(spec.frame)
		if not frame then
			warn(`[ShopHourly] row "{spec.frame}" is missing from the art; that shelf stays empty`)
			continue
		end
		local cards: { Card } = {}
		for slot, child in guiChildren(frame) do
			table.insert(cards, bindCard(child, spec.shelf, slot))
		end
		table.insert(rows, { shelf = spec.shelf, cards = cards })
	end

	local timer = section:FindFirstChild("Timer")
	countdown = timer and timer:FindFirstChild("Countdown") :: TextLabel?
	refreshRoot = section:FindFirstChild("RefreshNow") :: GuiObject?
	local restock = refreshRoot and refreshRoot:FindFirstChild("Restock")
	if restock then
		refreshButton = restock :: GuiButton
		refreshPrice = restock:FindFirstChild("Price") :: TextLabel?
		UIAnim.bindButton(refreshButton :: GuiButton, {
			target = restock :: GuiObject,
			hover = REFRESH_MOTION.hover,
			press = REFRESH_MOTION.press,
			wobble = REFRESH_MOTION.wobble,
		})
		;(refreshButton :: GuiButton).Activated:Connect(function()
			-- The press reacts immediately and the SHELF reacts when the server answers. Splitting them
			-- is what stops a refused reroll (not enough Volts) from having already played the payoff.
			UIAnim.punch(restock :: GuiObject, 1.12)
			UiSound.play(UiSound.TICK, 0.5, 1.4)
			Network:FireServer("HourlyRerollRequest")
		end)
	end

	if not bound then
		bound = true
		Network.OnClientEvent("HourlyShelfUpdate"):Connect(function(payload)
			shelf = payload
			resetsAt = payload.resetsAt
			paintShelf(true)
		end)
		Network.OnClientEvent("HourlyShopResult"):Connect(function(ok, action, id, reason)
			if ok then
				if action == "reroll" then
					playRefresh()
				end
				return
			end
			if action == "reroll" then
				-- The button squashes rather than swells: a rejected press has to read differently from
				-- an accepted one, and the toast alone arrives after the eye has left the button.
				if refreshRoot then
					UIAnim.punch(refreshRoot :: GuiObject, 0.94)
				end
				return Notice.fail("Can't refresh", if reason == "not-enough-volts" then "Not enough Volts." else reason)
			end
			Notice.fail("Can't buy that", reason)
		end)
	end
	paintShelf(false)
end

-- Asked for on OPEN rather than at bind: the shelf is per player and can have moved on while the shop
-- was closed, and a stale row is worse than a blank one for the frame it takes to answer.
function ShopHourly.refresh()
	task.spawn(function()
		local answer = Network:InvokeServer("HourlyShelf")
		if type(answer) == "table" then
			shelf = answer
			resetsAt = answer.resetsAt
			paintShelf(true)
		end
	end)
end

-- Volts moved, so what a player can afford moved with it.
function ShopHourly.refreshAffordability(volts: number)
	for _, row in rows do
		for _, card in row.cards do
			local offer = card.offer
			if offer and not card.owned and offer.volts > 0 then
				UIAnim.fadeTree(card.frame, if volts >= offer.volts then 0 else DIM, 0.12)
			end
		end
	end
	if refreshRoot and shelf then
		UIAnim.fadeTree(refreshRoot, if volts >= shelf.rerollCost then 0 else DIM, 0.12)
	end
end

-- The countdown and the card shimmer, held to the frames the section is on screen. Same contract as
-- ShopWheels.setActive: safe to call twice with the same state.
function ShopHourly.setActive(on: boolean)
	if clockStop then
		clockStop()
		clockStop = nil
	end
	if not on then
		return
	end
	local stops: { () -> () } = {}
	for _, row in rows do
		for i, card in row.cards do
			if #card.gradients > 0 then
				table.insert(stops, UIAnim.shine(card.gradients, { phase = AbilityCard.phaseFor(i) }))
			end
		end
	end
	local alive = true
	task.spawn(function()
		while alive do
			if countdown then
				(countdown :: TextLabel).Text = clockText(resetsAt - os.time())
			end
			task.wait(1)
		end
	end)
	clockStop = function()
		alive = false
		for _, stop in stops do
			stop()
		end
	end
end

return ShopHourly
