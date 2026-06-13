--!strict
--@title: AdminPanel
--[[@description:
	Admin "chaos" panel for messing with other players' karts. Three tabs: Actions
	(teleport/swap/launch/speed/freeze/reset), Abilities (force any catalog ability
	onto the target), Combos (preset chains). A header Intensity selector scales the
	direct actions. Everything funnels to ONE remote, AdminActionRequest(payload);
	the server re-checks admin authority and owns all tuning, so this UI is a dumb
	sender (spoofing the client IsAdmin attribute buys nothing). Toggle with P or the
	floating button (both admin-gated); the window drags by its header.

	The VISUALS are AUTHORED at StarterGui.AdminPanel; this driver FINDS that tree and
	drives it. Repeated rows clone authored hidden templates:
	  TargetCol.TargetScroll.TargetRowTemplate      -- one target row (per player + EVERYONE)
	  Content.Actions.Scroll.ActionCardTemplate     -- one action card (per direct action)
	  Content.Abilities.Scroll.AbilityBtnTemplate   -- one ability button (per catalog ability)
	  Content.Combos.Scroll.ComboBtnTemplate        -- one combo button (per preset)
	Missing structure → the panel disables gracefully. Restyle freely in Studio.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local AbilityConfigs = require(ReplicatedStorage.Shared.Abilities)
local MenuManager = require(script.Parent.Parent:WaitForChild("MenuManager"))
local HudScale = require(script.Parent.Parent:WaitForChild("HudScale"))

local AdminPanel = {}

export type Handle = { detach: () -> () }

local TOGGLE_KEY = Enum.KeyCode.P
local EVERYONE = "all" -- sentinel target meaning "every player in the server"
local INTENSITY_NAMES = { "Mild", "Wild", "Insane" }

-- Palette (selection / state tinting applied at runtime; static look is authored)
local CARD = Color3.fromRGB(31, 34, 48)
local CARD_SEL = Color3.fromRGB(55, 42, 64)
local STROKE = Color3.fromRGB(46, 50, 68)
local SUBTLE = Color3.fromRGB(143, 150, 170)
local MAGENTA = Color3.fromRGB(236, 72, 153)
local CYAN = Color3.fromRGB(56, 189, 248)
local AMBER = Color3.fromRGB(251, 191, 36)
local RED = Color3.fromRGB(248, 96, 96)
local GREEN = Color3.fromRGB(74, 222, 128)
local VIOLET = Color3.fromRGB(167, 139, 250)

-- Direct-action catalog (Actions tab). `id` is the server action name.
local MOVE_ACTIONS = {
	{ id = "bringToMe", icon = "🧲", label = "Bring to Me", color = CYAN },
	{ id = "goTo", icon = "🏃", label = "Go to Them", color = CYAN },
	{ id = "swap", icon = "🔀", label = "Swap w/ Me", color = VIOLET },
	{ id = "shuffle", icon = "🎲", label = "Shuffle All", color = VIOLET },
	{ id = "launch", icon = "🚀", label = "Launch", color = RED },
	{ id = "scramble", icon = "🌀", label = "TP Spam", color = RED },
	{ id = "bomb", icon = "💣", label = "Giant Bomb", color = RED },
	{ id = "rocketRain", icon = "☄️", label = "Rocket Rain", color = RED },
}
local STATE_ACTIONS = {
	{ id = "speed", icon = "⚡", label = "Speed Hack", color = AMBER },
	{ id = "cooldown", icon = "⏱️", label = "Cooldown %", color = AMBER },
	{ id = "slow", icon = "🐌", label = "Slow", color = AMBER },
	{ id = "freeze", icon = "🧊", label = "Freeze", color = CYAN },
	{ id = "reset", icon = "🧹", label = "Reset", color = GREEN },
}

-- Combo presets (Combos tab).
local COMBOS = {
	{ name = "Tiny Terror", icon = "🤏", seq = { "MiniMode", "Shockwave" } },
	{ name = "Yeet", icon = "🚀", seq = { "Jump", "Shockwave" } },
	{ name = "Big Bully", icon = "🦣", seq = { "GiantMode" } },
	{ name = "Comedy Hour", icon = "🤡", seq = { "DiscoFever", "FartCloud", "Earthquake" } },
	{ name = "Punch & Peel", icon = "🥊", seq = { "BoxingGlove", "BananaPeel" } },
	{ name = "Full Chaos", icon = "🌀", seq = { "MiniMode", "Jump", "Shockwave", "OilSpill" } },
}

local function findRemote(name: string): RemoteEvent?
	local events = ReplicatedStorage:FindFirstChild("Events")
	if not events then return nil end
	local r = events:FindFirstChild(name)
	return if r and r:IsA("RemoteEvent") then r else nil
end

function AdminPanel.attach(): Handle
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui") :: PlayerGui
	local conns: { RBXScriptConnection } = {}
	local clones: { Instance } = {} -- cloned rows/cards/buttons, torn down on detach

	-- Authored GUI (StarterGui.AdminPanel). Missing structure → disable gracefully.
	local gui = playerGui:WaitForChild("AdminPanel", 10) :: ScreenGui?
	local toggleBtn = gui and gui:FindFirstChild("ToggleBtn") :: TextButton?
	local window = gui and gui:FindFirstChild("Window") :: Frame?
	local header = window and window:FindFirstChild("Header") :: Frame?
	local subLbl = header and header:FindFirstChild("Subtitle") :: TextLabel?
	local intCtrl = header and header:FindFirstChild("IntensityCtrl") :: Frame?
	local closeBtn = header and header:FindFirstChild("CloseBtn") :: TextButton?
	local body = window and window:FindFirstChild("Body") :: Frame?
	local targetCol = body and body:FindFirstChild("TargetCol") :: Frame?
	local targetScroll = targetCol and targetCol:FindFirstChild("TargetScroll") :: ScrollingFrame?
	local targetRowTemplate = targetScroll and targetScroll:FindFirstChild("TargetRowTemplate") :: TextButton?
	local everyoneRow = targetScroll and targetScroll:FindFirstChild("EveryoneRow") :: TextButton?
	local rightCol = body and body:FindFirstChild("RightCol") :: Frame?
	local tabBar = rightCol and rightCol:FindFirstChild("TabBar") :: Frame?
	local content = rightCol and rightCol:FindFirstChild("Content") :: Frame?
	local status = rightCol and rightCol:FindFirstChild("Status") :: TextLabel?
	if not (gui and toggleBtn and window and header and subLbl and intCtrl and closeBtn
		and body and targetCol and targetScroll and targetRowTemplate and everyoneRow
		and rightCol and tabBar and content and status) then
		warn("[AdminPanel] StarterGui.AdminPanel missing expected structure; panel disabled")
		if gui then gui.Enabled = false end
		return { detach = function() end }
	end

	-- Shrink the window on small / mobile viewports (designed at ~1280×800).
	HudScale.attach(window, { min = 0.6, max = 1.0 })

	local selectedTarget: (number | string) = EVERYONE
	local intensity = 2 -- default Wild
	local amountBox: TextBox? = nil -- optional explicit magnitude for Speed / Launch
	local refreshTargets: () -> () = function() end
	local refreshIntensity: () -> () = function() end
	local setStatus: (msg: string, good: boolean?) -> () = function() end

	-- Intensity segmented control (pills authored as Pill1..Pill3).
	local intPills: { TextButton } = {}
	for lvl = 1, 3 do
		local pill = intCtrl:FindFirstChild("Pill" .. lvl) :: TextButton?
		if pill then
			intPills[lvl] = pill
			table.insert(conns, pill.Activated:Connect(function()
				intensity = lvl
				refreshIntensity()
			end))
		end
	end
	refreshIntensity = function()
		for lvl, pill in intPills do
			local on = lvl == intensity
			pill.BackgroundColor3 = if on then MAGENTA else CARD
			pill.TextColor3 = if on then Color3.fromRGB(255, 255, 255) else SUBTLE
		end
	end

	-- Drag the window by the header background.
	do
		local dragging, dragStart, startPos = false, Vector2.zero, window.Position
		table.insert(conns, header.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1
				or input.UserInputType == Enum.UserInputType.Touch then
				dragging = true
				dragStart = input.Position
				startPos = window.Position
			end
		end))
		table.insert(conns, header.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1
				or input.UserInputType == Enum.UserInputType.Touch then
				dragging = false
			end
		end))
		table.insert(conns, UserInputService.InputChanged:Connect(function(input)
			if not dragging then return end
			if input.UserInputType == Enum.UserInputType.MouseMovement
				or input.UserInputType == Enum.UserInputType.Touch then
				local d = input.Position - dragStart
				window.Position = UDim2.new(
					startPos.X.Scale, startPos.X.Offset + d.X,
					startPos.Y.Scale, startPos.Y.Offset + d.Y)
			end
		end))
	end

	setStatus = function(msg: string, good: boolean?)
		status.Text = msg
		status.TextColor3 = if good == false then RED elseif good == true then GREEN else SUBTLE
	end

	-- Target/intensity-aware label + send.
	local function targetLabel(): string
		if selectedTarget == EVERYONE then return "EVERYONE" end
		local p = Players:GetPlayerByUserId(selectedTarget :: number)
		return if p then p.DisplayName else tostring(selectedTarget)
	end

	local function send(payload: { [string]: any })
		local remote = findRemote("AdminActionRequest")
		if not remote then
			setStatus("AdminActionRequest remote not ready yet", false)
			return
		end
		payload.target = selectedTarget
		payload.intensity = intensity
		if amountBox then
			local n = tonumber(amountBox.Text)
			if n then payload.amount = n end
		end
		remote:FireServer(payload)
	end

	-- Tab plumbing. Pages are authored under Content; tab buttons as Tab<Name>.
	local pages: { [string]: Frame } = {}
	local tabBtns: { [string]: TextButton } = {}
	local currentTab = "Actions"

	local function setTab(name: string)
		currentTab = name
		for n, page in pages do
			page.Visible = (n == name)
		end
		for n, btn in tabBtns do
			local on = n == name
			btn.BackgroundColor3 = if on then MAGENTA else CARD
			btn.TextColor3 = if on then Color3.fromRGB(255, 255, 255) else SUBTLE
		end
	end

	for _, name in { "Actions", "Abilities", "Combos" } do
		local page = content:FindFirstChild(name) :: Frame?
		local btn = tabBar:FindFirstChild("Tab" .. name) :: TextButton?
		if page then pages[name] = page end
		if btn then
			tabBtns[name] = btn
			table.insert(conns, btn.Activated:Connect(function()
				setTab(name)
			end))
		end
	end

	-- Clone the authored action card; binds the icon/label/color bar + click.
	local function makeActionCard(parent: Instance, template: TextButton, icon: string, text: string, color: Color3, onClick: () -> ())
		local card = template:Clone()
		card.Name = "Card_" .. text
		card.Visible = true
		card.Parent = parent
		table.insert(clones, card)
		local bar = card:FindFirstChild("Bar") :: Frame?
		if bar then bar.BackgroundColor3 = color end
		local ic = card:FindFirstChild("Icon") :: TextLabel?
		if ic then ic.Text = icon end
		local tx = card:FindFirstChild("ActionLabel") :: TextLabel?
		if tx then tx.Text = text end
		table.insert(conns, card.Activated:Connect(onClick))
	end

	-- ACTIONS page
	do
		local page = pages.Actions
		local scroll = page and page:FindFirstChild("Scroll") :: ScrollingFrame?
		local cardTemplate = scroll and scroll:FindFirstChild("ActionCardTemplate") :: TextButton?
		if scroll and cardTemplate then
			-- Clear any authored visible example cards (stale placeholders).
			for _, grid in scroll:GetChildren() do
				if grid:IsA("Frame") and grid:FindFirstChildOfClass("UIGridLayout") then
					for _, child in grid:GetChildren() do
						if child:IsA("TextButton") then child:Destroy() end
					end
				end
			end

			local function fill(gridName: string, actions: { any })
				local grid = scroll:FindFirstChild(gridName) :: Frame?
				if not grid then return end
				for _, a in actions do
					makeActionCard(grid, cardTemplate, a.icon, a.label, a.color, function()
						send({ action = a.id })
						setStatus(string.format("%s %s → %s (%s)", a.icon, a.label, targetLabel(), INTENSITY_NAMES[intensity]), true)
					end)
				end
			end
			fill("MovementGrid", MOVE_ACTIONS)
			fill("StateGrid", STATE_ACTIONS)

			-- Explicit magnitude box (used by Speed / Launch; blank = intensity tier).
			amountBox = scroll:FindFirstChild("AmountBox") :: TextBox?

			-- God mode.
			local powGrid = scroll:FindFirstChild("PowerGrid") :: Frame?
			if powGrid then
				makeActionCard(powGrid, cardTemplate, "🛡", "God ON", GREEN, function()
					send({ action = "god", on = true })
					setStatus(string.format("🛡 God ON → %s", targetLabel()), true)
				end)
				makeActionCard(powGrid, cardTemplate, "💀", "God OFF", RED, function()
					send({ action = "god", on = false })
					setStatus(string.format("💀 God OFF → %s", targetLabel()))
				end)
			end

			-- Size: forces the proven Giant / Mini abilities (visual + hitbox + spectator-synced).
			local sizeGrid = scroll:FindFirstChild("SizeGrid") :: Frame?
			if sizeGrid then
				makeActionCard(sizeGrid, cardTemplate, "🦣", "Make Giant", VIOLET, function()
					send({ action = "ability", abilityId = "GiantMode" })
					setStatus(string.format("🦣 Giant → %s", targetLabel()), true)
				end)
				makeActionCard(sizeGrid, cardTemplate, "🐜", "Make Tiny", VIOLET, function()
					send({ action = "ability", abilityId = "MiniMode" })
					setStatus(string.format("🐜 Tiny → %s", targetLabel()), true)
				end)
				makeActionCard(sizeGrid, cardTemplate, "📐", "Resize [x]", VIOLET, function()
					send({ action = "size" })
					setStatus(string.format("📐 Resize → %s  (AMOUNT = scale, e.g. 2 or 0.5)", targetLabel()), true)
				end)
			end

			-- More: fly / wheels / delete-restore car / give car / ability slots.
			local moreGrid = scroll:FindFirstChild("MoreGrid") :: Frame?
			if moreGrid then
				makeActionCard(moreGrid, cardTemplate, "🦅", "Fly [x]", CYAN, function()
					send({ action = "fly" })
					setStatus(string.format("🦅 Fly → %s  (Reset = land)", targetLabel()), true)
				end)
				makeActionCard(moreGrid, cardTemplate, "🛞", "Remove Wheels", AMBER, function()
					send({ action = "removeWheels" })
					setStatus(string.format("🛞 wheels off → %s", targetLabel()), true)
				end)
				makeActionCard(moreGrid, cardTemplate, "🔧", "Add Wheels", GREEN, function()
					send({ action = "addWheels" })
					setStatus(string.format("🔧 wheels back → %s", targetLabel()), true)
				end)
				makeActionCard(moreGrid, cardTemplate, "🚮", "Delete Car", RED, function()
					send({ action = "deleteCar" })
					setStatus(string.format("🚮 car gone → %s  (walk!)", targetLabel()), true)
				end)
				makeActionCard(moreGrid, cardTemplate, "🚗", "Restore Car", GREEN, function()
					send({ action = "restoreCar" })
					setStatus(string.format("🚗 car back → %s", targetLabel()), true)
				end)
				makeActionCard(moreGrid, cardTemplate, "🏎️", "Give Default", VIOLET, function()
					send({ action = "changeCar", kartId = "Default" })
					setStatus(string.format("🏎️ Default → %s", targetLabel()), true)
				end)
				makeActionCard(moreGrid, cardTemplate, "🚙", "Give Heavy", VIOLET, function()
					send({ action = "changeCar", kartId = "Heavy" })
					setStatus(string.format("🚙 Heavy → %s", targetLabel()), true)
				end)
				makeActionCard(moreGrid, cardTemplate, "🎰", "Ability Slots", AMBER, function()
					send({ action = "slots" })
					setStatus(string.format("🎰 slots → %s  (AMOUNT = count)", targetLabel()), true)
				end)
			end

			-- Server-wide announcement.
			local annRow = scroll:FindFirstChild("AnnounceRow") :: Frame?
			local annBox = annRow and annRow:FindFirstChild("AnnounceBox") :: TextBox?
			local annBtn = annRow and annRow:FindFirstChild("AnnounceBtn") :: TextButton?
			if annBox and annBtn then
				table.insert(conns, annBtn.Activated:Connect(function()
					if #annBox.Text == 0 then
						setStatus("Type a message first", false)
						return
					end
					send({ action = "announce", text = annBox.Text })
					annBox.Text = ""
				end))
			end
		end
	end

	-- ABILITIES page
	do
		local page = pages.Abilities
		local scroll = page and page:FindFirstChild("Scroll") :: ScrollingFrame?
		local btnTemplate = scroll and scroll:FindFirstChild("AbilityBtnTemplate") :: TextButton?
		if scroll and btnTemplate then
			-- Clear authored example buttons (stale placeholders) from the grids.
			for _, grid in scroll:GetChildren() do
				if grid:IsA("Frame") and grid:FindFirstChildOfClass("UIGridLayout") then
					for _, child in grid:GetChildren() do
						if child:IsA("TextButton") then child:Destroy() end
					end
				end
			end

			local function abilityButton(parent: Instance, id: string, cfg: any, adminOnly: boolean)
				local btn = btnTemplate:Clone()
				btn.Name = "Ability_" .. id
				btn.Visible = true
				btn.Text = string.format("  %s  %s", cfg.Icon, cfg.Name)
				btn.Parent = parent
				table.insert(clones, btn)
				local s = btn:FindFirstChildOfClass("UIStroke")
				if s then s.Color = (if adminOnly then MAGENTA else STROKE) end
				table.insert(conns, btn.Activated:Connect(function()
					send({ action = "ability", abilityId = id })
					setStatus(string.format("⚡ %s → %s", cfg.Name, targetLabel()), true)
				end))
			end

			local function abilitySection(gridName: string, ids: { string }, adminOnly: boolean)
				local grid = scroll:FindFirstChild(gridName) :: Frame?
				if not grid then return end
				for _, id in ids do
					local cfg = AbilityConfigs.get(id)
					if cfg then abilityButton(grid, id, cfg, adminOnly) end
				end
			end

			abilitySection("NormalGrid", AbilityConfigs.playerIds(), false)
			abilitySection("AdminGrid", AbilityConfigs.adminIds(), true)
		end
	end

	-- COMBOS page
	do
		local page = pages.Combos
		local scroll = page and page:FindFirstChild("Scroll") :: ScrollingFrame?
		local comboTemplate = scroll and scroll:FindFirstChild("ComboBtnTemplate") :: TextButton?
		if scroll and comboTemplate then
			-- Clear authored example combos (stale placeholders).
			for _, child in scroll:GetChildren() do
				if child:IsA("TextButton") and child ~= comboTemplate then child:Destroy() end
			end
			for idx, combo in COMBOS do
				local btn = comboTemplate:Clone()
				btn.Name = "Combo_" .. combo.name
				btn.Visible = true
				btn.LayoutOrder = idx
				btn.Parent = scroll
				table.insert(clones, btn)
				local name = btn:FindFirstChild("ComboName") :: TextLabel?
				if name then name.Text = string.format("%s  %s", combo.icon, combo.name) end
				local seqLbl = btn:FindFirstChild("ComboSeq") :: TextLabel?
				if seqLbl then seqLbl.Text = table.concat(combo.seq, "  →  ") end
				table.insert(conns, btn.Activated:Connect(function()
					send({ action = "combo", seq = combo.seq })
					setStatus(string.format("🌀 %s → %s", combo.name, targetLabel()), true)
				end))
			end
		end
	end

	setTab("Actions")

	-- Target rows. EVERYONE reuses the authored EveryoneRow; players clone the template.
	local function bindTargetRow(row: TextButton, value: number | string, userId: number?)
		local img = row:FindFirstChild("Avatar") :: ImageLabel?
		local glyph = row:FindFirstChild("Glyph") :: TextLabel?
		if userId then
			if img then
				img.Visible = true
				img.Image = string.format("rbxthumb://type=AvatarHeadShot&id=%d&w=48&h=48", userId)
			end
			if glyph then glyph.Visible = false end
		else
			if img then img.Visible = false end
			if glyph then glyph.Visible = true end
		end
		row.BackgroundColor3 = if value == selectedTarget then CARD_SEL else CARD
		local s = row:FindFirstChildOfClass("UIStroke")
		if s then s.Color = if value == selectedTarget then MAGENTA else STROKE end
		table.insert(conns, row.Activated:Connect(function()
			selectedTarget = value
			refreshTargets()
			subLbl.Text = "Target: " .. targetLabel()
			setStatus("Target: " .. targetLabel())
		end))
	end

	local function makeTargetRow(value: number | string, displayName: string, userId: number?, order: number)
		local row = targetRowTemplate:Clone()
		row.Name = "Target_" .. tostring(value)
		row.Visible = true
		row.LayoutOrder = order
		row.Parent = targetScroll
		table.insert(clones, row)
		local nameLbl = row:FindFirstChild("NameLbl") :: TextLabel?
		if nameLbl then nameLbl.Text = displayName end
		bindTargetRow(row, value, userId)
	end

	refreshTargets = function()
		-- Remove cloned rows; keep the authored EveryoneRow + template intact.
		for _, child in targetScroll:GetChildren() do
			if child:IsA("TextButton") and child ~= everyoneRow and child ~= targetRowTemplate then
				child:Destroy()
			end
		end
		-- Refresh the persistent EVERYONE row's selection visuals + click.
		everyoneRow.LayoutOrder = 0
		bindTargetRow(everyoneRow, EVERYONE, nil)
		local order = 1
		for _, p in Players:GetPlayers() do
			makeTargetRow(p.UserId, p.DisplayName, p.UserId, order)
			order += 1
		end
		subLbl.Text = "Target: " .. targetLabel()
	end
	refreshTargets()
	refreshIntensity()
	table.insert(conns, Players.PlayerAdded:Connect(function()
		if selectedTarget ~= EVERYONE and not Players:GetPlayerByUserId(selectedTarget :: number) then
			selectedTarget = EVERYONE
		end
		refreshTargets()
	end))
	table.insert(conns, Players.PlayerRemoving:Connect(function(left)
		if selectedTarget == left.UserId then selectedTarget = EVERYONE end
		task.defer(refreshTargets)
	end))

	-- Open / close + admin gate
	local function setOpen(open: boolean)
		window.Visible = open
		if open then subLbl.Text = "Target: " .. targetLabel() end
	end
	table.insert(conns, toggleBtn.Activated:Connect(function() MenuManager.toggle("AdminPanel") end))
	table.insert(conns, closeBtn.Activated:Connect(function() MenuManager.close("AdminPanel") end))

	-- Server feedback: AdminActions relays a one-line summary of each request.
	local function bindResult()
		local r = findRemote("AdminActionResult")
		if not r then return false end
		table.insert(conns, r.OnClientEvent:Connect(function(msg, good)
			if type(msg) == "string" then setStatus(msg, good == true) end
		end))
		return true
	end
	if not bindResult() then
		local events = ReplicatedStorage:FindFirstChild("Events")
		if events then
			local addConn: RBXScriptConnection
			addConn = events.ChildAdded:Connect(function(child)
				if child:IsA("RemoteEvent") and child.Name == "AdminActionResult" then
					addConn:Disconnect()
					bindResult()
				end
			end)
			table.insert(conns, addConn)
		end
	end

	local function applyAdminState()
		local isAdmin = player:GetAttribute("IsAdmin") == true
		gui.Enabled = isAdmin
		if isAdmin then
			MenuManager.register("AdminPanel", { key = TOGGLE_KEY, group = "panel", setOpen = setOpen })
		else
			setOpen(false)
			MenuManager.unregister("AdminPanel")
		end
	end
	applyAdminState()
	table.insert(conns, player:GetAttributeChangedSignal("IsAdmin"):Connect(applyAdminState))

	return {
		detach = function()
			MenuManager.unregister("AdminPanel")
			for _, c in conns do c:Disconnect() end
			conns = {}
			for _, inst in clones do
				if inst and inst.Parent then inst:Destroy() end
			end
			clones = {}
			if window then window.Visible = false end
		end,
	}
end

return AdminPanel
