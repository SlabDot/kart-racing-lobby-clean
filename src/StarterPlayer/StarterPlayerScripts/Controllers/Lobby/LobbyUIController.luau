--@title: LobbyUIController
--[[@description: Drives the authored lobby UI (PlayerGui."Import UI"): the always-on
	daily-task strip, the bottom hotbar (Shop / Backpack / Karts / Tasks), the shop +
	backpack panel (ShopFrame), and the kart picker (CarFrame). Reads the replicated
	Quests/Streak/Coins/Inventory/Owned/Equipped profile via DataController and talks to
	ShopService/InventoryService/KartService over the existing remotes. The layout lives in
	Studio; this only fills + wires it. Replaces the old code-built Quests/Shop panels. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local QuestConfig = require(Config.QuestConfig)
local ItemConfig = require(Config.ItemConfig)
local ItemShopConfig = require(Config.ItemShopConfig)
local KartShopConfig = require(Config.KartShopConfig)
local KartConfigs = require(Shared.Kart.Config.KartConfigs)

local DataController = require(script.Parent.Parent.DataController)
local InteractionController = require(script.Parent.Parent.InteractionController)
local KartShowcaseController = require(script.Parent.KartShowcaseController)
local UIAnim = require(script.Parent.Parent:WaitForChild("Scripts"):WaitForChild("UIAnim"))

local LobbyUIController = {}

local player = Players.LocalPlayer

local screen: ScreenGui
local tasksFrame: Frame
local shopFrame: Frame
local carFrame: Frame
local hotbar: Frame

-- Captured authored templates (cloned per entry; originals are removed from layout).
local packTemplate: Frame
local carTemplate: ImageButton
local shopGrid: ScrollingFrame
local carGrid: ScrollingFrame

local shopMode = "shop" -- "shop" | "backpack"
local selectedKart: string? = nil

local RARITY_COLOR = {
	Common = Color3.fromRGB(150, 160, 175),
	Rare = Color3.fromRGB(80, 150, 240),
	Epic = Color3.fromRGB(170, 90, 240),
	Legendary = Color3.fromRGB(240, 180, 60),
}

local function coins(): number
	return tonumber(DataController:Get("Coins")) or 0
end

local function setText(holder: Instance?, value: string)
	if not holder then
		return
	end
	for _, child in holder:GetChildren() do
		if child:IsA("TextLabel") then
			child.Text = value -- label + its shadow share the name pattern (Foo / FooShadow)
		end
	end
	if holder:IsA("TextLabel") then
		(holder :: TextLabel).Text = value
	end
end

-- DAILY TASKS ---------------------------------------------------------------

local function paintTasks(animate: boolean?)
	local quests = DataController:Get("Quests")
	local progress = if type(quests) == "table" and type(quests.Progress) == "table" then quests.Progress else {}
	local claimed = if type(quests) == "table" and type(quests.Claimed) == "table" then quests.Claimed else {}

	local holder = tasksFrame.TaskHolder.TaskHolder
	for i, quest in QuestConfig.Daily do
		local row = holder:FindFirstChild("Task" .. i)
		if not row then
			continue
		end
		local have = math.min(quest.target, tonumber(progress[quest.id]) or 0)
		local pct = if quest.target > 0 then have / quest.target else 0

		local header = row:FindFirstChild("Header")
		if header then
			local title = header:FindFirstChild("Title")
			if title and title:IsA("TextLabel") then
				title.Text = quest.desc
			end
		end

		local bar = row:FindFirstChild("EmptyBar")
		local fill = bar and bar:FindFirstChild("BarFilled")
		if fill and fill:IsA("Frame") then
			if animate then
				UIAnim.fillBar(fill, pct)
			else
				fill.Size = UDim2.new(pct, 0, 1, 0)
				fill.Position = UDim2.new(pct / 2, 0, 0.5, 0)
			end
		end

		local done = claimed[quest.id] == true
		local label = row:FindFirstChild("Completed")
		if label and label:IsA("TextLabel") then
			label.Text = if done then "✓" else `{have}/{quest.target}`
		end
	end
end

-- Pulse the row whose quest just completed (QuestCompleted carries the quest id).
local function flashCompletedTask(id: string)
	local holder = tasksFrame.TaskHolder.TaskHolder
	for i, quest in QuestConfig.Daily do
		if quest.id == id then
			local row = holder:FindFirstChild("Task" .. i)
			if row and row:IsA("GuiObject") then
				UIAnim.flash(row)
			end
			return
		end
	end
end

-- SHOP / BACKPACK -----------------------------------------------------------

local function clearShopGrid()
	for _, c in shopGrid:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
end

local function makePack(title: string, sub: string, rarity: string?, onClick: () -> ()): Frame
	local card = packTemplate:Clone()
	card.Name = "Card"
	card.Visible = true
	local textHolder = card:FindFirstChild("TextHolder")
	if textHolder then
		setText(textHolder:FindFirstChild("Title"), title)
		setText(textHolder:FindFirstChild("TitleShadow"), title)
		setText(textHolder:FindFirstChild("Amount"), sub)
		setText(textHolder:FindFirstChild("AmountShadow"), sub)
	end
	local stroke = card:FindFirstChildWhichIsA("UIStroke", true)
	if stroke and rarity then
		stroke.Color = RARITY_COLOR[rarity] or RARITY_COLOR.Common
	end
	local hit = Instance.new("TextButton")
	hit.Name = "Hit"
	hit.Size = UDim2.fromScale(1, 1)
	hit.BackgroundTransparency = 1
	hit.Text = ""
	hit.ZIndex = 50
	hit.Parent = card
	UIAnim.bindButton(hit)
	hit.Activated:Connect(onClick)
	card.Parent = shopGrid
	return card
end

local function paintShop()
	clearShopGrid()
	for _, listing in ItemShopConfig.Listings do
		local item = ItemConfig.get(listing.itemId)
		if item then
			local affordable = coins() >= listing.cost
			makePack(item.name, `{listing.cost} ⚡`, item.rarity, function()
				if affordable then
					Network:FireServer("ShopBuyRequest", listing.itemId)
				end
			end)
		end
	end
end

local function paintBackpack()
	clearShopGrid()
	local inv = DataController:Get("Inventory")
	if type(inv) ~= "table" then
		inv = {}
	end
	local any = false
	for itemId, qty in inv do
		local item = ItemConfig.get(itemId)
		if item and qty > 0 then
			any = true
			makePack(item.name, `x{qty}`, item.rarity, function()
				if item.kind == "crate" then
					Network:FireServer("CrateOpenRequest", itemId)
				elseif item.kind == "consumable" then
					Network:FireServer("ItemUseRequest", itemId)
				else
					Network:FireServer("ShopSellRequest", itemId)
				end
			end)
		end
	end
	if not any then
		makePack("Empty", "Buy a crate!", "Common", function() end)
	end
end

local function repaintShop()
	if not shopFrame.Visible then
		return
	end
	if shopMode == "shop" then
		paintShop()
	else
		paintBackpack()
	end
end

-- Crate-open reveal, centered over the panel. `iconColor` (a skin swatch) is shown instead of an
-- emoji icon when provided.
local function showReward(iconText: string, name: string, tier: string, tierColor: Color3, iconColor: Color3?)
	local overlay = Instance.new("Frame")
	overlay.Size = UDim2.fromScale(1, 1)
	overlay.BackgroundColor3 = Color3.new(0, 0, 0)
	overlay.BackgroundTransparency = 0.45
	overlay.ZIndex = 100
	overlay.Parent = screen
	local card = Instance.new("Frame")
	card.AnchorPoint = Vector2.new(0.5, 0.5)
	card.Position = UDim2.fromScale(0.5, 0.5)
	card.Size = UDim2.fromOffset(240, 240)
	card.BackgroundColor3 = Color3.fromRGB(20, 24, 36)
	card.ZIndex = 101
	card.Parent = overlay
	Instance.new("UICorner").Parent = card
	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 3
	stroke.Color = tierColor
	stroke.Parent = card
	local function lbl(text, y, h, color, font)
		local l = Instance.new("TextLabel")
		l.Size = UDim2.new(1, -20, 0, h)
		l.Position = UDim2.fromOffset(10, y)
		l.BackgroundTransparency = 1
		l.Text = text
		l.TextColor3 = color
		l.TextScaled = true
		l.Font = font
		l.ZIndex = 102
		l.Parent = card
	end
	lbl("You got", 18, 20, Color3.fromRGB(190, 195, 210), Enum.Font.Gotham)
	if iconColor then
		local sw = Instance.new("Frame")
		sw.AnchorPoint = Vector2.new(0.5, 0)
		sw.Position = UDim2.fromScale(0.5, 0.2)
		sw.Size = UDim2.fromOffset(76, 76)
		sw.BackgroundColor3 = iconColor
		sw.ZIndex = 102
		Instance.new("UICorner").Parent = sw
		sw.Parent = card
	else
		lbl(iconText, 46, 90, Color3.new(1, 1, 1), Enum.Font.GothamBold)
	end
	lbl(name, 148, 26, Color3.new(1, 1, 1), Enum.Font.GothamBold)
	lbl(tier, 180, 18, tierColor, Enum.Font.GothamMedium)
	task.delay(3.5, function()
		if overlay.Parent then
			overlay:Destroy()
		end
	end)
	overlay.InputBegan:Connect(function(io)
		if io.UserInputType == Enum.UserInputType.MouseButton1 or io.UserInputType == Enum.UserInputType.Touch then
			overlay:Destroy()
		end
	end)
end

local function reveal(itemId: string, qty: number)
	local item = ItemConfig.get(itemId)
	if not item then
		return
	end
	showReward(item.icon, `{item.name}{if qty > 1 then ` x{qty}` else ""}`, item.rarity, ItemConfig.rarityColor(item.rarity))
end

local function revealSkin(skinId: string)
	local skin = KartShopConfig.skinById(skinId)
	if not skin then
		return
	end
	showReward("", `{skin.Name} Skin`, "KART SKIN", skin.Color, skin.Color)
end

-- KARTS ---------------------------------------------------------------------

local function paintKartInfo(desc)
	local info = carFrame:FindFirstChild("InfoFrame")
	if not info then
		return
	end
	local header = info:FindFirstChild("Header")
	if header then
		setText(header:FindFirstChild("Title"), desc.Name)
		setText(header:FindFirstChild("TitleShadow"), desc.Name)
		setText(header:FindFirstChild("Rarity"), desc.Rarity)
		setText(header:FindFirstChild("RarityShadow"), desc.Rarity)
	end
	local stats = {
		{ "Speed", `{math.floor(desc.BaseTopSpeed)}` },
		{ "Accel", `{math.floor(desc.BaseAccel)}` },
		{ "Brake", `{math.floor(desc.BrakeAccel)}` },
		{ "Mass", `{desc.Mass}` },
	}
	local infoHolder = info:FindFirstChild("InfoHolder")
	if infoHolder then
		for i, pair in stats do
			local slot = infoHolder:FindFirstChild("Info" .. i)
			local inner = slot and slot:FindFirstChild("InnerFrame")
			if inner then
				setText(inner:FindFirstChild("Rarity"), pair[1])
				setText(inner:FindFirstChild("RarityShadow"), pair[1])
				setText(inner:FindFirstChild("Info"), pair[2])
				setText(inner:FindFirstChild("InfoShadow"), pair[2])
			end
		end
	end
end

local function selectKart(desc, equip: boolean)
	selectedKart = desc.Id
	paintKartInfo(desc)
	if equip then
		Network:FireServer("KartEquipRequest", desc.Id)
	end
end

local function paintKarts()
	for _, c in carGrid:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
	local owned = DataController:Get("OwnedKarts")
	local ownedSet: { [string]: boolean } = {}
	if type(owned) == "table" then
		for _, id in owned do
			ownedSet[id] = true
		end
	end
	local equipped = DataController:Get("EquippedKart")
	local first

	for _, desc in KartConfigs.allDescriptors() do
		if desc.Id == "Default" or desc.Id == "Heavy" then
			continue
		end
		local isOwned = ownedSet[desc.Id] == true
		local tile = carTemplate:Clone()
		tile.Name = "Car"
		tile.Visible = true
		setText(tile:FindFirstChild("Name"), desc.Name)
		setText(tile:FindFirstChild("NameShadow"), desc.Name)
		local tag = if not isOwned then "🔒 Locked" else desc.Rarity
		setText(tile:FindFirstChild("Rarity"), tag)
		setText(tile:FindFirstChild("RarityShadow"), tag)
		local stroke = tile:FindFirstChildWhichIsA("UIStroke")
		if stroke then
			stroke.Color = if desc.Id == equipped
				then Color3.fromRGB(120, 220, 140)
				else (RARITY_COLOR[desc.Rarity] or RARITY_COLOR.Common)
		end
		tile.Parent = carGrid
		UIAnim.bindButton(tile)
		tile.Activated:Connect(function()
			selectKart(desc, isOwned)
		end)
		if not first then
			first = desc
		end
		if desc.Id == equipped then
			first = desc
		end
	end
	if first then
		selectKart(first, false)
	end
end

-- PANEL VISIBILITY ----------------------------------------------------------

local function showShop(mode: string)
	shopMode = mode
	KartShowcaseController.Close()
	carFrame.Visible = false
	UIAnim.popIn(shopFrame) -- sets Visible = true, then animates
	repaintShop()
	InteractionController.suppress()
end

-- The Karts button now opens the code-built KartShowcaseController (podium + skins),
-- replacing the old CarFrame grid. The authored CarFrame stays hidden.
local function showKarts()
	if shopFrame.Visible then
		UIAnim.popOut(shopFrame)
	end
	carFrame.Visible = false
	KartShowcaseController.Open()
	InteractionController.suppress()
end

local function closePanels()
	KartShowcaseController.Close()
	if shopFrame.Visible then
		UIAnim.popOut(shopFrame)
	end
	if carFrame.Visible then
		UIAnim.popOut(carFrame)
	end
	InteractionController.notifyClosed()
end

-- The task strip is always on; the Tasks button just closes any open panel and re-pops it.
local function focusTasks()
	closePanels()
	UIAnim.popIn(tasksFrame.TaskHolder)
end

-- HOTBAR --------------------------------------------------------------------

local function hotbarButton(name: string): ImageButton?
	if not hotbar then
		return nil
	end
	local entry = hotbar:FindFirstChild(name)
	local holder = entry and entry:FindFirstChild("MainHolder")
	return holder and holder:IsA("ImageButton") and holder or nil
end

local function wireHotbar()
	local map = {
		Shop = function() showShop("shop") end,
		Backpack = function() showShop("backpack") end,
		Karts = showKarts,
		Tasks = focusTasks,
	}
	for name, fn in map do
		local btn = hotbarButton(name)
		if btn then
			btn.Active = true -- authored as Active=false, which silently blocks Activated
			UIAnim.bindButton(btn)
			btn.Activated:Connect(fn)
		else
			warn("[LobbyUIController] hotbar button missing: " .. name)
		end
	end
end

local function wireCloseButtons()
	local shopClose = shopFrame.ShopHolder.Header:FindFirstChild("Close")
	if shopClose and shopClose:IsA("GuiButton") then
		UIAnim.bindButton(shopClose)
		shopClose.Activated:Connect(closePanels)
	end
	local carClose = carFrame:FindFirstChild("CloseButton")
	if carClose and carClose:IsA("GuiButton") then
		UIAnim.bindButton(carClose)
		carClose.Activated:Connect(closePanels)
	end
end

local function paintCurrency()
	local money = carFrame:FindFirstChild("CurrencyDisplay")
	if money then
		setText(money:FindFirstChild("Money"), tostring(coins()))
		setText(money:FindFirstChild("Shadow"), tostring(coins()))
	end
end

-- LIFECYCLE -----------------------------------------------------------------

-- Each lobby frame now lives in its own ScreenGui (LobbyHUD / ShopUI / KartUI); find it by frame
-- name across PlayerGui so this works whatever ScreenGui owns it (and tolerates the old single
-- "Import UI" if the split hasn't synced yet).
-- Find a frame by the SPECIFIC ScreenGui that owns it (recursive find, so it works whether the
-- ScreenGui sits directly under PlayerGui or inside a StarterGui folder, flattened or not). Going
-- via the named ScreenGui avoids grabbing a same-named frame from a different ScreenGui (e.g. the
-- legacy Import1.ShopFrame vs ShopUI.ShopFrame, whose structures differ).
local function findFrame(gui: Instance, screenName: string, frameName: string): Frame?
	for _ = 1, 50 do
		local sgui = gui:FindFirstChild(screenName, true)
		if sgui and sgui:IsA("ScreenGui") then
			local f = sgui:FindFirstChild(frameName)
			if f and f:IsA("Frame") then
				return f :: Frame
			end
		end
		task.wait(0.1)
	end
	return nil
end

function LobbyUIController:Init()
	local gui = player:WaitForChild("PlayerGui")
	tasksFrame = findFrame(gui, "LobbyHUD", "TasksFrame") :: Frame
	shopFrame = findFrame(gui, "ShopUI", "ShopFrame") :: Frame
	carFrame = findFrame(gui, "KartUI", "CarFrame") :: Frame
	if not (tasksFrame and shopFrame and carFrame) then
		warn("[LobbyUIController] lobby UI frames missing (TasksFrame/ShopFrame/CarFrame) — hotbar NOT wired")
		return
	end
	screen = tasksFrame.Parent :: ScreenGui -- the crate-reveal overlay parents here
	-- BottomHotbar sits beside TasksFrame under the HUD ScreenGui (no longer inside TasksFrame).
	hotbar = (screen:FindFirstChild("BottomHotbar") or tasksFrame:FindFirstChild("BottomHotbar")) :: Frame

	shopFrame.Visible = false
	carFrame.Visible = false
	tasksFrame.Visible = true

	-- Capture + convert the shop scroll into a clean grid we own.
	shopGrid = shopFrame.ShopHolder.MainShopHolder.ShopScroll :: ScrollingFrame
	local frameA = shopGrid:FindFirstChild("FrameA")
	packTemplate = ((frameA and frameA:FindFirstChild("1stPack")) or shopGrid:FindFirstChildWhichIsA("Frame")):Clone() :: Frame
	for _, c in shopGrid:GetChildren() do
		if c:IsA("GuiObject") or c:IsA("UIListLayout") then
			c:Destroy()
		end
	end
	local grid = Instance.new("UIGridLayout")
	grid.CellSize = UDim2.fromOffset(150, 150)
	grid.CellPadding = UDim2.fromOffset(14, 14)
	grid.HorizontalAlignment = Enum.HorizontalAlignment.Center
	grid.Parent = shopGrid
	shopGrid.AutomaticCanvasSize = Enum.AutomaticSize.Y
	shopGrid.CanvasSize = UDim2.new()

	-- Capture the car template, leave the existing layout in place.
	carGrid = carFrame.BottomFrame.CarSelect.InnerFrame.ScrollHolder.ScrollingFrame :: ScrollingFrame
	carTemplate = carGrid:FindFirstChild("CarTemplate"):Clone() :: ImageButton
	for _, c in carGrid:GetChildren() do
		if c.Name == "CarTemplate" then
			c:Destroy()
		end
	end

	wireHotbar()
	wireCloseButtons()

	InteractionController.registerPanel("shop", function() showShop("shop") end)
	InteractionController.registerPanel("inventory", function() showShop("backpack") end)
	InteractionController.registerPanel("quests", closePanels)

	-- Paint the always-on strip now; other controllers' Init stalls delay the global
	-- Start phase, and the task/currency display shouldn't wait on that barrier.
	paintTasks(false)
	paintCurrency()
end

function LobbyUIController:Start()
	if not tasksFrame then
		return
	end
	paintTasks(false)
	paintCurrency()

	Network.OnClientEvent("QuestCompleted"):Connect(function(data)
		paintTasks(true)
		if type(data) == "table" and data.id then
			flashCompletedTask(data.id)
		end
	end)
	Network.OnClientEvent("ShopResult"):Connect(repaintShop)
	Network.OnClientEvent("InventoryResult"):Connect(function(action, ok, _reason, extra)
		if ok and action == "open" and type(extra) == "table" then
			if extra.skin then
				revealSkin(extra.skin)
			elseif extra.itemId then
				reveal(extra.itemId, extra.qty or 1)
			end
		end
		repaintShop()
	end)

	DataController:OnReady(function()
		paintTasks(false)
		paintCurrency()
		DataController:OnChange("Quests", function() paintTasks(true) end)
		DataController:OnChange("Coins", function()
			paintCurrency()
			repaintShop()
		end)
		DataController:OnChange("Inventory", repaintShop)
		DataController:OnChange("OwnedKarts", function()
			if carFrame.Visible then
				paintKarts()
			end
		end)
		DataController:OnChange("EquippedKart", function()
			if carFrame.Visible then
				paintKarts()
			end
		end)
	end)
end

return LobbyUIController
