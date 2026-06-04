--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: MenuManager
--[[@description:
	ONE registry + controller for every toggleable client menu. A menu registers an id, an
	optional toggle key, an optional exclusivity `group`, and EITHER `setOpen(open)` (it owns
	its UI) OR `build(gui)` (the manager lazily builds a ScreenGui on first open). The manager
	owns the single InputBegan that routes toggle keys + Escape, so keybinds can't silently
	collide and two grouped panels can't stack.
]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

export type MenuDef = {
	key: Enum.KeyCode?,
	group: string?,
	label: string?, -- display name on the mobile launcher (defaults to a prettified id)
	displayOrder: number?,
	-- Provide exactly one of setOpen / build:
	setOpen: ((open: boolean) -> ())?, -- menu owns its own UI
	build: ((gui: ScreenGui) -> ())?, -- manager owns a ScreenGui, lazy-built on first open
	onOpen: (() -> ())?,
	onClose: (() -> ())?,
}

local MenuManager = {}

local menus: { [string]: MenuDef } = {}
local openState: { [string]: boolean } = {}
local byKey: { [Enum.KeyCode]: string } = {}
local guis: { [string]: ScreenGui } = {}
local built: { [string]: boolean } = {}
local openStack: { string } = {} -- most-recent-open last (for Escape)

-- For `build` menus: create the ScreenGui on first open and run the build fn once.
local function ensureBuilt(id: string)
	local def = menus[id]
	if not def or not def.build or built[id] then
		return
	end
	built[id] = true
	local lp = Players.LocalPlayer
	local pg = lp and lp:FindFirstChildOfClass("PlayerGui")
	if not pg then
		built[id] = false -- let it retry once PlayerGui exists
		return
	end
	local gui = Instance.new("ScreenGui")
	gui.Name = "Menu_" .. id
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.DisplayOrder = def.displayOrder or 40
	gui.Enabled = false
	gui.Parent = pg
	guis[id] = gui
	local ok, err = pcall(def.build, gui)
	if not ok then
		warn(string.format("[MenuManager] build for %q errored: %s", id, tostring(err)))
	end
end

local function show(id: string, open: boolean)
	local def = menus[id]
	if not def then
		return
	end
	if def.build then
		ensureBuilt(id)
		local gui = guis[id]
		if gui then
			gui.Enabled = open
		end
	end
	if def.setOpen then
		local ok, err = pcall(def.setOpen, open)
		if not ok then
			warn(string.format("[MenuManager] setOpen for %q errored: %s", id, tostring(err)))
		end
	end
end

local function applyOpen(id: string, open: boolean)
	local def = menus[id]
	if not def then
		warn(string.format("[MenuManager] open/close of unknown menu %q", id))
		return
	end
	if openState[id] == open then
		return
	end

	-- Exclusivity: opening a grouped menu closes the others in its group first.
	if open and def.group then
		for otherId, otherDef in menus do
			if otherId ~= id and otherDef.group == def.group and openState[otherId] then
				applyOpen(otherId, false)
			end
		end
	end

	openState[id] = open
	show(id, open)

	-- Maintain the open-stack (Escape closes the most recent).
	local idx = table.find(openStack, id)
	if idx then
		table.remove(openStack, idx)
	end
	if open then
		table.insert(openStack, id)
	end

	local hook = if open then def.onOpen else def.onClose
	if hook then
		pcall(hook)
	end
end

function MenuManager.register(id: string, def: MenuDef)
	if menus[id] then
		warn(string.format("[MenuManager] menu %q re-registered (replacing previous def)", id))
		-- drop the old key binding before rebinding below
		local old = menus[id]
		if old.key and byKey[old.key] == id then
			byKey[old.key] = nil
		end
	end
	menus[id] = def
	if openState[id] == nil then
		openState[id] = false
	end
	if def.key then
		local existing = byKey[def.key]
		if existing and existing ~= id then
			warn(string.format("[MenuManager] key %s is already bound to %q — %q now overrides it (pick distinct keys)",
				tostring(def.key), existing, id))
		end
		byKey[def.key] = id
	end
end

function MenuManager.unregister(id: string)
	if not menus[id] then
		return -- idempotent: unregistering an already-gone menu is a no-op, not a warn
	end
	applyOpen(id, false)
	local def = menus[id]
	if def and def.key and byKey[def.key] == id then
		byKey[def.key] = nil
	end
	if guis[id] then
		guis[id]:Destroy()
		guis[id] = nil
	end
	built[id] = nil
	menus[id] = nil
	openState[id] = nil
end

function MenuManager.open(id: string)
	applyOpen(id, true)
end
function MenuManager.close(id: string)
	applyOpen(id, false)
end
function MenuManager.toggle(id: string)
	applyOpen(id, not openState[id])
end
function MenuManager.isOpen(id: string): boolean
	return openState[id] == true
end
function MenuManager.closeAll()
	for id in menus do
		applyOpen(id, false)
	end
end
function MenuManager.closeGroup(group: string)
	for id, def in menus do
		if def.group == group then
			applyOpen(id, false)
		end
	end
end

-- "AbilityLoadout" -> "Ability Loadout"
local function prettify(id: string): string
	local s = (id:gsub("(%l)(%u)", "%1 %2"))
	return s
end

-- Drives the launcher list, rebuilt on open so admin-gated menus appear only while registered.
function MenuManager.listMenus(): { { id: string, label: string, key: Enum.KeyCode? } }
	local out = {}
	for id, def in menus do
		table.insert(out, { id = id, label = def.label or prettify(id), key = def.key })
	end
	table.sort(out, function(a, b)
		return a.label < b.label
	end)
	return out
end

local launcherGui: ScreenGui? = nil

-- One "☰" button (top-left) opening a tap-list of every menu; the only way to reach menus on touch. Call once.
function MenuManager.attachLauncher()
	if launcherGui then
		return
	end
	local lp = Players.LocalPlayer
	local pg = lp and lp:FindFirstChildOfClass("PlayerGui")
	if not pg then
		return
	end
	local gui = Instance.new("ScreenGui")
	gui.Name = "MenuLauncher"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 45
	gui.Parent = pg
	launcherGui = gui

	local btn = Instance.new("TextButton")
	btn.Name = "LauncherBtn"
	btn.AnchorPoint = Vector2.new(0, 0)
	btn.Position = UDim2.new(0, 16, 0, 16)
	btn.Size = UDim2.fromOffset(46, 46)
	btn.BackgroundColor3 = Color3.fromRGB(24, 25, 34)
	btn.BackgroundTransparency = 0.15
	btn.Text = "\u{2630}" -- hamburger
	btn.TextSize = 24
	btn.Font = Enum.Font.GothamBold
	btn.TextColor3 = Color3.fromRGB(220, 225, 235)
	btn.AutoButtonColor = true
	btn.Parent = gui
	local bc = Instance.new("UICorner")
	bc.CornerRadius = UDim.new(0, 12)
	bc.Parent = btn

	local list = Instance.new("Frame")
	list.Name = "List"
	list.AnchorPoint = Vector2.new(0, 0)
	list.Position = UDim2.new(0, 16, 0, 70)
	list.Size = UDim2.new(0, 210, 0, 0)
	list.AutomaticSize = Enum.AutomaticSize.Y
	list.BackgroundColor3 = Color3.fromRGB(15, 16, 22)
	list.BackgroundTransparency = 0.1
	list.BorderSizePixel = 0
	list.Visible = false
	list.Parent = gui
	local lc = Instance.new("UICorner")
	lc.CornerRadius = UDim.new(0, 10)
	lc.Parent = list
	local ll = Instance.new("UIListLayout")
	ll.Padding = UDim.new(0, 4)
	ll.SortOrder = Enum.SortOrder.LayoutOrder
	ll.Parent = list
	local lpad = Instance.new("UIPadding")
	lpad.PaddingTop = UDim.new(0, 6)
	lpad.PaddingBottom = UDim.new(0, 6)
	lpad.PaddingLeft = UDim.new(0, 6)
	lpad.PaddingRight = UDim.new(0, 6)
	lpad.Parent = list

	local function rebuild()
		for _, ch in list:GetChildren() do
			if ch:IsA("TextButton") then
				ch:Destroy()
			end
		end
		for i, m in MenuManager.listMenus() do
			local row = Instance.new("TextButton")
			row.Size = UDim2.new(1, 0, 0, 30)
			row.BackgroundColor3 = Color3.fromRGB(35, 38, 50)
			row.BorderSizePixel = 0
			row.AutoButtonColor = true
			row.Font = Enum.Font.GothamMedium
			row.TextSize = 13
			row.TextColor3 = Color3.fromRGB(225, 230, 240)
			row.TextXAlignment = Enum.TextXAlignment.Left
			row.LayoutOrder = i
			local hint = if m.key then "  (" .. m.key.Name .. ")" else ""
			row.Text = "  " .. m.label .. hint
			row.Parent = list
			local rc = Instance.new("UICorner")
			rc.CornerRadius = UDim.new(0, 6)
			rc.Parent = row
			row.Activated:Connect(function()
				list.Visible = false
				MenuManager.toggle(m.id)
			end)
		end
	end

	btn.Activated:Connect(function()
		if list.Visible then
			list.Visible = false
		else
			rebuild()
			list.Visible = true
		end
	end)
end

UserInputService.InputBegan:Connect(function(input, gameProcessed)
	-- Escape closes the most-recent menu, even when gameProcessed (an open menu is exactly when Escape should dismiss it).
	if input.KeyCode == Enum.KeyCode.Escape then
		local top = openStack[#openStack]
		if top then
			applyOpen(top, false)
		end
		return
	end
	if gameProcessed then
		return
	end -- typing in a TextBox, etc. — don't fire menu hotkeys
	local id = byKey[input.KeyCode]
	if id then
		MenuManager.toggle(id)
	end
end)

return MenuManager
