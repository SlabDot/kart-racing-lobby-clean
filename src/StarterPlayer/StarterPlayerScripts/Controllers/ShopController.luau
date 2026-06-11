--!strict
--@title: ShopController
--[[@description:
	Procedural Robux shop (no Studio GUI dependencies). Renders ShopConfig:
	Volts packs (developer products) and gamepasses, with the player's live
	Volts balance, Robux prices fetched from Marketplace, and OWNED states from
	the replicated profile. Purchases route through MonetizationController
	(server-validated prompts + receipts). Opens with the M key (MenuManager
	"panel" group: one panel at a time, Escape closes) or the bottom-left
	🛒 button (mobile). The lobby-facing storefront the economy pays into.
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local ShopConfig = require(Config.ShopConfig)

local DataController = require(script.Parent.DataController)
local MenuManager = require(script.Parent:WaitForChild("MenuManager"))
local MonetizationController = require(script.Parent.MonetizationController)

local SHOP_KEY = Enum.KeyCode.M

local ShopController = {}

local player = Players.LocalPlayer
local gui: ScreenGui
local panel: Frame
local balanceLabel: TextLabel
local passButtons: { [string]: TextButton } = {}
local priceLabels: { [string]: TextLabel } = {}

local function rounded(parent: Instance, radius: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius)
	c.Parent = parent
end

local function label(parent: Instance, text: string, size: UDim2, pos: UDim2, textSize: number, color: Color3, bold: boolean?): TextLabel
	local l = Instance.new("TextLabel")
	l.BackgroundTransparency = 1
	l.Size = size
	l.Position = pos
	l.Font = if bold then Enum.Font.GothamBold else Enum.Font.GothamMedium
	l.TextSize = textSize
	l.TextColor3 = color
	l.TextXAlignment = Enum.TextXAlignment.Left
	l.Text = text
	l.Parent = parent
	return l
end

local function refreshBalance()
	local volts = 0
	pcall(function()
		volts = tonumber(DataController:Get("Coins")) or 0
	end)
	balanceLabel.Text = `⚡ {volts} Volts`
end

local function ownsPass(name: string): boolean
	local owned = false
	pcall(function()
		local passes = DataController:Get("OwnedGamepasses")
		owned = type(passes) == "table" and type(passes[name]) == "table" and passes[name].owned == true
	end)
	return owned
end

local function refreshPassButtons()
	for name, btn in passButtons do
		if ownsPass(name) then
			btn.Text = "OWNED"
			btn.BackgroundColor3 = Color3.fromRGB(50, 90, 55)
			btn.Active = false
			btn.AutoButtonColor = false
		else
			btn.Text = "BUY"
			btn.BackgroundColor3 = Color3.fromRGB(70, 110, 180)
			btn.Active = true
			btn.AutoButtonColor = true
		end
	end
end

-- Async Robux price fill from the optional ShopConfig productId (purchases
-- route by NAME server-side; ids only decorate the UI). Missing id or a failed
-- Marketplace call just leaves the label as "R$ …" — never blocks the shop.
local function fillPrices()
	task.spawn(function()
		for _, pack in ShopConfig.VoltPacks do
			local lbl = priceLabels["product:" .. pack.product]
			local id = pack.productId
			if lbl and typeof(id) == "number" then
				local ok, info = pcall(function()
					return MarketplaceService:GetProductInfo(id, Enum.InfoType.Product)
				end)
				if ok and info and info.PriceInRobux then
					lbl.Text = `R$ {info.PriceInRobux}`
				end
			end
		end
	end)
end

local function makeRow(parent: Instance, order: number, icon: string, title: string, sub: string?): (Frame, TextButton)
	local row = Instance.new("Frame")
	row.Size = UDim2.new(1, -8, 0, 56)
	row.BackgroundColor3 = Color3.fromRGB(28, 30, 42)
	row.BackgroundTransparency = 0.15
	row.BorderSizePixel = 0
	row.LayoutOrder = order
	row.Parent = parent
	rounded(row, 10)

	label(row, icon, UDim2.new(0, 44, 1, 0), UDim2.new(0, 10, 0, 0), 26, Color3.fromRGB(255, 255, 255), true)
	label(row, title, UDim2.new(0, 190, 0, 24), UDim2.new(0, 58, 0, if sub then 6 else 16), 17, Color3.fromRGB(235, 238, 248), true)
	if sub then
		label(row, sub, UDim2.new(0, 190, 0, 18), UDim2.new(0, 58, 0, 30), 12, Color3.fromRGB(160, 200, 140), false)
	end

	local btn = Instance.new("TextButton")
	btn.AnchorPoint = Vector2.new(1, 0.5)
	btn.Position = UDim2.new(1, -10, 0.5, 0)
	btn.Size = UDim2.new(0, 84, 0, 34)
	btn.BackgroundColor3 = Color3.fromRGB(70, 110, 180)
	btn.BorderSizePixel = 0
	btn.Font = Enum.Font.GothamBold
	btn.TextSize = 15
	btn.TextColor3 = Color3.fromRGB(255, 255, 255)
	btn.Text = "BUY"
	btn.Parent = row
	rounded(btn, 8)

	return row, btn
end

local function buildGui()
	gui = Instance.new("ScreenGui")
	gui.Name = "Shop"
	gui.ResetOnSpawn = false
	gui.DisplayOrder = 70
	gui.Parent = player:WaitForChild("PlayerGui")

	-- Persistent opener (mobile + discoverability).
	local opener = Instance.new("TextButton")
	opener.Name = "ShopOpen"
	opener.AnchorPoint = Vector2.new(0, 1)
	opener.Position = UDim2.new(0, 16, 1, -16)
	opener.Size = UDim2.new(0, 110, 0, 40)
	opener.BackgroundColor3 = Color3.fromRGB(20, 22, 32)
	opener.BackgroundTransparency = 0.25
	opener.BorderSizePixel = 0
	opener.Font = Enum.Font.GothamBold
	opener.TextSize = 16
	opener.TextColor3 = Color3.fromRGB(255, 220, 120)
	opener.Text = "🛒 SHOP (M)"
	opener.Parent = gui
	rounded(opener, 10)
	opener.Activated:Connect(function()
		MenuManager.toggle("Shop")
	end)

	panel = Instance.new("Frame")
	panel.Name = "Panel"
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Position = UDim2.new(0.5, 0, 0.5, 0)
	panel.Size = UDim2.new(0, 380, 0, 430)
	panel.BackgroundColor3 = Color3.fromRGB(15, 16, 22)
	panel.BackgroundTransparency = 0.06
	panel.BorderSizePixel = 0
	panel.Visible = false
	panel.Parent = gui
	rounded(panel, 14)

	label(panel, "⚡ VOLTS SHOP", UDim2.new(1, -90, 0, 30), UDim2.new(0, 14, 0, 10), 22, Color3.fromRGB(255, 220, 120), true)
	balanceLabel = label(panel, "⚡ …", UDim2.new(0, 160, 0, 22), UDim2.new(0, 14, 0, 40), 15, Color3.fromRGB(200, 205, 220), false)

	local closeBtn = Instance.new("TextButton")
	closeBtn.AnchorPoint = Vector2.new(1, 0)
	closeBtn.Position = UDim2.new(1, -10, 0, 10)
	closeBtn.Size = UDim2.new(0, 30, 0, 30)
	closeBtn.BackgroundColor3 = Color3.fromRGB(40, 42, 56)
	closeBtn.BorderSizePixel = 0
	closeBtn.Font = Enum.Font.GothamBold
	closeBtn.TextSize = 16
	closeBtn.TextColor3 = Color3.fromRGB(220, 220, 230)
	closeBtn.Text = "✕"
	closeBtn.Parent = panel
	rounded(closeBtn, 8)
	closeBtn.Activated:Connect(function()
		MenuManager.close("Shop")
	end)

	local scroll = Instance.new("ScrollingFrame")
	scroll.Position = UDim2.new(0, 10, 0, 68)
	scroll.Size = UDim2.new(1, -20, 1, -78)
	scroll.BackgroundTransparency = 1
	scroll.BorderSizePixel = 0
	scroll.ScrollBarThickness = 4
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
	scroll.Parent = panel

	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 6)
	layout.Parent = scroll

	local order = 0
	local function sectionHeader(text: string)
		order += 1
		local h = label(scroll, text, UDim2.new(1, -8, 0, 24), UDim2.new(0, 0, 0, 0), 14, Color3.fromRGB(150, 155, 175), true)
		h.LayoutOrder = order
	end

	sectionHeader("VOLTS PACKS")
	for _, pack in ShopConfig.VoltPacks do
		order += 1
		local row, btn = makeRow(scroll, order, pack.icon or "⚡", `{pack.amount} Volts`, pack.tag)
		priceLabels["product:" .. pack.product] = label(row, "R$ …",
			UDim2.new(0, 60, 0, 18), UDim2.new(1, -160, 0.5, -9), 13, Color3.fromRGB(170, 175, 195), false)
		btn.Activated:Connect(function()
			MonetizationController:PromptProduct(pack.product)
		end)
	end

	sectionHeader("GAMEPASSES")
	for _, pass in ShopConfig.Gamepasses do
		order += 1
		local _row, btn = makeRow(scroll, order, pass.icon or "🎫", pass.name, pass.blurb)
		passButtons[pass.name] = btn
		btn.Activated:Connect(function()
			if not ownsPass(pass.name) then
				MonetizationController:PromptGamepass(pass.name)
			end
		end)
	end
end

function ShopController:Init()
	buildGui()
end

function ShopController:Start()
	MenuManager.register("Shop", {
		key = SHOP_KEY,
		group = "panel",
		setOpen = function(open)
			panel.Visible = open
			if open then
				refreshBalance()
				refreshPassButtons()
			end
		end,
	})

	DataController:OnReady(function()
		refreshBalance()
		refreshPassButtons()
		pcall(function()
			DataController:OnChange("Coins", refreshBalance)
		end)
	end)

	-- Re-check after any purchase resolves (balance moved / pass now owned).
	MonetizationController.OnPaymentFinished:Connect(function(_success)
		task.delay(0.5, function()
			refreshBalance()
			refreshPassButtons()
		end)
	end)

	fillPrices()
end

return ShopController
