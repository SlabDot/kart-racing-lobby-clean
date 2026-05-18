--[[
	UiLab — runtime UI preview / sandbox.

	Press F8 (or Shift+U) during play to toggle a draggable sidebar that
	lists every Mount* exposed by the UI module. Click a screen name to
	mount it with mock data; click again to unmount.

	Why this lives here and not as a Studio plugin: every screen calls
	`Players.LocalPlayer:WaitForChild("PlayerGui")` during Mount, which
	doesn't exist in Edit mode. The UI Lab runs inside the normal client
	context where everything is wired up, so screens render exactly the
	way they will in a live match — just driven by hand-written mock
	state instead of server remotes.

	Add a new screen by appending to ENTRIES below: an id, a label, the
	UI module method to call, and (optionally) a mock-state builder.
--]]

local Players           = game:GetService("Players")
local UserInputService  = game:GetService("UserInputService")
local RunService        = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- Bail in non-Studio sessions so live players never see the lab. Comment
-- this out if you want to test the overlay in a real server.
if not RunService:IsStudio() then return end

local LocalPlayer = Players.LocalPlayer
local PlayerGui   = LocalPlayer:WaitForChild("PlayerGui")

local UI = require(LocalPlayer:WaitForChild("PlayerScripts"):WaitForChild("UI"))
local Champions
do
	local ok, mod = pcall(function()
		return require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
	end)
	Champions = ok and mod or nil
end

--------------------------------------------------------------------------
-- Mock state generators
--------------------------------------------------------------------------
local function sampleChampionIds(n)
	if not Champions or not Champions.List then return {} end
	local out, count = {}, math.min(n or 5, #Champions.List)
	for i = 1, count do
		out[i] = Champions.List[i].id
	end
	return out
end

local function mockHud()
	return { slot = 1, playerName = "DevPlayer" }
end

local function mockTraits()
	return { traits = {
		{ name = "Anima",      count = 5, tier = 2, active = true },
		{ name = "Stargazer",  count = 3, tier = 1, active = true },
		{ name = "Rogue",      count = 2, tier = 1, active = true },
		{ name = "Brawler",    count = 1, tier = 0, active = false },
	}}
end

local function mockMinimap()
	return { selfSlot = 1, snapshot = {
		[1] = { name = "DevPlayer",  hp = 92, alive = true,  isSelf = true,  boardCFrame = CFrame.new(0,0,0) },
		[2] = { name = "BotA",       hp = 80, alive = true,  boardCFrame = CFrame.new(420,0,0) },
		[3] = { name = "BotB",       hp = 65, alive = true,  boardCFrame = CFrame.new(-420,0,0) },
		[4] = { name = "BotC",       hp = 30, alive = true,  boardCFrame = CFrame.new(0,0,420) },
		[5] = { name = "BotD",       hp = 0,  alive = false, boardCFrame = CFrame.new(420,0,420) },
	}}
end

local function mockRightPanel()
	return { selfSlot = 1, snapshot = mockMinimap().snapshot }
end

local function mockCarousel()
	local ids = sampleChampionIds(9)
	local picks = {}
	for i, id in ipairs(ids) do
		picks[i] = { championId = id, componentId = "rod" }
	end
	return { phase = "open", endsAt = os.time() + 14, slots = picks, ownPickIndex = nil }
end

local function mockAugmentPicker()
	return { phase = "open", endsAt = os.time() + 25, augments = {
		"stellar_combo__aatroxcarry",
		"caretaker_s_ally__bardplaybook1",
		"shieldmaiden__leonacarry",
	}}
end

local function mockAnvilPicker()
	return { phase = "open", endsAt = os.time() + 12, choices = {
		{ id = "anvil_attack", icon = "⚔", title = "Attack Anvil", subtitle = "+10% AD" },
		{ id = "anvil_def",    icon = "🛡", title = "Defense Anvil", subtitle = "+15 Armor" },
		{ id = "anvil_magic",  icon = "✦", title = "Magic Anvil",   subtitle = "+20 AP" },
	}}
end

local function mockSpaceGodPicker()
	return { phase = "open", endsAt = os.time() + 16, gods = {
		{ id = "bloom",   name = "Bloom",   icon = "✿", description = "Heal-over-time aura." },
		{ id = "star",    name = "Star",    icon = "✷", description = "+2 starting mana." },
		{ id = "time",    name = "Time",    icon = "⌛", description = "+10% Attack Speed." },
	}}
end

local function mockCombatResult()
	return { won = true, hpDelta = -8, opponentName = "BotA", stage = 2, round = 3,
		damageDealt = 1450, damageTaken = 980, healingDone = 320 }
end

local function mockMatchEnd()
	return { placement = 2, kills = 3, finalLevel = 8, finalGold = 24, stageReached = "5-4" }
end

local function mockBoon()
	return { godId = "star", name = "Star", icon = "✷", description = "Awakened bonus: all units gain +20% AS." }
end

local function mockRoundIntro()
	return { stage = 2, round = 3, label = "MINIONS", kind = "pve", stageName = "STAGE 2" }
end

local function mockPhaseFlash()
	return { phase = "combat", text = "COMBAT" }
end

local function mockCurrencyHUD()
	return { gold = 24, level = 6, xp = 8, xpNeeded = 14, health = 76, maxHealth = 100, winStreak = 2 }
end

local function mockMatchLobby()
	return {
		state = "WAITING", endsAt = os.time() + 30, neededReady = 1,
		players = { { name = "DevPlayer", ready = true, isSelf = true } },
	}
end

local function mockSpectate()
	return { spectating = "BotA" }
end

local function mockFavoredGods()
	return { patrons = { { godId = "bloom", awakened = false, progress = 0.4 } } }
end

local function mockShop()
	local ids = sampleChampionIds(5)
	return { slots = {
		{ championId = ids[1] }, { championId = ids[2] }, { championId = ids[3] },
		{ championId = ids[4] }, { championId = ids[5] },
	}, gold = 24, level = 6, xp = 8, xpNeeded = 14 }
end

--------------------------------------------------------------------------
-- ENTRIES: ordered list of every UI screen + how to mount it.
--   id              : unique key
--   label           : button text
--   group           : section header (HUD / Pickers / Overlays / Tooltips)
--   mount(controller) : called when not yet mounted. Returns controller.
--   demo(controller)  : optional — pushes mock data into the controller
--                       after it's mounted. Called every time the button
--                       is clicked even if already mounted, so you can
--                       cycle through demo states.
--------------------------------------------------------------------------
local ENTRIES = {
	-- HUD (persistent overlays)
	{ id = "hud",          label = "HUD",            group = "HUD",
	  mount = function() return UI.MountHUD(mockHud()) end },
	{ id = "traits",       label = "Traits Tray",    group = "HUD",
	  mount = function() return UI.MountTraits(mockTraits()) end },
	{ id = "rightpanel",   label = "Right Panel",    group = "HUD",
	  mount = function() return UI.MountRightPanel(mockRightPanel()) end },
	{ id = "minimap",      label = "Minimap",        group = "HUD",
	  mount = function() return UI.MountMinimap(mockMinimap()) end },
	{ id = "currency",     label = "Currency HUD",   group = "HUD",
	  mount = function()
		local c = UI.MountCurrencyHUD() ; c:Update(mockCurrencyHUD()) ; return c
	  end },
	{ id = "itembench",    label = "Item Bench",     group = "HUD",
	  mount = function() return UI.MountItemBench({ components = { "rod", "bow", "tear" } }) end },
	{ id = "statspanel",   label = "Stats Panel",    group = "HUD",
	  mount = function() return UI.MountStatsPanel() end },
	{ id = "settings",     label = "Settings Button",group = "HUD",
	  mount = function() return UI.MountSettingsButton() end },
	{ id = "favoredgods",  label = "Favored Gods",   group = "HUD",
	  mount = function()
		local c = UI.MountFavoredGods() ; if c.Update then c:Update(mockFavoredGods()) end ; return c
	  end },
	{ id = "spectate",     label = "Spectate Overlay",group = "HUD",
	  mount = function()
		local c = UI.MountSpectateOverlay() ; if c.Update then c:Update(mockSpectate()) end ; return c
	  end },
	{ id = "mobile",       label = "Mobile Shell",   group = "HUD",
	  mount = function() return UI.MountMobileShell() end },

	-- Pickers (modal-style mid-round selectors)
	{ id = "carousel",     label = "Carousel",       group = "Pickers",
	  mount = function()
		local c = UI.MountCarousel({ onPick = function(i) print("[UiLab] carousel pick", i) end })
		c:Show(mockCarousel())
		return c
	  end },
	{ id = "augment",      label = "Augment Picker", group = "Pickers",
	  mount = function()
		local c = UI.MountAugmentPicker({ onPick = function(id) print("[UiLab] augment pick", id) end })
		c:Show(mockAugmentPicker())
		return c
	  end },
	{ id = "anvil",        label = "Anvil Picker",   group = "Pickers",
	  mount = function()
		local c = UI.MountAnvilPicker({ onPick = function(a, i) print("[UiLab] anvil pick", a, i) end })
		c:Show(mockAnvilPicker())
		return c
	  end },
	{ id = "spacegod",     label = "SpaceGod Picker",group = "Pickers",
	  mount = function()
		local c = UI.MountSpaceGodPicker({ onPick = function(id) print("[UiLab] god pick", id) end })
		c:Show(mockSpaceGodPicker())
		return c
	  end },

	-- Splashes / one-shot overlays
	{ id = "roundintro",   label = "Round Intro",    group = "Splashes",
	  mount = function() local c = UI.MountRoundIntro() ; c:Show(mockRoundIntro()) ; return c end },
	{ id = "phaseflash",   label = "Phase Flash",    group = "Splashes",
	  mount = function() local c = UI.MountPhaseFlash() ; c:Show(mockPhaseFlash()) ; return c end },
	{ id = "boon",         label = "Boon Awakening", group = "Splashes",
	  mount = function() local c = UI.MountBoonAwakening() ; c:Show(mockBoon()) ; return c end },
	{ id = "combatresult", label = "Combat Result",  group = "Splashes",
	  mount = function() local c = UI.MountCombatResult() ; c:Show(mockCombatResult()) ; return c end },
	{ id = "movetoast",    label = "Move Toast",     group = "Splashes",
	  mount = function()
		local c = UI.MountMoveToast()
		if c.Show then c:Show({ reason = "bench_full", extra = { championId = "naruto" } }) end
		return c
	  end },
	{ id = "matchend",     label = "Match End",      group = "Splashes",
	  mount = function() local c = UI.MountMatchEnd() ; c:Show(mockMatchEnd(), 1) ; return c end },
	{ id = "matchlobby",   label = "Match Lobby",    group = "Splashes",
	  mount = function()
		local c = UI.MountMatchLobby()
		if c.Show then c:Show(mockMatchLobby()) end
		return c
	  end },

	-- Tooltips
	{ id = "shoptooltip",  label = "Shop Tooltip",   group = "Tooltips",
	  mount = function()
		local c = UI.MountShopTooltip()
		local id = (sampleChampionIds(1))[1] or "naruto"
		if c.Show then c:Show(id, Vector2.new(400, 400)) end
		return c
	  end },
	{ id = "augdisplay",   label = "Augment Display",group = "Tooltips",
	  mount = function()
		local c = UI.MountAugmentDisplay()
		if c.Update then c:Update({ "stellar_combo__aatroxcarry" }) end
		return c
	  end },
	{ id = "statuett",     label = "Statue Tooltip", group = "Tooltips",
	  mount = function() return UI.MountStatueTooltip() end },
	{ id = "traittt",      label = "Trait Tooltip",  group = "Tooltips",
	  mount = function() return UI.MountTraitTooltip() end },
}

--------------------------------------------------------------------------
-- Sidebar
--------------------------------------------------------------------------
local mounted = {}    -- [id] = controller

local function unmountById(id)
	local c = mounted[id]
	if not c then return end
	if type(c) == "table" then
		if c.Destroy then c:Destroy()
		elseif c.Unmount then c:Unmount()
		elseif c.Hide then c:Hide()
		elseif c.gui and c.gui.Destroy then c.gui:Destroy() end
	end
	mounted[id] = nil
end

local function unmountAll()
	for id in pairs(mounted) do unmountById(id) end
end

local function buildSidebar()
	local gui = Instance.new("ScreenGui")
	gui.Name = "UiLab"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 10000
	gui.Enabled = false
	gui.Parent  = PlayerGui

	local panel = Instance.new("Frame")
	panel.Name = "Panel"
	panel.AnchorPoint = Vector2.new(0, 0.5)
	panel.Position = UDim2.new(0, 12, 0.5, 0)
	panel.Size = UDim2.new(0, 220, 0, 580)
	panel.BackgroundColor3 = Color3.fromRGB(18, 22, 30)
	panel.BackgroundTransparency = 0.08
	panel.BorderSizePixel = 0
	panel.Parent = gui
	local panelCorner = Instance.new("UICorner") ; panelCorner.CornerRadius = UDim.new(0, 8) ; panelCorner.Parent = panel
	local panelStroke = Instance.new("UIStroke") ; panelStroke.Color = Color3.fromRGB(80, 110, 160) ; panelStroke.Transparency = 0.5 ; panelStroke.Parent = panel

	local title = Instance.new("TextLabel")
	title.Size = UDim2.new(1, 0, 0, 32)
	title.BackgroundTransparency = 1
	title.Font = Enum.Font.GothamBold
	title.TextSize = 14
	title.TextColor3 = Color3.fromRGB(220, 230, 255)
	title.Text = "UI LAB  ·  F8 to toggle"
	title.Parent = panel

	local scroll = Instance.new("ScrollingFrame")
	scroll.Size = UDim2.new(1, -10, 1, -68)
	scroll.Position = UDim2.new(0, 5, 0, 32)
	scroll.BackgroundTransparency = 1
	scroll.BorderSizePixel = 0
	scroll.CanvasSize = UDim2.new()
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.ScrollBarThickness = 4
	scroll.Parent = panel

	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 3)
	layout.Parent = scroll

	-- Group entries by `group`
	local groups, order = {}, {}
	for _, e in ipairs(ENTRIES) do
		if not groups[e.group] then
			groups[e.group] = {}
			table.insert(order, e.group)
		end
		table.insert(groups[e.group], e)
	end

	local buttonsById = {}
	local function styleButton(btn, isMounted)
		btn.BackgroundColor3 = isMounted and Color3.fromRGB(70, 140, 90) or Color3.fromRGB(38, 44, 58)
		btn.TextColor3       = isMounted and Color3.fromRGB(255, 255, 255) or Color3.fromRGB(210, 220, 235)
	end

	for _, groupName in ipairs(order) do
		local header = Instance.new("TextLabel")
		header.Size = UDim2.new(1, -4, 0, 22)
		header.BackgroundTransparency = 1
		header.Font = Enum.Font.GothamBold
		header.TextSize = 11
		header.TextColor3 = Color3.fromRGB(140, 160, 200)
		header.TextXAlignment = Enum.TextXAlignment.Left
		header.Text = "  " .. string.upper(groupName)
		header.Parent = scroll

		for _, entry in ipairs(groups[groupName]) do
			local btn = Instance.new("TextButton")
			btn.Size = UDim2.new(1, -4, 0, 24)
			btn.AutoButtonColor = false
			btn.BorderSizePixel = 0
			btn.Font = Enum.Font.Gotham
			btn.TextSize = 12
			btn.TextXAlignment = Enum.TextXAlignment.Left
			btn.Text = "  " .. entry.label
			btn.Parent = scroll
			local c = Instance.new("UICorner") ; c.CornerRadius = UDim.new(0, 4) ; c.Parent = btn
			styleButton(btn, false)
			buttonsById[entry.id] = btn

			btn.MouseButton1Click:Connect(function()
				if mounted[entry.id] then
					unmountById(entry.id)
					styleButton(btn, false)
				else
					local ok, result = pcall(entry.mount)
					if ok and result then
						mounted[entry.id] = result
						styleButton(btn, true)
					else
						warn("[UiLab] mount failed for " .. entry.id .. ": " .. tostring(result))
					end
				end
			end)
		end
	end

	-- Footer: clear-all
	local clearBtn = Instance.new("TextButton")
	clearBtn.AnchorPoint = Vector2.new(0.5, 1)
	clearBtn.Position = UDim2.new(0.5, 0, 1, -6)
	clearBtn.Size = UDim2.new(1, -12, 0, 26)
	clearBtn.BackgroundColor3 = Color3.fromRGB(150, 60, 60)
	clearBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	clearBtn.Font = Enum.Font.GothamBold
	clearBtn.TextSize = 12
	clearBtn.Text = "UNMOUNT ALL"
	clearBtn.BorderSizePixel = 0
	clearBtn.Parent = panel
	local cc = Instance.new("UICorner") ; cc.CornerRadius = UDim.new(0, 4) ; cc.Parent = clearBtn
	clearBtn.MouseButton1Click:Connect(function()
		unmountAll()
		for id, btn in pairs(buttonsById) do styleButton(btn, false) end
	end)

	return gui
end

local sidebar = buildSidebar()

UserInputService.InputBegan:Connect(function(input, processed)
	if processed then return end
	if input.KeyCode == Enum.KeyCode.F8
		or (input.KeyCode == Enum.KeyCode.U and UserInputService:IsKeyDown(Enum.KeyCode.LeftShift)) then
		sidebar.Enabled = not sidebar.Enabled
	end
end)

print("[UiLab] ready — press F8 to toggle the sidebar")
