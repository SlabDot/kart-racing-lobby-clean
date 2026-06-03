--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: KartSwitchHUD
--[[
	Dev / test panel for hot-swapping the local player's kart without
	going through the chat-command path (/equipkart) or the legacy
	KartSwitchController center-screen modal.

	Behavior:
	  * Reads the kart catalog via KartConfigs.allDescriptors() — one
	    button per registered kart, rendered "<Icon> <Name>".
	  * Filters to OwnedKarts from DataController when available so the
	    panel matches what the server will actually let through. Falls
	    back to the full catalog if DataController isn't ready (or the
	    field is missing), so a partially-loaded session still works.
	  * Click → fires ReplicatedStorage.Events.KartEquipRequest with the
	    kartId. Server is the source of truth; if the remote isn't
	    replicated yet the click is a silent no-op.
	  * Active button is highlighted (green tint) whenever the local
	    kart Model in workspace.Karts has a KartId attribute matching
	    that button. Re-paints on KartId attribute change AND on kart
	    Model re-spawn (server destroys + re-clones on equip).

	Lives client-side. Toggles with `K` so the panel stays out of the
	way during normal play. Stacks below TeamSwitchHUD on the right
	edge to avoid overlap.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Karts = require(ReplicatedStorage:WaitForChild("Shared")
	:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("Karts"))
local KartConfigs = require(ReplicatedStorage:WaitForChild("Shared")
	:WaitForChild("Kart"):WaitForChild("KartConfigs"))
local DataController = require(script.Parent.Parent:WaitForChild("DataController"))

local TOGGLE_KEY = Enum.KeyCode.K
local EQUIP_REMOTE_NAME = "KartEquipRequest"

local INACTIVE_BG = Color3.fromRGB(40, 40, 44)
local ACTIVE_BG = Color3.fromRGB(70, 130, 80)
local INACTIVE_TEXT = Color3.fromRGB(220, 220, 230)
local ACTIVE_TEXT = Color3.fromRGB(20, 20, 20)

type Descriptor = {
	Id: string,
	Name: string,
	Description: string,
	Icon: string,
}

local KartSwitchHUD = {}

local screenGui: ScreenGui? = nil
local panel: Frame? = nil
local buttons: { [string]: TextButton } = {}
local kartAttrConn: RBXScriptConnection? = nil

local function findEquipRemote(): RemoteEvent?
	local events = ReplicatedStorage:FindFirstChild("Events")
	if not events then return nil end
	local r = events:FindFirstChild(EQUIP_REMOTE_NAME)
	return if r and r:IsA("RemoteEvent") then r :: RemoteEvent else nil
end

local function ownedKartSet(): { [string]: true }?
	local ok, owned = pcall(function()
		return DataController:Get("OwnedKarts")
	end)
	if not ok or type(owned) ~= "table" then return nil end
	local set: { [string]: true } = {}
	local n = 0
	for _, id in owned :: { any } do
		if type(id) == "string" then
			set[id] = true
			n += 1
		end
	end
	if n == 0 then return nil end
	return set
end

local function buttonText(desc: Descriptor): string
	if desc.Icon and #desc.Icon > 0 then
		return string.format("%s %s", desc.Icon, desc.Name)
	end
	return desc.Name
end

local function highlightActive(activeKartId: string?)
	for kartId, btn in buttons do
		local isActive = kartId == activeKartId
		btn.BackgroundColor3 = if isActive then ACTIVE_BG else INACTIVE_BG
		btn.TextColor3 = if isActive then ACTIVE_TEXT else INACTIVE_TEXT
	end
end

local function currentKartId(): string?
	local lp = Players.LocalPlayer
	if not lp then return nil end
	local kart = Karts.findByOwner(lp.UserId)
	if not kart then return nil end
	local id = kart:GetAttribute("KartId")
	return if typeof(id) == "string" then id :: string else nil
end

local function watchLocalKart()
	if kartAttrConn then kartAttrConn:Disconnect(); kartAttrConn = nil end
	local lp = Players.LocalPlayer
	if not lp then return end
	local kart = Karts.findByOwner(lp.UserId)
	if not kart then
		highlightActive(nil)
		return
	end
	highlightActive(currentKartId())
	kartAttrConn = kart:GetAttributeChangedSignal("KartId"):Connect(function()
		highlightActive(currentKartId())
	end)
end

local function visibleDescriptors(): { Descriptor }
	local all = KartConfigs.allDescriptors()
	local owned = ownedKartSet()
	if not owned then
		return all
	end
	local out: { Descriptor } = {}
	for _, desc in all do
		if owned[desc.Id] then
			table.insert(out, desc)
		end
	end
	-- Defensive: if the profile somehow has OwnedKarts but none match
	-- the catalog, show the full catalog so the tester isn't locked
	-- out. The server will still gate the actual equip.
	if #out == 0 then return all end
	return out
end

local function clearButtons()
	for _, btn in buttons do
		btn:Destroy()
	end
	buttons = {}
end

local function rebuildButtons()
	if not panel then return end
	clearButtons()

	local remote = findEquipRemote()
	for i, desc in visibleDescriptors() do
		local btn = Instance.new("TextButton")
		btn.Name = "Kart_" .. desc.Id
		btn.LayoutOrder = i
		btn.Size = UDim2.new(1, 0, 0, 30)
		btn.AutoButtonColor = true
		btn.Font = Enum.Font.GothamBold
		btn.TextSize = 13
		btn.Text = buttonText(desc)
		btn.TextXAlignment = Enum.TextXAlignment.Center
		btn.BackgroundColor3 = INACTIVE_BG
		btn.TextColor3 = INACTIVE_TEXT
		btn.BorderSizePixel = 0
		btn.Parent = panel
		local bc = Instance.new("UICorner"); bc.CornerRadius = UDim.new(0, 4); bc.Parent = btn
		buttons[desc.Id] = btn
		btn.MouseButton1Click:Connect(function()
			-- Re-resolve remote per-click in case it replicated after
			-- panel build. Defensive against missing remote: silent
			-- no-op, no error. Hook up the equip RPC once it exists.
			local r = remote or findEquipRemote()
			if r then
				r:FireServer(desc.Id)
			end
		end)
	end

	highlightActive(currentKartId())
end

local function build()
	if screenGui then return end
	local lp = Players.LocalPlayer
	if not lp then return end

	screenGui = Instance.new("ScreenGui")
	screenGui.Name = "KartSwitchHUD"
	screenGui.ResetOnSpawn = false
	screenGui.IgnoreGuiInset = true
	screenGui.Parent = lp:WaitForChild("PlayerGui")

	-- Top-right edge, stacked BELOW TeamSwitchHUD. TeamSwitchHUD lives
	-- at (1, -16, 0, 80) with size (120, 168) → bottom edge at y≈248.
	-- Anchor ours at y=260 to leave a small gap.
	local frame = Instance.new("Frame")
	frame.Name = "Panel"
	frame.AnchorPoint = Vector2.new(1, 0)
	frame.Position = UDim2.new(1, -16, 0, 260)
	frame.Size = UDim2.new(0, 160, 0, 240)
	frame.BackgroundColor3 = Color3.fromRGB(20, 20, 24)
	frame.BackgroundTransparency = 0.15
	frame.BorderSizePixel = 0
	frame.AutomaticSize = Enum.AutomaticSize.Y
	frame.Parent = screenGui
	local pc = Instance.new("UICorner"); pc.CornerRadius = UDim.new(0, 6); pc.Parent = frame
	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 8); pad.PaddingBottom = UDim.new(0, 8)
	pad.PaddingLeft = UDim.new(0, 8); pad.PaddingRight = UDim.new(0, 8)
	pad.Parent = frame
	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 6)
	layout.Parent = frame

	local title = Instance.new("TextLabel")
	title.LayoutOrder = 0
	title.BackgroundTransparency = 1
	title.Size = UDim2.new(1, 0, 0, 18)
	title.Font = Enum.Font.GothamBold
	title.TextSize = 12
	title.TextColor3 = Color3.fromRGB(220, 220, 220)
	title.Text = "KART (K to toggle)"
	title.Parent = frame

	panel = frame

	rebuildButtons()
	watchLocalKart()

	-- The local kart Model is destroyed + re-cloned on equip / respawn.
	-- Re-watch on Karts-folder ChildAdded so the highlight follows the
	-- new Model.
	local kartsFolder = Workspace:WaitForChild("Karts")
	kartsFolder.ChildAdded:Connect(function(child)
		if child:IsA("Model") and child:GetAttribute("OwnerUserId") == lp.UserId then
			watchLocalKart()
		end
	end)

	-- React to OwnedKarts changing (grant/revoke) by rebuilding the
	-- list. Wrapped in pcall like KartSwitchController does — different
	-- Replica shapes for different keys.
	pcall(function()
		DataController:OnChange("OwnedKarts", function(_new, _old)
			rebuildButtons()
		end)
	end)
end

function KartSwitchHUD.start()
	-- Wait for DataController so the OwnedKarts filter is meaningful
	-- on first paint. If it never readies (degenerate case), still
	-- build after a short timeout so the panel is at least usable.
	task.spawn(function()
		local readied = false
		pcall(function()
			DataController:OnReady(function()
				readied = true
				build()
			end)
		end)
		task.wait(2)
		if not readied then
			build()
		end
	end)

	UserInputService.InputBegan:Connect(function(input, processed)
		if processed then return end
		if input.KeyCode == TOGGLE_KEY and screenGui then
			screenGui.Enabled = not screenGui.Enabled
		end
	end)
end

return KartSwitchHUD
