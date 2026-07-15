--!nonstrict
--@title: TasksPanelController
--[[@description:
	Drives the authored StarterGui.Tasks QUESTS panel: a detailed pop-up over the always-on
	LobbyHUD task strip. Fills Quest1..N (name / progress-bar fill / reward) from the replicated
	Quests profile + QuestConfig. Registered with MenuManager as "Quests" in the "panel" group, so it
	opens/closes through there (hotbar button, Escape, or any sibling panel opening). Quests auto-claim
	server-side (QuestService), so there is no claim action — the QuestsList "Button" is hidden. A
	missing authored node disables the panel gracefully.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local QuestConfig = require(Config.QuestConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local HudScale = require(SharedUI:WaitForChild("HudScale"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local UI = require(SharedUI:WaitForChild("UI"))
local DataController = require(Controllers:WaitForChild("DataController"))

local TasksPanelController = {}

local main: Frame? -- LobbyUI.QuestsPanel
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

-- riseIn/sinkOut own Visible, so sharing the LobbyUI ScreenGui leaves nothing else to toggle.
local function show()
	if not main then
		return
	end
	open = true
	paint(false)
	UIAnim.riseIn(main)
	paint(true)
end

local function hide()
	open = false
	if main then
		UIAnim.sinkOut(main)
	end
end

function TasksPanelController:Init()
	local found = UI.wait("QuestsPanel", 10)
	if not (found and found:IsA("Frame")) then
		warn("[TasksPanel] LobbyUI.QuestsPanel missing; quests panel disabled")
		return
	end
	main = found :: Frame
	main.Visible = false
	HudScale.attach(main)

	questList = pathTo(main, "Bg", "Main", "QuestsList")
	if not questList then
		warn("[TasksPanel] QuestsList missing; quests panel disabled")
		main = nil
		return
	end
	local q1 = questList:FindFirstChild("Quest1")
	questTemplate = if q1 and q1:IsA("Frame") then q1 :: Frame else nil

	-- Quests auto-claim server-side; the QuestsList Button has no claim/nav target, so hide it.
	local claimBtn = pathTo(main, "Bg", "Main", "Button")
	if claimBtn and claimBtn:IsA("GuiObject") then
		claimBtn.Visible = false
	end

	-- "panel" group: opening any other panel closes this one (and Escape closes it).
	MenuManager.register("Quests", {
		group = "panel",
		modal = true,
		setOpen = function(on)
			if on then
				show()
			else
				hide()
			end
		end,
	})
end

function TasksPanelController:Start()
	if not main then
		return
	end

	local exit = pathTo(main, "Header", "ExitButton", "Main") :: GuiButton?
	if exit then
		UIAnim.bindButton(exit)
		exit.Activated:Connect(function()
			MenuManager.close("Quests")
		end)
	else
		warn("[TasksPanel] ExitButton.Main missing; panel cannot be closed")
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
