--!strict
--@title: AbilityShopController
--[[@description:
	Player-facing ability shop + loadout panel (N key / ⚡ button) — the Volts
	sink. Lists the ACTIVE roster (AbilityConfigs.playerIds(), so parked
	abilities never show), each row with icon/name/description and either a BUY
	price tag or Q/E/R equip buttons once owned (highlighted on the slot it
	occupies). Purchases and equips go through AbilityService's validated
	AbilityBuyRequest / AbilityEquipRequest remotes — never trusts the client.
	Fully procedural; reads live Volts/OwnedAbilities/EquippedAbilities off the
	profile replica.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Shared
local Config = ReplicatedStorage.Config

local AbilityConfigs = require(Shared.Abilities)
local AbilityShopConfig = require(Config.AbilityShopConfig)
local SlotConfig = require(Shared.Abilities.Util.AbilitySlotConfig)

local DataController = require(script.Parent.DataController)
local MenuManager = require(script.Parent:WaitForChild("MenuManager"))

local SHOP_KEY = Enum.KeyCode.N
local SLOTS = SlotConfig.DEFAULT_SLOTS

local AbilityShopController = {}

local player = Players.LocalPlayer
local gui: ScreenGui
local panel: Frame
local balanceLabel: TextLabel

type Row = {
	buyBtn: TextButton,
	slotBtns: { TextButton },
	price: number,
}
local rowById: { [string]: Row } = {}

local function rounded(parent: Instance, radius: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius)
	c.Parent = parent
end

local function getRemote(name: string): RemoteEvent?
	local events = ReplicatedStorage:FindFirstChild("Events")
	local r = events and events:FindFirstChild(name)
	return if r and r:IsA("RemoteEvent") then r else nil
end

local function getList(key: string): { any }
	local v: any = nil
	pcall(function()
		v = DataController:Get(key)
	end)
	return if type(v) == "table" then v else {}
end

local function refresh()
	local volts = 0
	pcall(function()
		volts = tonumber(DataController:Get("Coins")) or 0
	end)
	balanceLabel.Text = `⚡ {volts} Volts`

	local owned = getList("OwnedAbilities")
	local loadout = getList("EquippedAbilities")

	for id, row in rowById do
		local isOwned = table.find(owned, id) ~= nil
		if isOwned then
			row.buyBtn.Visible = false
			for slot, btn in row.slotBtns do
				btn.Visible = true
				local equippedHere = loadout[slot] == id
				btn.BackgroundColor3 = if equippedHere
					then Color3.fromRGB(70, 140, 90)
					else Color3.fromRGB(45, 48, 64)
				btn.TextColor3 = if equippedHere
					then Color3.fromRGB(255, 255, 255)
					else Color3.fromRGB(190, 195, 210)
			end
		else
			row.buyBtn.Visible = true
			local affordable = volts >= row.price
			row.buyBtn.Text = `{row.price} ⚡`
			row.buyBtn.BackgroundColor3 = if affordable
				then Color3.fromRGB(70, 110, 180)
				else Color3.fromRGB(60, 50, 50)
			for _, btn in row.slotBtns do
				btn.Visible = false
			end
		end
	end
end

local function buildGui()
	gui = Instance.new("ScreenGui")
	gui.Name = "AbilityShop"
	gui.ResetOnSpawn = false
	gui.DisplayOrder = 70
	gui.Parent = player:WaitForChild("PlayerGui")

	local opener = Instance.new("TextButton")
	opener.AnchorPoint = Vector2.new(0, 1)
	opener.Position = UDim2.new(0, 262, 1, -16)
	opener.Size = UDim2.new(0, 140, 0, 40)
	opener.BackgroundColor3 = Color3.fromRGB(20, 22, 32)
	opener.BackgroundTransparency = 0.25
	opener.BorderSizePixel = 0
	opener.Font = Enum.Font.GothamBold
	opener.TextSize = 16
	opener.TextColor3 = Color3.fromRGB(150, 200, 255)
	opener.Text = "⚡ ABILITIES (N)"
	opener.Parent = gui
	rounded(opener, 10)
	opener.Activated:Connect(function()
		MenuManager.toggle("AbilityShop")
	end)

	panel = Instance.new("Frame")
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Position = UDim2.new(0.5, 0, 0.5, 0)
	panel.Size = UDim2.new(0, 440, 0, 480)
	panel.BackgroundColor3 = Color3.fromRGB(15, 16, 22)
	panel.BackgroundTransparency = 0.06
	panel.BorderSizePixel = 0
	panel.Visible = false
	panel.Parent = gui
	rounded(panel, 14)

	local title = Instance.new("TextLabel")
	title.BackgroundTransparency = 1
	title.Position = UDim2.new(0, 14, 0, 10)
	title.Size = UDim2.new(1, -28, 0, 28)
	title.Font = Enum.Font.GothamBold
	title.TextSize = 22
	title.TextColor3 = Color3.fromRGB(150, 200, 255)
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Text = "⚡ ABILITY SHOP & LOADOUT"
	title.Parent = panel

	balanceLabel = Instance.new("TextLabel")
	balanceLabel.BackgroundTransparency = 1
	balanceLabel.Position = UDim2.new(0, 14, 0, 38)
	balanceLabel.Size = UDim2.new(0, 200, 0, 20)
	balanceLabel.Font = Enum.Font.GothamMedium
	balanceLabel.TextSize = 15
	balanceLabel.TextColor3 = Color3.fromRGB(255, 220, 120)
	balanceLabel.TextXAlignment = Enum.TextXAlignment.Left
	balanceLabel.Text = "⚡ …"
	balanceLabel.Parent = panel

	local hint = Instance.new("TextLabel")
	hint.BackgroundTransparency = 1
	hint.AnchorPoint = Vector2.new(1, 0)
	hint.Position = UDim2.new(1, -14, 0, 40)
	hint.Size = UDim2.new(0, 200, 0, 18)
	hint.Font = Enum.Font.GothamMedium
	hint.TextSize = 12
	hint.TextColor3 = Color3.fromRGB(150, 155, 175)
	hint.TextXAlignment = Enum.TextXAlignment.Right
	hint.Text = "Owned: tap a slot to equip"
	hint.Parent = panel

	local scroll = Instance.new("ScrollingFrame")
	scroll.Position = UDim2.new(0, 10, 0, 64)
	scroll.Size = UDim2.new(1, -20, 1, -74)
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

	for order, id in AbilityConfigs.playerIds() do
		local cfg = AbilityConfigs.get(id)
		if not cfg then continue end

		local row = Instance.new("Frame")
		row.Size = UDim2.new(1, -8, 0, 64)
		row.BackgroundColor3 = Color3.fromRGB(28, 30, 42)
		row.BackgroundTransparency = 0.15
		row.BorderSizePixel = 0
		row.LayoutOrder = order
		row.Parent = scroll
		rounded(row, 10)

		local icon = Instance.new("TextLabel")
		icon.BackgroundTransparency = 1
		icon.Position = UDim2.new(0, 8, 0, 0)
		icon.Size = UDim2.new(0, 44, 1, 0)
		icon.Font = Enum.Font.GothamBold
		icon.TextSize = 26
		icon.Text = cfg.Icon
		icon.Parent = row

		local name = Instance.new("TextLabel")
		name.BackgroundTransparency = 1
		name.Position = UDim2.new(0, 56, 0, 8)
		name.Size = UDim2.new(0, 200, 0, 20)
		name.Font = Enum.Font.GothamBold
		name.TextSize = 16
		name.TextColor3 = Color3.fromRGB(235, 238, 248)
		name.TextXAlignment = Enum.TextXAlignment.Left
		name.Text = `{cfg.Name}  ·  {cfg.Cooldown}s`
		name.Parent = row

		local desc = Instance.new("TextLabel")
		desc.BackgroundTransparency = 1
		desc.Position = UDim2.new(0, 56, 0, 30)
		desc.Size = UDim2.new(0, 240, 0, 28)
		desc.Font = Enum.Font.GothamMedium
		desc.TextSize = 11
		desc.TextColor3 = Color3.fromRGB(165, 170, 190)
		desc.TextXAlignment = Enum.TextXAlignment.Left
		desc.TextYAlignment = Enum.TextYAlignment.Top
		desc.TextWrapped = true
		desc.Text = cfg.Description
		desc.Parent = row

		local buyBtn = Instance.new("TextButton")
		buyBtn.AnchorPoint = Vector2.new(1, 0.5)
		buyBtn.Position = UDim2.new(1, -10, 0.5, 0)
		buyBtn.Size = UDim2.new(0, 86, 0, 34)
		buyBtn.BackgroundColor3 = Color3.fromRGB(70, 110, 180)
		buyBtn.BorderSizePixel = 0
		buyBtn.Font = Enum.Font.GothamBold
		buyBtn.TextSize = 15
		buyBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
		buyBtn.Text = "BUY"
		buyBtn.Parent = row
		rounded(buyBtn, 8)
		buyBtn.Activated:Connect(function()
			local remote = getRemote("AbilityBuyRequest")
			if remote then
				remote:FireServer(id)
			end
		end)

		local slotBtns: { TextButton } = {}
		for slot = 1, SLOTS do
			local btn = Instance.new("TextButton")
			btn.AnchorPoint = Vector2.new(1, 0.5)
			btn.Position = UDim2.new(1, -10 - (SLOTS - slot) * 40, 0.5, 0)
			btn.Size = UDim2.new(0, 36, 0, 34)
			btn.BackgroundColor3 = Color3.fromRGB(45, 48, 64)
			btn.BorderSizePixel = 0
			btn.Font = Enum.Font.GothamBold
			btn.TextSize = 14
			btn.TextColor3 = Color3.fromRGB(190, 195, 210)
			btn.Text = SlotConfig.LABELS[slot] or tostring(slot)
			btn.Visible = false
			btn.Parent = row
			rounded(btn, 8)
			btn.Activated:Connect(function()
				local remote = getRemote("AbilityEquipRequest")
				if remote then
					remote:FireServer(id, slot)
				end
			end)
			slotBtns[slot] = btn
		end

		rowById[id] = {
			buyBtn = buyBtn,
			slotBtns = slotBtns,
			price = AbilityShopConfig.Prices[id] or AbilityShopConfig.DefaultPrice,
		}
	end
end

function AbilityShopController:Init()
	buildGui()
end

function AbilityShopController:Start()
	MenuManager.register("AbilityShop", {
		key = SHOP_KEY,
		group = "panel",
		setOpen = function(open)
			panel.Visible = open
			if open then
				refresh()
			end
		end,
	})

	-- Server verdicts land here; success or refusal, re-render from the replica
	-- (it carries the authoritative Owned/Equipped/Volts state).
	local result = getRemote("AbilityShopResult")
	if result then
		result.OnClientEvent:Connect(function()
			task.defer(refresh)
		end)
	else
		local events = ReplicatedStorage:WaitForChild("Events", 10)
		if events then
			task.spawn(function()
				local r = events:WaitForChild("AbilityShopResult", 10)
				if r and r:IsA("RemoteEvent") then
					r.OnClientEvent:Connect(function()
						task.defer(refresh)
					end)
				end
			end)
		end
	end

	DataController:OnReady(function()
		refresh()
		for _, key in { "Coins", "OwnedAbilities", "EquippedAbilities" } do
			pcall(function()
				DataController:OnChange(key, refresh)
			end)
		end
	end)
end

return AbilityShopController
