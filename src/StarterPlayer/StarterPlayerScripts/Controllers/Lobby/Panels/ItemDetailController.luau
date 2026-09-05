--@title: ItemDetailController
--[[@description: The item close-up that opens when a BackpackController slot is clicked: the authored
	StarterGui.ModalUI.GiftingFrame, filled with the item's name, glyph + owned count, blurb, and its
	TWO actions. The art has two buttons, so each one plays a role the item decides: left is View (a
	crate's drop table, over in ChancesController) or Gift (off to GiftPickerController), right is
	Open / Unlock / Use / Sell. A spare copy (Config/TokenConfig) is the pair the whole thing exists for --
	GIFT and USE. Layers OVER the backpack rather than replacing it (its own MenuManager id, not the
	"panel" group), so closing it returns to the grid.

	Opened through `OpenForGift` it is instead the confirmation for a gift whose recipient is already
	known (the backpack in gift mode): the left button stands down and the right one sends it by name.

	Layout lives in Studio; this fills + wires it. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local ItemConfig = require(Config.ItemConfig)
local TokenConfig = require(Config.TokenConfig)
local ItemShopConfig = require(Config.ItemShopConfig)
local CatalogKinds = require(Config.CatalogKinds)
local NoticeConfig = require(Config.NoticeConfig)
local IconConfig = require(Config.IconConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local GiftPickerController = require(script.Parent.GiftPickerController)
local ChancesController = require(script.Parent.ChancesController)
local GarageData = require(Controllers:WaitForChild("Lobby"):WaitForChild("Garage"):WaitForChild("GarageData"))
local SprayPreview = require(Controllers:WaitForChild("Lobby"):WaitForChild("Garage"):WaitForChild("SprayPreview"))
local CurrencyHud = require(Controllers:WaitForChild("Lobby"):WaitForChild("Hud"):WaitForChild("CurrencyHudController"))
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local Money = require(SharedUI:WaitForChild("Money"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local UI = require(SharedUI:WaitForChild("UI"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local ShadowText = require(SharedUI:WaitForChild("ShadowText"))
local RentalBadge = require(SharedUI:WaitForChild("RentalBadge"))
local IconBadge = require(SharedUI:WaitForChild("IconBadge"))
local RarityPaint = require(SharedUI:WaitForChild("RarityPaint"))
local RarityText = require(SharedUI:WaitForChild("RarityText"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local RewardNotice = require(SharedUI:WaitForChild("RewardNotice"))

local ItemDetailController = {}

-- What SprayPreview names the viewport it builds, so a card switching off a spray can clear it.
local SPRAY_VIEWPORT = "SprayViewport"

local MENU_ID = "ItemDetail"

-- The layer stack inside ModalUI, which sits over LobbyUI (where the backpack is): this card dims the
-- grid it opened from, Chances dims this card, and the gift picker (55/56) stays over both. Sibling
-- ZIndex, so these only have to beat each other.
local SCRIM_Z, CARD_Z = 45, 46
-- Roblox cannot blur a GUI -- only the 3D world -- so "push the backpack back" is a scrim.
local SCRIM_COLOR = Color3.fromRGB(8, 9, 14)
local SCRIM_ALPHA = 0.45

local panel: Frame?
local scrim: Frame?
local titleLabel: TextLabel?
local glyphLabel: TextLabel?
local countLabel: TextLabel?
local descLabel: TextLabel?
local frameStroke: UIStroke?

local iconFrame: GuiObject?
-- The card's tier art: the plate's own ramp and its rim's, both authored NAMED for a rarity (the sheet
-- ships one sample card, so they carry whichever tier that card was drawn as).
local tierArt: { UIGradient } = {}
-- The plate's tiled watermark. The card shows the item's own icon through it; the authored texture is
-- what a spray -- which has no picture, only a can -- falls back to.
local bodyPlate: ImageLabel?
local bodyHome: string?
-- The authored row is TWO buttons, and what each one does depends on what is being shown: the left
-- slot is View on a crate and Gift on anything giftable, the right slot is Open / Use / Sell, or the
-- confirmation in gift mode. Roles rather than named buttons, because the art has exactly two and a
-- token needs GIFT and USE standing side by side.
local leftBtn: GuiButton?
local rightBtn: GuiButton?
local leftRole: string?
local rightRole: string?

local currentId: string? -- the item being shown; nil while closed

-- Gift mode: opened from a player (the leaderboard card's Send Gift) rather than from the backpack,
-- so the recipient is already known and the card is a confirmation. The whole card becomes that one
-- question -- View and Use stand down, so a crate meant as a present can't be opened by a misclick.
local recipient: { userId: number, name: string }? = nil
local onGifted: (() -> ())? = nil

local setText = ShadowText.set

-- Dims whatever the card opened over, and swallows the presses aimed at it: a stray click on a
-- backpack slot behind the card must not swap the item out from under you. A SIBLING of the card,
-- because it has to cover the whole screen and the card is a small centred thing.
local function ensureScrim(under: Instance): Frame
	local existing = under:FindFirstChild("ItemScrim")
	if existing and existing:IsA("Frame") then
		return existing
	end
	local f = Instance.new("Frame")
	f.Name = "ItemScrim"
	f.Size = UDim2.fromScale(1, 1)
	f.BackgroundColor3 = SCRIM_COLOR
	f.BackgroundTransparency = SCRIM_ALPHA
	f.BorderSizePixel = 0
	f.Visible = false
	f.ZIndex = SCRIM_Z
	f.Parent = under
	return f
end

local function countOf(itemId: string): number
	local inv = DataController:Get("Inventory")
	return if type(inv) == "table" then tonumber(inv[itemId]) or 0 else 0
end

-- Fallback only, for art that draws every chip alike: how far an unpicked one sits below its authored
-- look. The real answer is the two ramps below.
local CHIP_DIM = 0.55

type Chip = { button: GuiButton, qty: number }
-- A chip's two looks, read off the art rather than typed here: the ramp on its plate and the one on
-- its number. GREEN IS SELECTED -- the designer draws one chip picked (green plate, green-tailed
-- number) and the rest resting (grey), so retuning either state is a gradient edit in Studio.
type ChipLook = { bg: ColorSequence, bgRotation: number, title: ColorSequence?, titleRotation: number? }

local chipHolder: GuiObject?
local chips: { Chip } = {}
local restLook: ChipLook?
local pickedLook: ChipLook?
local openQty = 1

local function chipGradients(button: GuiButton): (UIGradient?, UIGradient?)
	local plate = button:FindFirstChild("Background")
	local number = button:FindFirstChild("Title")
	return
		if plate then plate:FindFirstChildOfClass("UIGradient") else nil,
		if number then number:FindFirstChildOfClass("UIGradient") else nil
end

local function lookOf(button: GuiButton): ChipLook?
	local plate, number = chipGradients(button)
	if not plate then
		return nil
	end
	return {
		bg = plate.Color,
		bgRotation = plate.Rotation,
		title = if number then number.Color else nil,
		titleRotation = if number then number.Rotation else nil,
	}
end

local function rampKey(gradient: UIGradient?): string
	if not gradient then
		return ""
	end
	local parts = {}
	for _, stop in gradient.Color.Keypoints do
		table.insert(parts, string.format("%.2f:%.3f,%.3f,%.3f", stop.Time, stop.Value.R, stop.Value.G, stop.Value.B))
	end
	return table.concat(parts, "|")
end

-- Which look is which is decided by COUNT, not by colour or by chip name: most chips are drawn
-- resting and one is drawn picked, so the odd one out is the selected state. That way moving the green
-- onto another chip -- or repainting it a different colour entirely -- costs nothing here.
local function learnChipLooks()
	local seen: { [string]: { count: number, look: ChipLook } } = {}
	for _, chip in chips do
		local plate = (chipGradients(chip.button))
		local key = rampKey(plate)
		local entry = seen[key]
		if entry then
			entry.count += 1
		else
			local look = lookOf(chip.button)
			if look then
				seen[key] = { count = 1, look = look }
			end
		end
	end
	local most
	for _, entry in seen do
		if not most or entry.count > most.count then
			most = entry
		end
	end
	local least
	for _, entry in seen do
		if entry ~= most and (not least or entry.count < least.count) then
			least = entry
		end
	end
	restLook = if most then most.look else nil
	pickedLook = if least then least.look else nil
end

local function wearLook(button: GuiButton, look: ChipLook)
	local plate, number = chipGradients(button)
	if plate then
		plate.Color = look.bg
		plate.Rotation = look.bgRotation
	end
	if number and look.title then
		number.Color = look.title
		number.Rotation = look.titleRotation or number.Rotation
	end
end

local function paintChips()
	for _, chip in chips do
		local picked = chip.qty == openQty
		if restLook and pickedLook then
			wearLook(chip.button, if picked then pickedLook :: ChipLook else restLook :: ChipLook)
		else
			UIAnim.fadeTree(chip.button, if picked then 0 else CHIP_DIM)
		end
	end
end

-- A chip is offered only once you HOLD that many: "open 10" on a stack of three is a button whose
-- only outcome is a refusal from the server.
-- And a row with one chip left is not a choice: at a stack of two only "1" survives the rule above, so
-- the whole row stands down and OPEN alone answers for it.
local function refreshChips(owned: number, on: boolean)
	local affordable = 1
	local offered = 0
	for _, chip in chips do
		chip.button.Visible = on and owned >= chip.qty
		if chip.qty <= owned then
			offered += 1
			if chip.qty > affordable then
				affordable = chip.qty
			end
		end
	end
	if chipHolder then
		chipHolder.Visible = on and offered > 1
	end
	if not (on and offered > 1) then
		openQty = 1
		return
	end
	-- Opening or selling the stack down can strand the pick above what is left; it drops to the biggest
	-- chip still covered rather than silently asking for more than the player has.
	if openQty > owned then
		openQty = affordable
	end
	paintChips()
end

-- Refresh every label from the current item + owned count. Called on open and whenever the count
-- changes while open.
local function refresh()
	local id = currentId
	if not (id and panel) then
		return
	end
	local item = ItemConfig.get(id)
	if not item then
		return
	end
	local qty = countOf(id)

	-- Real art wins over the emoji, and hides it: the authored Icon and the Glyph sit on top of each
	-- other, so leaving the glyph up draws a 📦 across the middle of the wheel. A spray has
	-- neither: it shows as the can, and the flat slot underneath would print through it.
	local token = TokenConfig.parse(id)
	-- The clock over the icon says how long a rental runs, so the name is just the name.
	setText(titleLabel, TokenConfig.untimed(item.name, if token then token.seconds else nil))
	local spray = if token and token.kind == "Paints" then token.id else nil
	-- A DEAD SPARE: you own the thing it stands for, so it can never be redeemed (the server refuses
	-- it) and the card would otherwise offer a Use that only ever fails. It sells instead.
	local dead = token ~= nil and GarageData.spareIsDead(token.kind, token.id)
	local payout = if token then TokenConfig.sellValue(id) else math.floor(item.value * ItemShopConfig.SellRate)
	local art = iconFrame and iconFrame:FindFirstChild("Icon") :: ImageLabel?
	if art and spray then
		art.Visible = true
		art.ImageTransparency = 1
		SprayPreview.mount(art, spray)
		SprayPreview.setSpin(art, true)
	elseif art then
		local can = art:FindFirstChild(SPRAY_VIEWPORT) -- the card is reused; the last item's can is not this one's
		if can then
			can:Destroy()
		end
		art.ImageTransparency = 0
		art.Image = item.image or ""
		art.Visible = item.image ~= nil
	end
	if art then
		-- The length on a rental, PERM on a spare: the badge is what says which of the two this is, and
		-- it is the reason neither the name nor the button repeats the duration.
		RentalBadge.apply(art, if token then token.seconds or RentalBadge.PERM else nil)
	end
	setText(glyphLabel, if item.image or spray then "" else item.icon)
	setText(descLabel, if dead
		then `You already own this. Sell it for {Money.comma(payout)} Volts, or gift it to someone.`
		else item.desc)
	if countLabel then
		countLabel.Text = "×" .. qty
		countLabel.Visible = qty > 1
	end
	if frameStroke then
		frameStroke.Color = ItemConfig.rarityColor(item.rarity)
	end
	-- The gradient IS handed over, not the node: passing the plate would whiten it, and the card's body
	-- is authored dark on purpose -- the ramp is meant to bloom through it, not replace it. Every one of
	-- these scrolls its tier's stops on the shared rail, so the card reads as lit rather than printed.
	for _, gradient in tierArt do
		RarityPaint.ramp(gradient, item.rarity, { keepAngle = true })
	end
	-- The name is the one gradient that runs FLAT: it is text, and a raked ramp crosses a short word
	-- diagonally instead of reading as the tier (RarityText).
	RarityText.paint(titleLabel, item.rarity)
	if bodyPlate then
		(bodyPlate :: ImageLabel).Image = item.image or bodyHome or ""
	end

	local isCrate = item.kind == "crate"
	local gifting = recipient ~= nil

	-- A crate keeps View over Gift: the drop table is what you open the card for, and a crate is still
	-- giftable from the player side (Send Gift on their card). Everything else that CAN be handed over
	-- leads with Gift, which is what makes a spare copy a trade.
	leftRole = if gifting then nil elseif isCrate then "view" elseif ItemConfig.giftable(id) then "gift" else nil
	rightRole = if gifting then "gift-to"
		elseif isCrate then "open"
		elseif dead and payout > 0 then "sell"
		elseif item.kind == "consumable" or item.kind == "token" then "use"
		else "sell"

	if leftBtn then
		leftBtn.Visible = leftRole ~= nil
		-- The button's OWN label, not the button: ShadowText writes every text-bearing descendant, and
		-- the bulk chips live inside the right one — handing it the button stamps "OPEN" over 1/3/5/10.
		setText(leftBtn:FindFirstChild("Title"), if leftRole == "view" then "View" else "Gift")
	end
	if rightBtn then
		rightBtn.Visible = true
		-- The payout wears the real bolt, parked against the digits by IconBadge -- the emoji renders as
		-- the system's own drawing, which is a different yellow from the one the wallet uses. Every
		-- other word goes through the same call with no image, so switching roles clears the mark.
		local word = if rightRole == "open" then "Open"
			elseif rightRole == "use" then "Use"
			elseif rightRole == "gift-to" then `Gift to {(recipient :: any).name}`
			else `Sell +{Money.comma(payout)}`
		local selling = rightRole == "sell"
		local title = rightBtn:FindFirstChild("Title") :: TextLabel?
		IconBadge.suffix(
			title,
			if selling then IconConfig.VOLTS else nil,
			if selling then IconConfig.VOLTS_GLYPH else nil,
			word
		)
	end
	refreshChips(qty, rightRole == "open")
end

-- THE BUTTON THAT DOES THE THING, for the onboarding guide: the card is where its wheel beat ends, and
-- Open is the press it is asking for. nil unless this exact item's card is up, so the icon can never
-- be parked on a card that has moved on to something else.
function ItemDetailController.actionNode(itemId: string): GuiObject?
	if currentId ~= itemId or not MenuManager.isOpen(MENU_ID) then
		return nil
	end
	local btn = rightBtn
	return if btn and btn.Visible and btn.Parent then btn else nil
end

function ItemDetailController.Open(itemId: string)
	if not ItemConfig.get(itemId) then
		return
	end
	currentId = itemId
	recipient, onGifted = nil, nil
	MenuManager.open(MENU_ID)
end

-- Confirm-and-send for a recipient chosen first. `sent` is how the caller (the backpack in gift mode)
-- learns the job is done — this card can't require it back without a cycle.
function ItemDetailController.OpenForGift(itemId: string, userId: number, name: string, sent: (() -> ())?)
	if not (ItemConfig.giftable(itemId) and userId > 0) then
		return
	end
	currentId = itemId
	recipient, onGifted = { userId = userId, name = name }, sent
	MenuManager.open(MENU_ID)
end

function ItemDetailController:Init()
	local found = UI.wait("GiftingFrame", 10)
	if not (found and found:IsA("Frame")) then
		warn("[ItemDetail] ModalUI.GiftingFrame missing; the item close-up is disabled")
		return
	end
	panel = found :: Frame
	panel.Visible = false
	panel.ZIndex = CARD_Z
	scrim = ensureScrim(panel.Parent :: Instance)

	local iconHolder = panel:FindFirstChild("IconHolder")
	iconFrame = if iconHolder and iconHolder:IsA("GuiObject") then iconHolder :: GuiObject else nil
	titleLabel = panel:FindFirstChild("GifterName") :: TextLabel?
	glyphLabel = if iconHolder then iconHolder:FindFirstChild("Glyph") :: TextLabel? else nil
	countLabel = if iconHolder then iconHolder:FindFirstChild("Count") :: TextLabel? else nil
	descLabel = panel:FindFirstChild("Desc") :: TextLabel?
	frameStroke = panel:FindFirstChildOfClass("UIStroke")

	-- The drop table moved out to the Chances modal; the authored frame it used to fill would otherwise
	-- sit over the card as an empty box.
	local contents = panel:FindFirstChild("Contents")
	if contents and contents:IsA("GuiObject") then
		contents.Visible = false
	end

	-- The card's own plate: authored (rounded, both strokes, ZIndex -1 so it sits under everything else
	-- in the card) and shipped hidden, which left the icon and the buttons floating on the world. Owned
	-- here rather than left to the art for the same reason `Contents` is -- a re-import ships it false
	-- again, and the only symptom is a card with no box behind it.
	local plate = panel:FindFirstChild("Background")
	if plate and plate:IsA("GuiObject") then
		plate.Visible = true
		local body = plate:FindFirstChild("Body")
		bodyPlate = if body and body:IsA("ImageLabel") then body else nil
		bodyHome = if bodyPlate then (bodyPlate :: ImageLabel).Image else nil
		for _, node in plate:GetDescendants() do
			if node:IsA("UIGradient") and ItemConfig.Rarities[node.Name] then
				table.insert(tierArt, node)
			end
		end
	end

	local buttons = panel:FindFirstChild("ButtonsHolder")
	local view = buttons and buttons:FindFirstChild("ViewButton")
	local use = buttons and buttons:FindFirstChild("UseButton")

	-- Both presses run the role the last refresh() decided, so adding a kind is a line in refresh
	-- rather than another button nobody drew.
	local function press(role: string?)
		local id = currentId
		if not (id and role) then
			return
		end
		UiSound.play(UiSound.TICK, 0.3, 1.35)
		if role == "view" then
			ChancesController.Open(id)
		elseif role == "gift" then
			GiftPickerController.Open(id) -- item first: the picker asks who
		elseif role == "gift-to" then
			local to = recipient
			if not to then
				return
			end
			-- The answer (sent / refused) arrives on InventoryResult, which GiftPickerController toasts
			-- for every sender — this card doesn't repeat it.
			Network:FireServer("ItemGiftRequest", id, to.userId)
			local done = onGifted
			MenuManager.close(MENU_ID)
			if done then
				done()
			end
		elseif role == "open" then
			-- BEFORE the request, not after the answer: the refund lands in the balance ahead of the
			-- reply that explains it, so this is the last moment the wallet can still be told to sit
			-- on it. Without it the Volts fly in here, at the button press, and the reveal has
			-- nothing left to pay out (see CurrencyHudController.expect).
			CurrencyHud.expect()
			-- One request for the whole batch; the server clamps it against what is actually owned.
			Network:FireServer("CrateOpenRequest", id, openQty)
		elseif role == "use" then
			Network:FireServer("ItemUseRequest", id)
		else
			Network:FireServer("ShopSellRequest", id)
		end
	end

	if view and view:IsA("GuiButton") then
		leftBtn = view
		UIAnim.bindButton(view)
		view.Activated:Connect(function()
			press(leftRole)
		end)
	end
	if use and use:IsA("GuiButton") then
		rightBtn = use
		UIAnim.bindButton(use)
		use.Activated:Connect(function()
			press(rightRole)
		end)
	end
	-- The bulk chips: authored INSIDE the Use button as 1/2/3/4, each labelled with the count it opens
	-- (1/3/5/10). The label is the contract, not the name -- the names are positions in the row, and
	-- retuning the tiers is a designer retyping four labels.
	local hold = use and use:FindFirstChild("UsesHold")
	if hold and hold:IsA("GuiObject") then
		chipHolder = hold
		for _, node in hold:GetChildren() do
			local label = node:FindFirstChild("Title")
			local qty = if label and label:IsA("TextLabel") then tonumber(label.Text) else nil
			if not (node:IsA("GuiButton") and qty and qty > 0) then
				continue
			end
			local button = node :: GuiButton
			table.insert(chips, { button = button, qty = qty })
			UIAnim.bindButton(button)
			button.Activated:Connect(function()
				-- Pitched by the size of the pull, so the row plays as a scale: the bigger the batch, the
				-- higher the click, and picking up and down the row is audibly a dial rather than a set of
				-- identical buttons. Capped, or the ten reads as a beep.
				UiSound.play(UiSound.TICK, 0.3, math.min(1.15 + qty * 0.05, 1.6))
				openQty = qty
				UIAnim.punch(button, 1.1)
				paintChips()
			end)
		end
		table.sort(chips, function(a, b)
			return a.qty < b.qty
		end)
		learnChipLooks()
		if not pickedLook then
			warn("[ItemDetail] UsesHold draws every chip alike; the picked one can only be dimmed apart")
		end
	end

	local exit = panel:FindFirstChild("ExitButton")
	if exit and exit:IsA("GuiButton") then
		UIAnim.bindButton(exit)
		exit.Activated:Connect(function()
			MenuManager.close(MENU_ID)
		end)
	end

	-- Own MenuManager id (NOT the "panel" group) so it layers over the backpack instead of closing it.
	MenuManager.register(MENU_ID, {
		roots = { panel :: Instance, scrim :: Instance },
		modal = true,
		-- No full-bleed art behind it. Every modal gets DEFAULT_BACKDROP without asking, and on a small
		-- centred card that LAYERS over the backpack the green sheet erases the grid it was opened from:
		-- the scrim below is the whole treatment this one wants.
		backdrop = false,
		layered = true, -- but a grouped panel opening still takes it with it (see MenuDef.layered)
		freeze = false,
		setOpen = function(on)
			local p = panel
			if not p then
				return
			end
			if on then
				openQty = 1 -- every card opens on a single pull; a ten-open is asked for, never inherited
				refresh()
				if scrim then
					-- Fades UP to the authored alpha rather than snapping: the grid dropping back is what
					-- says "this is on top of that", and a hard cut reads as a screen swap.
					scrim.Visible = true
					UIAnim.fadeTree(scrim, 1, 0)
					UIAnim.fadeTree(scrim, 0, 0.15)
				end
				p.Visible = true
				UIAnim.riseIn(p)
			else
				local art = iconFrame and iconFrame:FindFirstChild("Icon")
				if art and art:IsA("GuiObject") then
					SprayPreview.setSpin(art, false) -- the spin is a RenderStepped loop; a hidden card must not hold one
				end
				-- Every ramp on the card scrolls, and the card outlives them: a hidden panel must not hold
				-- a place on the shared rail.
				for _, gradient in tierArt do
					RarityPaint.release(gradient)
				end
				local word = titleLabel and titleLabel:FindFirstChildOfClass("UIGradient")
				if word then
					RarityPaint.release(word)
				end
				-- No cue of its own, on either edge. MenuManager owns both and — unlike a panel — knows
				-- WHY it is closing: pressing Open on a crate takes the whole screen down silently, and a
				-- whoosh with a click layered in it fires straight into the wheel leaving your hand.
				if scrim then
					local s = scrim
					UIAnim.fadeTree(s, 1, 0.15, function()
						if not MenuManager.isOpen(MENU_ID) then
							s.Visible = false
						end
					end)
				end
				UIAnim.sinkOut(p, nil, function()
					if not MenuManager.isOpen(MENU_ID) then
						p.Visible = false
						currentId = nil
						recipient, onGifted = nil, nil
					end
				end)
			end
		end,
	})
end

function ItemDetailController:Start()
	if not panel then
		return
	end
	-- A token's USE is the one action on this card that can be REFUSED for a reason the player has to
	-- hear: pressing it on a spare you already own must say so rather than silently doing nothing.
	Network.onClient("InventoryResult", function(action, ok, reason, extra)
		if action ~= "use" or type(extra) ~= "table" or not TokenConfig.isToken(tostring(extra.itemId)) then
			return
		end
		if ok then
			if extra.seconds then
				Notice.ok(NoticeConfig.fill(NoticeConfig.Say.RentalStarted, {
					name = CatalogKinds.look({ kind = extra.kind, id = extra.id }).name,
					time = TokenConfig.durationLabel(extra.seconds),
				}))
			else
				RewardNotice.one(extra.kind, extra.id)
			end
		else
			Notice.fail(if reason == "already-owned"
				then NoticeConfig.Text.AlreadyHaveThat
				else NoticeConfig.Text.PurchaseFailed)
		end
	end)

	local function onInvChange()
		if not MenuManager.isOpen(MENU_ID) or not currentId then
			return
		end
		-- Selling/using/gifting down to zero leaves nothing to show — bounce back to the backpack.
		if countOf(currentId) <= 0 then
			MenuManager.close(MENU_ID)
		else
			refresh()
		end
	end
	Network.onClient("InventoryResult", onInvChange)
	DataController:OnReady(function()
		DataController:OnChange("Inventory", onInvChange)
	end)
end

return ItemDetailController
