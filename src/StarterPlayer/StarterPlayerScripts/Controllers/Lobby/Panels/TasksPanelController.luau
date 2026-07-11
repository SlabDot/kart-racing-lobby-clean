--!nonstrict
--@title: TasksPanelController
--[[@description:
	Drives the authored StarterGui.Tasks QUESTS panel: a detailed pop-up over the always-on
	LobbyHUD task strip. Fills Quest1..N (name / progress-bar fill / reward) from the replicated
	Quests profile + QuestConfig, opens on the LobbyHUD Tasks hotbar button, closes on
	ExitButton.Main. Quests auto-claim server-side (QuestService), so there is no claim action —
	the QuestsList "Button" is hidden. A missing authored node disables the panel gracefully.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local QuestConfig = require(Config.QuestConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local HudScale = require(SharedUI:WaitForChild("HudScale"))
local DataController = require(Controllers:WaitForChild("DataController"))

local TasksPanelController = {}

local player = Players.LocalPlayer

local screen: ScreenGui?
local main: Frame?
local questList: Instance?
local questTemplate: Frame? -- Quest1, cloned for overflow slots
local open = false

local function pathTo(root: Instance?, ...): any
	local node: any = root
	for _, name in { ... } do
		if not node then
			return nil
		end
		node = node:FindFirstChild(name)
	end
	return node
end

local function setText(label: TextLabel?, text: string)
	if label then
		label.Text = text
	end
end

-- Quest2's bar uses Bar.Inner as the fill (Bar.Bg behind it); the others use Bar.Fill.
local function fillNode(quest: Instance): GuiObject?
	local bar = quest:FindFirstChild("Bar")
	if not bar then
		return nil
	end
	local fill = bar:FindFirstChild("Fill") or bar:FindFirstChild("Inner")
	return if fill and fill:IsA("GuiObject") then fill :: GuiObject else nil
end

-- StarterGui.Tasks maps to a top-level PlayerGui ScreenGui, but "Tasks" also names the hotbar
-- button entry — resolve by class so UI.wait's recursive name match can't grab the button.
local function waitForScreen(name: string, timeout: number): ScreenGui?
	local pg = player:WaitForChild("PlayerGui")
	local deadline = os.clock() + timeout
	while true do
		for _, d in pg:GetDescendants() do
			if d:IsA("ScreenGui") and d.Name == name then
				return d
			end
		end
		if os.clock() >= deadline then
			return nil
		end
		pg.DescendantAdded:Wait()
	end
end

local function questRow(index: number): Frame?
	if not questList then
		return nil
	end
	local existing = questList:FindFirstChild("Quest" .. index)
	if existing and existing:IsA("Frame") then
		return existing
	end
	if questTemplate then
		local clone = questTemplate:Clone()
		clone.Name = "Quest" .. index
		clone.LayoutOrder = index
		clone.Visible = true
		clone.Parent = questList
		return clone
	end
	return nil
end

local function paint(animate: boolean?)
	if not questList then
		return
	end
	local quests = DataController:Get("Quests")
	local progress = if type(quests) == "table" and type(quests.Progress) == "table" then quests.Progress else {}
	local claimed = if type(quests) == "table" and type(quests.Claimed) == "table" then quests.Claimed else {}

	for i, quest in QuestConfig.Daily do
		local row = questRow(i)
		if not row then
			continue
		end
		row.Visible = true
		setText(pathTo(row, "Title", "Title"), quest.title)

		local have = math.min(quest.target, tonumber(progress[quest.id]) or 0)
		local pct = if claimed[quest.id] then 1 elseif quest.target > 0 then have / quest.target else 0
		local fill = fillNode(row)
		if fill then
			if animate then
				UIAnim.fillBar(fill, pct)
			else
				fill.Size = UDim2.new(pct, 0, 1, 0)
				fill.Position = UDim2.new(pct / 2, 0, 0.5, 0)
			end
		end

		setText(pathTo(row, "Reward", "Title"), if claimed[quest.id] then "✓" else tostring(quest.volts))
	end

	-- Hide any authored slot past the current quest count.
	for _, child in questList:GetChildren() do
		if child:IsA("Frame") and child.Name:match("^Quest(%d+)$") then
			local n = tonumber(child.Name:match("%d+"))
			if n and n > #QuestConfig.Daily then
				child.Visible = false
			end
		end
	end
end

local function show()
	if not (screen and main) then
		return
	end
	open = true
	paint(false)
	screen.Enabled = true
	UIAnim.riseIn(main)
	paint(true)
end

local function hide()
	open = false
	if main then
		UIAnim.sinkOut(main, nil, function()
			if not open and screen then
				screen.Enabled = false
			end
		end)
	elseif screen then
		screen.Enabled = false
	end
end

-- The LobbyHUD hotbar entry wraps the ImageButton in a MainHolder (see LobbyUIController).
local function hotbarButton(): ImageButton?
	local bar = UI.wait("BottomHotbar", 10)
	local entry = bar and bar:FindFirstChild("Tasks")
	local holder = entry and entry:FindFirstChild("MainHolder")
	return if holder and holder:IsA("ImageButton") then holder :: ImageButton else nil
end

function TasksPanelController:Init()
	local found = waitForScreen("Tasks", 10)
	if not found then
		warn("[TasksPanel] StarterGui.Tasks missing; quests panel disabled")
		return
	end
	screen = found
	found.ResetOnSpawn = false
	found.Enabled = false

	main = pathTo(found, "Main")
	if not main then
		warn("[TasksPanel] Tasks.Main missing; quests panel disabled")
		screen = nil
		return
	end
	HudScale.attach(main)

	questList = pathTo(main, "Bg", "Main", "QuestsList")
	if not questList then
		warn("[TasksPanel] QuestsList missing; quests panel disabled")
		screen = nil
		return
	end
	local q1 = questList:FindFirstChild("Quest1")
	questTemplate = if q1 and q1:IsA("Frame") then q1 :: Frame else nil

	-- Quests auto-claim server-side; the QuestsList Button has no claim/nav target, so hide it.
	local claimBtn = pathTo(main, "Bg", "Main", "Button")
	if claimBtn and claimBtn:IsA("GuiObject") then
		claimBtn.Visible = false
	end
end

function TasksPanelController:Start()
	if not screen then
		return
	end

	local exit = pathTo(main, "Header", "ExitButton", "Main") :: GuiButton?
	if exit then
		UIAnim.bindButton(exit)
		exit.Activated:Connect(hide)
	else
		warn("[TasksPanel] ExitButton.Main missing; panel cannot be closed")
	end

	local openBtn = hotbarButton()
	if openBtn then
		openBtn.Active = true -- authored buttons ship Active=false
		UIAnim.bindButton(openBtn)
		openBtn.Activated:Connect(function()
			if open then
				hide()
			else
				show()
			end
		end)
	else
		warn("[TasksPanel] LobbyHUD Tasks hotbar button missing; panel has no open trigger")
	end

	DataController:OnReady(function()
		if open then
			paint(true)
		end
		DataController:OnChange("Quests", function()
			if open then
				paint(true)
			end
		end)
	end)
end

return TasksPanelController
