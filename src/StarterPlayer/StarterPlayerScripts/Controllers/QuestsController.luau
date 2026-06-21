--@title: QuestsController
--[[@description: Client daily-quest UI (the viewer for the existing QuestService backend).
	A bottom-left "Quests" HUD button toggles a panel listing each daily quest with a
	progress bar, reward, and claimed state, plus the play-streak reward multiplier. Reads
	QuestConfig + the replicated Quests/Streak profile fields; shows a toast on completion.
	Also registers the "quests" InteractionController action so a quest-board kiosk can open
	it via a Q prompt. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local QuestConfig = require(Config.QuestConfig)

local DataController = require(script.Parent.DataController)
local InteractionController = require(script.Parent.InteractionController)

local QuestsController = {}

local player = Players.LocalPlayer
local gui: ScreenGui
local listFrame: Frame
local streakLabel: TextLabel
local rows: { [string]: { fill: Frame, status: TextLabel, bar: Frame } } = {}

local ACCENT = Color3.fromRGB(120, 90, 255)
local DONE = Color3.fromRGB(120, 220, 140)

local function streakMultiplier(count: number): number
	if count < 1 then
		return 1
	end
	return 1 + math.min((count - 1) * QuestConfig.StreakBonusPerDay, QuestConfig.StreakBonusCap)
end

local function makeRow(quest, parent: Instance)
	local row = Instance.new("Frame")
	row.Size = UDim2.new(1, 0, 0, 76)
	row.BackgroundColor3 = Color3.fromRGB(22, 26, 40)
	row.BorderSizePixel = 0
	row.Parent = parent
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 10)
	corner.Parent = row

	local icon = Instance.new("TextLabel")
	icon.Size = UDim2.fromOffset(56, 56)
	icon.Position = UDim2.fromOffset(10, 10)
	icon.BackgroundTransparency = 1
	icon.Text = quest.icon or "🎯"
	icon.TextScaled = true
	icon.Parent = row

	local title = Instance.new("TextLabel")
	title.Position = UDim2.fromOffset(74, 10)
	title.Size = UDim2.new(1, -200, 0, 22)
	title.BackgroundTransparency = 1
	title.Text = quest.title
	title.TextColor3 = Color3.fromRGB(255, 255, 255)
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.TextScaled = true
	title.Font = Enum.Font.GothamBold
	title.Parent = row

	local desc = Instance.new("TextLabel")
	desc.Position = UDim2.fromOffset(74, 34)
	desc.Size = UDim2.new(1, -200, 0, 16)
	desc.BackgroundTransparency = 1
	desc.Text = quest.desc
	desc.TextColor3 = Color3.fromRGB(180, 185, 200)
	desc.TextXAlignment = Enum.TextXAlignment.Left
	desc.TextScaled = true
	desc.Font = Enum.Font.Gotham
	desc.Parent = row

	local bar = Instance.new("Frame")
	bar.Position = UDim2.fromOffset(74, 56)
	bar.Size = UDim2.new(1, -200, 0, 10)
	bar.BackgroundColor3 = Color3.fromRGB(12, 14, 22)
	bar.BorderSizePixel = 0
	bar.Parent = row
	local bc = Instance.new("UICorner")
	bc.CornerRadius = UDim.new(1, 0)
	bc.Parent = bar
	local fill = Instance.new("Frame")
	fill.Size = UDim2.fromScale(0, 1)
	fill.BackgroundColor3 = ACCENT
	fill.BorderSizePixel = 0
	fill.Parent = bar
	local fc = Instance.new("UICorner")
	fc.CornerRadius = UDim.new(1, 0)
	fc.Parent = fill

	local status = Instance.new("TextLabel")
	status.AnchorPoint = Vector2.new(1, 0.5)
	status.Position = UDim2.new(1, -14, 0.5, 0)
	status.Size = UDim2.fromOffset(110, 40)
	status.BackgroundTransparency = 1
	status.Text = `+{quest.volts}⚡`
	status.TextColor3 = Color3.fromRGB(240, 210, 90)
	status.TextXAlignment = Enum.TextXAlignment.Right
	status.TextScaled = true
	status.Font = Enum.Font.GothamBold
	status.Parent = row

	rows[quest.id] = { fill = fill, status = status, bar = bar }
end

local function populate()
	local quests = DataController:Get("Quests")
	local progress = if type(quests) == "table" and type(quests.Progress) == "table" then quests.Progress else {}
	local claimed = if type(quests) == "table" and type(quests.Claimed) == "table" then quests.Claimed else {}
	local streak = DataController:Get("Streak")
	local count = if type(streak) == "table" then tonumber(streak.Count) or 0 else 0

	streakLabel.Text = string.format("🔥 %d day streak  •  rewards x%.1f", count, streakMultiplier(count))

	for _, quest in QuestConfig.Daily do
		local r = rows[quest.id]
		if r then
			local have = math.min(quest.target, tonumber(progress[quest.id]) or 0)
			r.fill.Size = UDim2.fromScale(have / quest.target, 1)
			if claimed[quest.id] then
				r.status.Text = "✓ DONE"
				r.status.TextColor3 = DONE
				r.fill.BackgroundColor3 = DONE
			else
				r.status.Text = `{have}/{quest.target}  +{quest.volts}⚡`
				r.status.TextColor3 = Color3.fromRGB(240, 210, 90)
				r.fill.BackgroundColor3 = ACCENT
			end
		end
	end
end

local function toast(data: any)
	local t = Instance.new("ScreenGui")
	t.Name = "QuestToast"
	t.ResetOnSpawn = false
	t.Parent = player:WaitForChild("PlayerGui")
	local f = Instance.new("Frame")
	f.AnchorPoint = Vector2.new(0.5, 0)
	f.Position = UDim2.new(0.5, 0, 0, 90)
	f.Size = UDim2.fromOffset(320, 52)
	f.BackgroundColor3 = Color3.fromRGB(22, 26, 40)
	f.Parent = t
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, 10)
	c.Parent = f
	local s = Instance.new("UIStroke")
	s.Color = DONE
	s.Thickness = 2
	s.Parent = f
	local l = Instance.new("TextLabel")
	l.Size = UDim2.fromScale(1, 1)
	l.BackgroundTransparency = 1
	l.Text = `✓ {data.title or "Quest"} complete!  +{data.reward or 0}⚡`
	l.TextColor3 = Color3.fromRGB(255, 255, 255)
	l.TextScaled = true
	l.Font = Enum.Font.GothamBold
	l.Parent = f
	local p = Instance.new("UIPadding")
	p.PaddingLeft = UDim.new(0, 14)
	p.PaddingRight = UDim.new(0, 14)
	p.Parent = l
	task.delay(3.5, function()
		t:Destroy()
	end)
end

local function setOpen(open: boolean)
	gui.Enabled = open
	if open then
		populate()
	end
end

local function buildGui()
	gui = Instance.new("ScreenGui")
	gui.Name = "QuestsPanel"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.Enabled = false
	gui.Parent = player:WaitForChild("PlayerGui")

	local panel = Instance.new("Frame")
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Position = UDim2.fromScale(0.5, 0.5)
	panel.Size = UDim2.fromOffset(520, 380)
	panel.BackgroundColor3 = Color3.fromRGB(14, 16, 24)
	panel.Parent = gui
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 16)
	corner.Parent = panel

	local title = Instance.new("TextLabel")
	title.Position = UDim2.fromOffset(20, 12)
	title.Size = UDim2.new(1, -120, 0, 30)
	title.BackgroundTransparency = 1
	title.Text = "Daily Quests"
	title.TextColor3 = Color3.fromRGB(255, 255, 255)
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.TextScaled = true
	title.Font = Enum.Font.GothamBold
	title.Parent = panel

	streakLabel = Instance.new("TextLabel")
	streakLabel.Position = UDim2.fromOffset(20, 44)
	streakLabel.Size = UDim2.new(1, -40, 0, 18)
	streakLabel.BackgroundTransparency = 1
	streakLabel.Text = "🔥 0 day streak  •  rewards x1.0"
	streakLabel.TextColor3 = Color3.fromRGB(200, 200, 215)
	streakLabel.TextXAlignment = Enum.TextXAlignment.Left
	streakLabel.TextScaled = true
	streakLabel.Font = Enum.Font.Gotham
	streakLabel.Parent = panel

	local closeBtn = Instance.new("TextButton")
	closeBtn.AnchorPoint = Vector2.new(1, 0)
	closeBtn.Position = UDim2.new(1, -14, 0, 12)
	closeBtn.Size = UDim2.fromOffset(34, 34)
	closeBtn.BackgroundColor3 = Color3.fromRGB(225, 64, 64)
	closeBtn.Text = "✕"
	closeBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	closeBtn.TextScaled = true
	closeBtn.Font = Enum.Font.GothamBold
	closeBtn.Parent = panel
	local cc = Instance.new("UICorner")
	cc.CornerRadius = UDim.new(0, 8)
	cc.Parent = closeBtn
	closeBtn.Activated:Connect(function()
		setOpen(false)
		InteractionController.notifyClosed()
	end)

	listFrame = Instance.new("Frame")
	listFrame.Position = UDim2.fromOffset(16, 74)
	listFrame.Size = UDim2.new(1, -32, 1, -90)
	listFrame.BackgroundTransparency = 1
	listFrame.Parent = panel
	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 10)
	layout.Parent = listFrame

	for _, quest in QuestConfig.Daily do
		makeRow(quest, listFrame)
	end
end

local function buildHudButton()
	local hud = Instance.new("ScreenGui")
	hud.Name = "QuestsButton"
	hud.ResetOnSpawn = false
	hud.Parent = player:WaitForChild("PlayerGui")
	local btn = Instance.new("TextButton")
	btn.AnchorPoint = Vector2.new(0, 1)
	btn.Position = UDim2.new(0, 18, 1, -18)
	btn.Size = UDim2.fromOffset(132, 40)
	btn.BackgroundColor3 = Color3.fromRGB(26, 30, 46)
	btn.Text = "📋 Quests"
	btn.TextColor3 = Color3.fromRGB(235, 235, 245)
	btn.TextScaled = true
	btn.Font = Enum.Font.GothamBold
	btn.Parent = hud
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, 10)
	c.Parent = btn
	local p = Instance.new("UIPadding")
	p.PaddingTop = UDim.new(0, 8)
	p.PaddingBottom = UDim.new(0, 8)
	p.Parent = btn
	btn.Activated:Connect(function()
		setOpen(not gui.Enabled)
	end)
end

function QuestsController:Init()
	buildGui()
	buildHudButton()
	InteractionController.registerPanel("quests", function()
		setOpen(true)
	end)
end

function QuestsController:Start()
	Network.OnClientEvent("QuestCompleted"):Connect(function(data)
		toast(data)
		if gui.Enabled then
			populate()
		end
	end)
	DataController:OnReady(function()
		DataController:OnChange("Quests", function()
			if gui.Enabled then
				populate()
			end
		end)
	end)
end

return QuestsController
