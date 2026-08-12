--@title: ItemDetailController
--[[@description: The item close-up that opens when a BackpackController slot is clicked: the authored
	StarterGui.ModalUI.GiftingFrame, filled with the item's name, glyph + owned count, blurb, and its
	three actions — View (a crate's drop table), Use (open / use / sell by kind) and Gift, which hands
	off to GiftPickerController. Layers OVER the backpack rather than replacing it (its own MenuManager
	id, not the "panel" group), so closing it returns to the grid.

	Opened through `OpenForGift` it is instead the confirmation for a gift whose recipient is already
	known (the backpack in gift mode): View and Use stand down and Gift sends it to them by name.

	Layout lives in Studio; this fills + wires it. The drop rows are the one code-built part — the
	authored Contents frame ships empty because the list is per crate. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local ItemConfig = require(Config.ItemConfig)
local CrateConfig = require(Config.CrateConfig)
local CatalogKinds = require(Config.CatalogKinds)
local RarityConfig = require(Config.RarityConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local GiftPickerController = require(script.Parent.GiftPickerController)
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local Money = require(SharedUI:WaitForChild("Money"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local UI = require(SharedUI:WaitForChild("UI"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local ShadowText = require(SharedUI:WaitForChild("ShadowText"))

local ItemDetailController = {}

local MENU_ID = "ItemDetail"

local panel: Frame?
local titleLabel: TextLabel?
local glyphLabel: TextLabel?
local countLabel: TextLabel?
local descLabel: TextLabel?
local contentsFrame: ScrollingFrame?
local frameStroke: UIStroke?

local iconFrame: GuiObject?
local viewBtn: GuiButton?
local useBtn: GuiButton?
local giftBtn: GuiButton?

local currentId: string? -- the item being shown; nil while closed

-- Gift mode: opened from a player (the leaderboard card's Send Gift) rather than from the backpack,
-- so the recipient is already known and the card is a confirmation. The whole card becomes that one
-- question — View and Use are hidden, so a crate meant as a present can't be opened by a misclick,
-- and the button row never has to fit three.
local recipient: { userId: number, name: string }? = nil
local onGifted: (() -> ())? = nil

local setText = ShadowText.set

-- The drop table fills the whole middle of the card, which is where the glyph and the blurb live —
-- so the two swap rather than stack.
local function showContents(on: boolean)
	if contentsFrame then
		contentsFrame.Visible = on
	end
	if iconFrame then
		iconFrame.Visible = not on
	end
	if descLabel then
		descLabel.Visible = not on
	end
end

local function countOf(itemId: string): number
	local inv = DataController:Get("Inventory")
	return if type(inv) == "table" then tonumber(inv[itemId]) or 0 else 0
end

-- A drop can hand over several things at once ("a skin AND 250 Volts"), so the row names them all.
local function dropLabel(drop): (string, string, Color3)
	local rewards = CatalogKinds.rewardsOf(drop)
	if #rewards == 0 then
		return "❔", "?", Color3.fromRGB(200, 200, 200)
	end
	local first = CatalogKinds.look(rewards[1])
	local names = { first.name }
	for i = 2, #rewards do
		table.insert(names, CatalogKinds.look(rewards[i]).name)
	end
	return first.icon, table.concat(names, " + "), RarityConfig.color(first.rarity)
end

local function paintContents(itemId: string)
	local contents = contentsFrame
	if not contents then
		return
	end
	for _, c in contents:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
	local drops = CrateConfig.dropsFor(itemId)
	if not drops then
		return
	end
	local total = 0
	for _, d in drops do
		total += d.weight
	end
	for i, d in drops do
		local icon, name, color = dropLabel(d)
		local pct = if total > 0 then math.floor((d.weight / total) * 100 + 0.5) else 0
		local row = Instance.new("Frame")
		row.Name = "Drop"
		row.LayoutOrder = i
		row.Size = UDim2.new(1, 0, 0, 34)
		row.BackgroundColor3 = Color3.fromRGB(24, 26, 34)
		row.BorderSizePixel = 0
		local rc = Instance.new("UICorner")
		rc.CornerRadius = UDim.new(0, 8)
		rc.Parent = row
		local rst = Instance.new("UIStroke")
		rst.Color = color
		rst.Thickness = 1.5
		rst.Transparency = 0.3
		rst.Parent = row

		local ic = Instance.new("TextLabel")
		ic.BackgroundTransparency = 1
		ic.Position = UDim2.fromOffset(6, 0)
		ic.Size = UDim2.fromOffset(30, 34)
		ic.Font = Enum.Font.GothamBold
		ic.TextScaled = true
		ic.Text = icon
		ic.Parent = row

		local nm = Instance.new("TextLabel")
		nm.BackgroundTransparency = 1
		nm.Position = UDim2.fromOffset(42, 0)
		nm.Size = UDim2.new(1, -110, 1, 0)
		nm.Font = Enum.Font.GothamMedium
		nm.TextColor3 = Color3.new(1, 1, 1)
		nm.TextXAlignment = Enum.TextXAlignment.Left
		nm.TextSize = 15
		nm.Text = name
		nm.Parent = row

		local wt = Instance.new("TextLabel")
		wt.AnchorPoint = Vector2.new(1, 0)
		wt.Position = UDim2.new(1, -8, 0, 0)
		wt.Size = UDim2.fromOffset(56, 34)
		wt.BackgroundTransparency = 1
		wt.Font = Enum.Font.GothamBold
		wt.TextColor3 = color
		wt.TextXAlignment = Enum.TextXAlignment.Right
		wt.TextSize = 14
		wt.Text = `{pct}%`
		wt.Parent = row

		row.Parent = contents
	end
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

	setText(titleLabel, item.name)
	-- Real art wins over the emoji, and hides it: the authored Icon and the Glyph sit on top of each
	-- other, so leaving the glyph up draws a 📦 across the middle of the wheel.
	local art = iconFrame and iconFrame:FindFirstChild("Icon") :: ImageLabel?
	if art then
		art.Image = item.image or ""
		art.Visible = item.image ~= nil
	end
	setText(glyphLabel, if item.image then "" else item.icon)
	setText(descLabel, item.desc)
	if countLabel then
		countLabel.Text = "×" .. qty
		countLabel.Visible = qty > 1
	end
	if frameStroke then
		frameStroke.Color = ItemConfig.rarityColor(item.rarity)
	end

	local isCrate = item.kind == "crate"
	local gifting = recipient ~= nil
	if viewBtn then
		viewBtn.Visible = isCrate and not gifting
	end
	if isCrate and not gifting then
		paintContents(id)
	else
		showContents(false)
	end

	if useBtn then
		useBtn.Visible = not gifting
		setText(useBtn, if isCrate then "OPEN" elseif item.kind == "consumable" then "USE" else `SELL +{Money.comma(item.value)}⚡`)
	end
	if giftBtn then
		-- The authored row fits TWO buttons, so Gift stands down for a crate's View outside gift mode —
		-- a crate is still giftable, just from the player side (Send Gift on their card) rather than here.
		giftBtn.Visible = ItemConfig.giftable(id) and (gifting or not isCrate)
		setText(giftBtn, if gifting then `GIFT TO {string.upper((recipient :: any).name)}` else "GIFT")
	end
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

	local iconHolder = panel:FindFirstChild("IconHolder")
	iconFrame = if iconHolder and iconHolder:IsA("GuiObject") then iconHolder :: GuiObject else nil
	titleLabel = panel:FindFirstChild("GifterName") :: TextLabel?
	glyphLabel = if iconHolder then iconHolder:FindFirstChild("Glyph") :: TextLabel? else nil
	countLabel = if iconHolder then iconHolder:FindFirstChild("Count") :: TextLabel? else nil
	descLabel = panel:FindFirstChild("Desc") :: TextLabel?
	contentsFrame = panel:FindFirstChild("Contents") :: ScrollingFrame?
	frameStroke = panel:FindFirstChildOfClass("UIStroke")

	local buttons = panel:FindFirstChild("ButtonsHolder")
	local view = buttons and buttons:FindFirstChild("ViewButton")
	local use = buttons and buttons:FindFirstChild("UseButton")
	local gift = buttons and buttons:FindFirstChild("GiftButton")

	if view and view:IsA("GuiButton") then
		viewBtn = view
		UIAnim.bindButton(view)
		view.Activated:Connect(function()
			if contentsFrame then
				UiSound.play(UiSound.TICK, 0.3, 1.35)
				showContents(not contentsFrame.Visible)
			end
		end)
	end
	if use and use:IsA("GuiButton") then
		useBtn = use
		UIAnim.bindButton(use)
		use.Activated:Connect(function()
			local id = currentId
			local item = if id then ItemConfig.get(id) else nil
			if not (id and item) then
				return
			end
			UiSound.play(UiSound.TICK, 0.3, 1.35)
			if item.kind == "crate" then
				Network:FireServer("CrateOpenRequest", id)
			elseif item.kind == "consumable" then
				Network:FireServer("ItemUseRequest", id)
			else
				Network:FireServer("ShopSellRequest", id)
			end
		end)
	end
	if gift and gift:IsA("GuiButton") then
		giftBtn = gift
		UIAnim.bindButton(gift)
		gift.Activated:Connect(function()
			local id = currentId
			if not id then
				return
			end
			UiSound.play(UiSound.TICK, 0.3, 1.35)
			local to = recipient
			if not to then
				GiftPickerController.Open(id) -- item first: the picker asks who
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
		end)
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
		roots = { panel :: GuiObject },
		modal = true,
		layered = true, -- but a grouped panel opening still takes it with it (see MenuDef.layered)
		freeze = false,
		setOpen = function(on)
			local p = panel
			if not p then
				return
			end
			if on then
				showContents(false)
				refresh()
				p.Visible = true
				UIAnim.riseIn(p)
			else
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
	Network.OnClientEvent("InventoryResult"):Connect(onInvChange)
	DataController:OnReady(function()
		DataController:OnChange("Inventory", onInvChange)
	end)
end

return ItemDetailController
