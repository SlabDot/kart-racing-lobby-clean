--@title: LobbyUIController
--[[@description: Drives the authored lobby UI: the always-on daily-task strip, the bottom hotbar
	(Shop / Backpack / Karts / Tasks), and the crate-open reveal. Reads the replicated
	Quests/Streak/Inventory profile via DataController. The layout lives in Studio; this only fills +
	wires it.

	Panels are MenuManager menus in the "panel" group — the hotbar just toggles them by id and the
	registry closes the siblings. Every panel self-registers in its own controller (Shop, Backpack,
	Quests, Garage), so the hotbar never has to know one exists before pressing it. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local QuestConfig = require(Config.QuestConfig)
local CatalogKinds = require(Config.CatalogKinds)
local RarityConfig = require(Config.RarityConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local InteractionController = require(Controllers.InteractionController)
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local MenuManager = require(Controllers:WaitForChild("Shared"):WaitForChild("MenuManager"))
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))

local LobbyUIController = {}

local player = Players.LocalPlayer

local revealLayer: ScreenGui -- top-most layer so crate rewards float above the shop/backpack panels
local tasksFrame: Frame
local hotbar: Frame

-- DAILY TASKS ---------------------------------------------------------------

-- The rows in layout order. Taken positionally rather than by name because the authored rows are
-- three copies of one template and all still carry the template's name — FindFirstChild("Task2")
-- resolves to nothing, and "Task1" hands back the same first row every time. Ties on LayoutOrder fall
-- back to child order, which is the same tie-break the UIListLayout above them uses (and table.sort
-- is not stable, so the comparator has to say it rather than leave it to chance).
local function taskRows(): { GuiObject }
	local holder = tasksFrame and tasksFrame:FindFirstChild("TaskHolder")
	if not holder then
		return {}
	end
	local rows: { GuiObject } = {}
	local seq: { [GuiObject]: number } = {}
	for _, child in holder:GetChildren() do
		if child:IsA("GuiObject") then
			table.insert(rows, child)
			seq[child] = #rows
		end
	end
	table.sort(rows, function(a, b)
		if a.LayoutOrder ~= b.LayoutOrder then
			return a.LayoutOrder < b.LayoutOrder
		end
		return seq[a] < seq[b]
	end)
	return rows
end

local function paintTasks(animate: boolean?)
	local quests = DataController:Get("Quests")
	local set = if type(quests) == "table" and type(quests.Set) == "table" then quests.Set else {}
	local progress = if type(quests) == "table" and type(quests.Progress) == "table" then quests.Progress else {}
	local claimed = if type(quests) == "table" and type(quests.Claimed) == "table" then quests.Claimed else {}

	local rows = taskRows()
	for i, id in set do
		local quest = QuestConfig.get(id)
		local row = rows[i]
		if not (quest and row) then
			continue
		end
		local have = math.min(quest.target, tonumber(progress[id]) or 0)
		local pct = if claimed[id] then 1 elseif quest.target > 0 then have / quest.target else 0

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

		local done = claimed[id] == true
		local label = row:FindFirstChild("Completed")
		if label and label:IsA("TextLabel") then
			label.Text = if done then "✓" else `{have}/{quest.target}`
		end
	end
end

-- Pulse the row whose quest just completed (QuestCompleted carries the quest id). The row index is
-- the id's slot in TODAY's rolled set, not a fixed catalogue position.
local function flashCompletedTask(id: string)
	local quests = DataController:Get("Quests")
	local set = if type(quests) == "table" and type(quests.Set) == "table" then quests.Set else {}
	local rows = taskRows()
	for i, questId in set do
		if questId == id then
			local row = rows[i]
			if row then
				UIAnim.flash(row)
			end
			return
		end
	end
end

-- CRATE REVEAL --------------------------------------------------------------

-- Crate-open reveal, centered over the panel. `iconColor` (a skin swatch) is shown instead of an
-- emoji icon when provided.
local function showReward(iconText: string, name: string, tier: string, tierColor: Color3, iconColor: Color3?)
	local overlay = Instance.new("Frame")
	overlay.Size = UDim2.fromScale(1, 1)
	overlay.BackgroundColor3 = Color3.new(0, 0, 0)
	overlay.BackgroundTransparency = 0.45
	overlay.ZIndex = 100
	overlay.Parent = revealLayer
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

-- What a crate paid out. The server sends rewards as (kind, id, qty) triples and CatalogKinds names
-- them, so a crate that starts dropping karts or ability skins needs nothing here.
-- A roll it couldn't grant (duplicate skin, full stack) pays Volts instead and says so: a card
-- naming something the player didn't receive is the whole reason the refund exists.
local function reveal(extra: any)
	local rewards = if type(extra.rewards) == "table" then extra.rewards else {}
	local first = rewards[1]
	if not first then
		return
	end
	local look = CatalogKinds.look(first)
	local names = { look.name }
	for i = 2, #rewards do
		table.insert(names, CatalogKinds.look(rewards[i]).name)
	end
	local label = table.concat(names, " + ")
	if first.duplicate then
		label ..= " (Duplicate)"
	end
	if (extra.refund or 0) > 0 then
		label ..= ` — +{extra.refund} Volts`
	end
	showReward(look.icon, label, string.upper(look.rarity), RarityConfig.color(look.rarity))
end

-- HOTBAR --------------------------------------------------------------------

-- An authored hotbar entry is <Entry>{ Button (ImageButton — a transparent overlay, the click
-- target), Icon (ImageLabel), Glow, MainHolder (the card, with a WhiteShine sheen), BackDesign
-- (emblem behind), Title }. The Button sits ABOVE the Icon, so it takes the input while the Icon —
-- and the card behind it — take the motion. Missing decorative nodes are fine; each effect is opt-in.
type HotbarNodes = {
	button: ImageButton,
	icon: ImageLabel?,
	lights: { GuiObject },
	card: GuiObject?,
}
local function hotbarEntry(name: string): HotbarNodes?
	if not hotbar then
		return nil
	end
	local entry = hotbar:FindFirstChild(name)
	if not entry then
		return nil
	end
	local btn = entry:FindFirstChild("Button")
	if not (btn and btn:IsA("ImageButton")) then
		return nil
	end
	local function guiChild(parent: Instance?, childName: string): GuiObject?
		local c = parent and parent:FindFirstChild(childName)
		return if c and c:IsA("GuiObject") then c else nil
	end
	local card = guiChild(entry, "MainHolder")
	local lights: { GuiObject } = {}
	for _, node in { guiChild(entry, "Glow"), guiChild(card, "WhiteShine") } do
		if node then table.insert(lights, node) end
	end
	local icon = entry:FindFirstChild("Icon")
	return {
		button = btn,
		icon = if icon and icon:IsA("ImageLabel") then icon else nil,
		lights = lights,
		card = card,
	}
end

local function wireHotbar()
	local map = {
		Shop = function() MenuManager.toggle("Shop") end,
		Backpack = function() MenuManager.toggle("Backpack") end,
		Garage = function() MenuManager.toggle("Garage") end,
		Quests = function() MenuManager.toggle("Quests") end,
	}
	for name, fn in map do
		local e = hotbarEntry(name)
		if e then
			-- bindButton owns the whole feel: hover swells the icon + lifts it + swells the card +
			-- lights the glow/sheen; press dips + tilts + depresses the card; release pops back through
			-- zero for a bounce. A punch on Activated would fight that spring and settle it at rest while
			-- still hovered, so the click juice lives here. No `spin`: the authored BackDesign behind each
			-- icon stays where it was placed.
			UIAnim.bindButton(e.button, {
				target = e.icon or e.button,
				hover = 1.14,
				press = 0.9,
				lift = 5,
				wobble = 7,
				lights = e.lights,
				card = e.card,
			})
			e.button.Activated:Connect(fn)
		else
			warn("[LobbyUIController] hotbar button missing: " .. name)
		end
	end
end

-- LIFECYCLE -----------------------------------------------------------------

function LobbyUIController:Init()
	local playerGui = player:WaitForChild("PlayerGui")
	-- Everything lobby now lives in the LobbyUI ScreenGui as Frames; UI.wait resolves by name at any
	-- depth, so this doesn't care how it's nested.
	tasksFrame = UI.wait("TasksFrame", 10) :: Frame -- SharedUI.TasksFrame (moved for training visibility)
	if not tasksFrame then
		warn("[LobbyUIController] lobby UI frames missing (TasksFrame) — hotbar NOT wired")
		return
	end
	-- BottomHotbar sits under LobbyHUD; resolve it by name (TasksFrame moved to SharedUI to stay visible
	-- during training, so it's no longer a reliable anchor for LobbyHUD-siblings).
	hotbar = UI.wait("BottomHotbar", 10) :: Frame

	-- Dedicated top layer so the crate-open reveal sits above every panel (incl. the backpack).
	revealLayer = Instance.new("ScreenGui")
	revealLayer.Name = "RewardLayer"
	revealLayer.ResetOnSpawn = false
	revealLayer.IgnoreGuiInset = true
	revealLayer.DisplayOrder = 50
	revealLayer.Parent = playerGui

	tasksFrame.Visible = true

	wireHotbar()

	InteractionController.registerPanel("shop", function() MenuManager.open("Shop") end)
	InteractionController.registerPanel("inventory", function() MenuManager.open("Backpack") end)
	InteractionController.registerPanel("quests", function() MenuManager.open("Quests") end)

	-- Paint the always-on strip now; other controllers' Init stalls delay the global
	-- Start phase, and the task display shouldn't wait on that barrier.
	paintTasks(false)
end

function LobbyUIController:Start()
	if not tasksFrame then
		return
	end
	paintTasks(false)

	Network.OnClientEvent("QuestCompleted"):Connect(function(data)
		paintTasks(true)
		if type(data) == "table" and data.id then
			flashCompletedTask(data.id)
		end
	end)
	Network.OnClientEvent("InventoryResult"):Connect(function(action, ok, reason, extra)
		if ok == false then
			warn(string.format("[LobbyUI] inventory %s failed: %s", tostring(action), tostring(reason)))
		end
		if ok and action == "open" and type(extra) == "table" then
			reveal(extra)
		end
	end)

	DataController:OnReady(function()
		paintTasks(false)
		DataController:OnChange("Quests", function() paintTasks(true) end)
	end)
end

return LobbyUIController
