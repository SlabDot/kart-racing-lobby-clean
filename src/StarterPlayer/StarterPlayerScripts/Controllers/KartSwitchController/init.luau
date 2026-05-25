--!strict
--@title: KartSwitchController
--@author: wharkk
--@date: 05/25/26
--[[@description:
	Minimal client-side kart selection UI.

	On :Start (after DataController is ready) builds a hidden ScreenGui
	in PlayerGui with a centered Frame + ScrollingFrame containing one
	TextButton per owned kart (read from DataController:Get("OwnedKarts")).
	The currently equipped kart (DataController:Get("EquippedKart")) is
	highlighted. Tab toggles the frame's visibility (UserInputService,
	gameProcessedEvent guarded). Clicking a button fires
	ZapClient.KartEquipRequest with the kartId, but only if the Zap
	codegen has produced ReplicatedStorage.ZapClient with that event.
	Otherwise we warn loudly and do nothing — UI is fully tolerant of
	a pre-codegen workspace.

	Refresh:
	  - OnChange("EquippedKart", ...) re-applies highlight colors.
	  - OnChange("OwnedKarts", ...) rebuilds buttons.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local DataController = require(script.Parent:WaitForChild("DataController"))

local BG_COLOR = Color3.fromRGB(20, 20, 28)
local BG_TRANSPARENCY = 0.2
local BUTTON_COLOR = Color3.fromRGB(40, 40, 55)
local EQUIPPED_COLOR = Color3.fromRGB(70, 110, 80)
local TEXT_COLOR = Color3.fromRGB(235, 235, 240)

local KartSwitchController = {}

local screenGui: ScreenGui? = nil
local rootFrame: Frame? = nil
local scrollFrame: ScrollingFrame? = nil
local buttons: { [string]: TextButton } = {}

local function tryGetZapClient(): any?
	local mod = ReplicatedStorage:FindFirstChild("ZapClient")
	if not mod or not mod:IsA("ModuleScript") then
		return nil
	end
	local ok, zap = pcall(require, mod)
	if not ok then return nil end
	return zap
end

local function fireEquipRequest(kartId: string)
	local zap = tryGetZapClient()
	if not zap or not zap.KartEquipRequest or type(zap.KartEquipRequest.Fire) ~= "function" then
		warn("[KartSwitch] Zap codegen has not been run; KartEquipRequest unavailable")
		return
	end
	zap.KartEquipRequest.Fire(kartId)
end

local function applyHighlight()
	local equipped = DataController:Get("EquippedKart")
	for kartId, btn in buttons do
		if kartId == equipped then
			btn.BackgroundColor3 = EQUIPPED_COLOR
		else
			btn.BackgroundColor3 = BUTTON_COLOR
		end
	end
end

local function clearButtons()
	for _, btn in buttons do
		btn:Destroy()
	end
	buttons = {}
end

local function buildButtons()
	if not scrollFrame then return end
	clearButtons()

	local owned = DataController:Get("OwnedKarts")
	if type(owned) ~= "table" then
		owned = {}
	end

	local count = 0
	for i, kartId in owned :: { string } do
		if type(kartId) ~= "string" then continue end
		count += 1

		local btn = Instance.new("TextButton")
		btn.Name = "Kart_" .. kartId
		btn.Size = UDim2.new(1, -8, 0, 44)
		btn.BackgroundColor3 = BUTTON_COLOR
		btn.BorderSizePixel = 0
		btn.AutoButtonColor = false
		btn.Text = kartId
		btn.TextColor3 = TEXT_COLOR
		btn.TextSize = 18
		btn.Font = Enum.Font.GothamMedium
		btn.LayoutOrder = i

		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0, 6)
		corner.Parent = btn

		btn.Activated:Connect(function()
			fireEquipRequest(kartId)
		end)

		btn.Parent = scrollFrame
		buttons[kartId] = btn
	end

	scrollFrame.CanvasSize = UDim2.new(0, 0, 0, count * (44 + 6) + 6)
	applyHighlight()
end

local function buildGui()
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui") :: PlayerGui

	local existing = playerGui:FindFirstChild("KartSwitchGui")
	if existing then existing:Destroy() end

	local gui = Instance.new("ScreenGui")
	gui.Name = "KartSwitchGui"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.Parent = playerGui

	local frame = Instance.new("Frame")
	frame.Name = "Root"
	frame.AnchorPoint = Vector2.new(0.5, 0.5)
	frame.Position = UDim2.fromScale(0.5, 0.5)
	frame.Size = UDim2.fromOffset(360, 480)
	frame.BackgroundColor3 = BG_COLOR
	frame.BackgroundTransparency = BG_TRANSPARENCY
	frame.BorderSizePixel = 0
	frame.Visible = false
	frame.Parent = gui

	local frameCorner = Instance.new("UICorner")
	frameCorner.CornerRadius = UDim.new(0, 10)
	frameCorner.Parent = frame

	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.BackgroundTransparency = 1
	title.Position = UDim2.fromOffset(0, 8)
	title.Size = UDim2.new(1, 0, 0, 28)
	title.Font = Enum.Font.GothamBold
	title.Text = "Select Kart"
	title.TextSize = 20
	title.TextColor3 = TEXT_COLOR
	title.Parent = frame

	local scroll = Instance.new("ScrollingFrame")
	scroll.Name = "List"
	scroll.Position = UDim2.fromOffset(8, 44)
	scroll.Size = UDim2.new(1, -16, 1, -52)
	scroll.BackgroundTransparency = 1
	scroll.BorderSizePixel = 0
	scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
	scroll.ScrollBarThickness = 6
	scroll.Parent = frame

	local listLayout = Instance.new("UIListLayout")
	listLayout.FillDirection = Enum.FillDirection.Vertical
	listLayout.SortOrder = Enum.SortOrder.LayoutOrder
	listLayout.Padding = UDim.new(0, 6)
	listLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	listLayout.Parent = scroll

	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, 4)
	padding.PaddingBottom = UDim.new(0, 4)
	padding.Parent = scroll

	screenGui = gui
	rootFrame = frame
	scrollFrame = scroll
end

local function toggleVisible()
	if not rootFrame then return end
	rootFrame.Visible = not rootFrame.Visible
end

function KartSwitchController:Init()
end

function KartSwitchController:Start()
	DataController:OnReady(function()
		buildGui()
		buildButtons()

		-- Tab toggles visibility. UserInputService directly, NOT InputGather,
		-- since this is UI input and not part of the kart driving inputs.
		UserInputService.InputBegan:Connect(function(input, gameProcessedEvent)
			if gameProcessedEvent then return end
			if input.KeyCode == Enum.KeyCode.Tab then
				toggleVisible()
			end
		end)

		local okEquipped = pcall(function()
			DataController:OnChange("EquippedKart", function(_new, _old)
				applyHighlight()
			end)
		end)
		local okOwned = pcall(function()
			DataController:OnChange("OwnedKarts", function(_new, _old)
				buildButtons()
			end)
		end)

		if not okEquipped or not okOwned then
			-- TODO: DataController:OnChange path failed (likely missing or
			-- the underlying Replica :OnSet has a different shape for these
			-- keys). Falling back to a 1Hz poll so the UI still refreshes.
			-- Replace with proper subscriptions once the data shape is
			-- confirmed.
			warn("[KartSwitch] OnChange subscription failed; falling back to 1Hz poll")
			task.spawn(function()
				local lastEquipped = DataController:Get("EquippedKart")
				local lastOwnedKey = ""
				while true do
					task.wait(1)
					local eq = DataController:Get("EquippedKart")
					if eq ~= lastEquipped then
						lastEquipped = eq
						applyHighlight()
					end
					local owned = DataController:Get("OwnedKarts")
					local key = ""
					if type(owned) == "table" then
						for _, v in owned :: { any } do
							key ..= tostring(v) .. "|"
						end
					end
					if key ~= lastOwnedKey then
						lastOwnedKey = key
						buildButtons()
					end
				end
			end)
		end
	end)
end

return KartSwitchController
