--!strict
--@title: QuestsController
--[[@description:
	Daily quests panel (J key / 📜 button) + completion toasts. Renders
	QuestConfig.Daily against the replicated profile (Quests.Progress/Claimed,
	Streak.Count): progress bars, DONE states, and the current streak multiplier
	line. The QuestCompleted remote pops a toast with the streak-scaled payout
	the moment a quest finishes. Fully procedural — no Studio GUI dependencies.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage.Shared
local Config = ReplicatedStorage.Config

local Network = require(Shared.Network)
local QuestConfig = require(Config.QuestConfig)

local DataController = require(script.Parent.DataController)
local MenuManager = require(script.Parent:WaitForChild("MenuManager"))

local QUESTS_KEY = Enum.KeyCode.J

local QuestsController = {}

local player = Players.LocalPlayer
local gui: ScreenGui
local panel: Frame
local streakLabel: TextLabel
local rows: { [string]: { fill: Frame, count: TextLabel, reward: TextLabel } } = {}
local toastToken = 0
local toast: TextLabel

local function rounded(parent: Instance, radius: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius)
	c.Parent = parent
end

local function streakMultiplier(count: number): number
	local bonus = math.max(0, count - 1) * (QuestConfig.StreakBonusPerDay or 0)
	return 1 + math.min(bonus, QuestConfig.StreakBonusCap or math.huge)
end

local function buildGui()
	gui = Instance.new("ScreenGui")
	gui.Name = "Quests"
	gui.ResetOnSpawn = false
	gui.DisplayOrder = 70
	gui.Parent = player:WaitForChild("PlayerGui")

	local opener = Instance.new("TextButton")
	opener.AnchorPoint = Vector2.new(0, 1)
	opener.Position = UDim2.new(0, 134, 1, -16)
	opener.Size = UDim2.new(0, 120, 0, 40)
	opener.BackgroundColor3 = Color3.fromRGB(20, 22, 32)
	opener.BackgroundTransparency = 0.25
	opener.BorderSizePixel = 0
	opener.Font = Enum.Font.GothamBold
	opener.TextSize = 16
	opener.TextColor3 = Color3.fromRGB(170, 230, 160)
	opener.Text = "📜 QUESTS (J)"
	opener.Parent = gui
	rounded(opener, 10)
	opener.Activated:Connect(function()
		MenuManager.toggle("Quests")
	end)

	panel = Instance.new("Frame")
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Position = UDim2.new(0.5, 0, 0.5, 0)
	panel.Size = UDim2.new(0, 380, 0, 320)
	panel.BackgroundColor3 = Color3.fromRGB(15, 16, 22)
	panel.BackgroundTransparency = 0.06
	panel.BorderSizePixel = 0
	panel.Visible = false
	panel.Parent = gui
	rounded(panel, 14)

	local title = Instance.new("TextLabel")
	title.BackgroundTransparency = 1
	title.Position = UDim2.new(0, 14, 0, 10)
	title.Size = UDim2.new(1, -28, 0, 30)
	title.Font = Enum.Font.GothamBold
	title.TextSize = 22
	title.TextColor3 = Color3.fromRGB(170, 230, 160)
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Text = "📜 DAILY QUESTS"
	title.Parent = panel

	streakLabel = Instance.new("TextLabel")
	streakLabel.BackgroundTransparency = 1
	streakLabel.Position = UDim2.new(0, 14, 0, 40)
	streakLabel.Size = UDim2.new(1, -28, 0, 20)
	streakLabel.Font = Enum.Font.GothamMedium
	streakLabel.TextSize = 14
	streakLabel.TextColor3 = Color3.fromRGB(255, 200, 90)
	streakLabel.TextXAlignment = Enum.TextXAlignment.Left
	streakLabel.Text = ""
	streakLabel.Parent = panel

	for i, quest in QuestConfig.Daily do
		local card = Instance.new("Frame")
		card.Position = UDim2.new(0, 12, 0, 64 + (i - 1) * 80)
		card.Size = UDim2.new(1, -24, 0, 72)
		card.BackgroundColor3 = Color3.fromRGB(28, 30, 42)
		card.BackgroundTransparency = 0.15
		card.BorderSizePixel = 0
		card.Parent = panel
		rounded(card, 10)

		local name = Instance.new("TextLabel")
		name.BackgroundTransparency = 1
		name.Position = UDim2.new(0, 12, 0, 8)
		name.Size = UDim2.new(1, -110, 0, 20)
		name.Font = Enum.Font.GothamBold
		name.TextSize = 16
		name.TextColor3 = Color3.fromRGB(235, 238, 248)
		name.TextXAlignment = Enum.TextXAlignment.Left
		name.Text = `{quest.icon} {quest.title} — {quest.desc}`
		name.Parent = card

		local reward = Instance.new("TextLabel")
		reward.BackgroundTransparency = 1
		reward.AnchorPoint = Vector2.new(1, 0)
		reward.Position = UDim2.new(1, -12, 0, 8)
		reward.Size = UDim2.new(0, 90, 0, 20)
		reward.Font = Enum.Font.GothamBold
		reward.TextSize = 15
		reward.TextColor3 = Color3.fromRGB(255, 220, 120)
		reward.TextXAlignment = Enum.TextXAlignment.Right
		reward.Text = `+{quest.volts} ⚡`
		reward.Parent = card

		local barBack = Instance.new("Frame")
		barBack.Position = UDim2.new(0, 12, 0, 40)
		barBack.Size = UDim2.new(1, -90, 0, 14)
		barBack.BackgroundColor3 = Color3.fromRGB(14, 15, 22)
		barBack.BorderSizePixel = 0
		barBack.Parent = card
		rounded(barBack, 7)

		local fill = Instance.new("Frame")
		fill.Size = UDim2.new(0, 0, 1, 0)
		fill.BackgroundColor3 = Color3.fromRGB(120, 210, 110)
		fill.BorderSizePixel = 0
		fill.Parent = barBack
		rounded(fill, 7)

		local count = Instance.new("TextLabel")
		count.BackgroundTransparency = 1
		count.AnchorPoint = Vector2.new(1, 0)
		count.Position = UDim2.new(1, -12, 0, 38)
		count.Size = UDim2.new(0, 64, 0, 18)
		count.Font = Enum.Font.GothamMedium
		count.TextSize = 13
		count.TextColor3 = Color3.fromRGB(190, 195, 210)
		count.TextXAlignment = Enum.TextXAlignment.Right
		count.Text = `0/{quest.target}`
		count.Parent = card

		rows[quest.id] = { fill = fill, count = count, reward = reward }
	end

	-- Bottom-center: never collides with the PostRace win screen (top) or the
	-- side opener buttons.
	toast = Instance.new("TextLabel")
	toast.AnchorPoint = Vector2.new(0.5, 1)
	toast.Position = UDim2.new(0.5, 0, 1, -110)
	toast.Size = UDim2.new(0, 560, 0, 42)
	toast.BackgroundColor3 = Color3.fromRGB(20, 32, 20)
	toast.BackgroundTransparency = 0.2
	toast.BorderSizePixel = 0
	toast.Font = Enum.Font.GothamBold
	toast.TextSize = 19
	toast.TextColor3 = Color3.fromRGB(170, 230, 160)
	toast.Text = ""
	toast.Visible = false
	toast.Parent = gui
	rounded(toast, 12)
end

local function refresh()
	local quests: any, streak: any
	pcall(function()
		quests = DataController:Get("Quests")
		streak = DataController:Get("Streak")
	end)
	local progress = if type(quests) == "table" and type(quests.Progress) == "table" then quests.Progress else {}
	local claimed = if type(quests) == "table" and type(quests.Claimed) == "table" then quests.Claimed else {}
	local streakCount = if type(streak) == "table" then tonumber(streak.Count) or 1 else 1
	local mult = streakMultiplier(streakCount)

	streakLabel.Text = `🔥 Streak: {streakCount} {if streakCount == 1 then "day" else "days"} — rewards x{string.format("%.1f", mult)}`

	for _, quest in QuestConfig.Daily do
		local row = rows[quest.id]
		if not row then continue end
		local done = claimed[quest.id] == true
		local n = if done then quest.target else math.min(quest.target, tonumber(progress[quest.id]) or 0)
		row.fill.Size = UDim2.new(math.clamp(n / quest.target, 0, 1), 0, 1, 0)
		row.count.Text = if done then "DONE ✓" else `{n}/{quest.target}`
		row.count.TextColor3 = if done then Color3.fromRGB(140, 230, 130) else Color3.fromRGB(190, 195, 210)
		row.reward.Text = `+{math.floor(quest.volts * mult + 0.5)} ⚡`
	end
end

local function onQuestCompleted(payload: any)
	if type(payload) ~= "table" then return end
	toastToken += 1
	local token = toastToken
	toast.Text = `📜 Quest complete: {payload.title}  ·  +{payload.reward} ⚡`
	toast.TextTransparency = 0
	toast.BackgroundTransparency = 0.2
	toast.Visible = true
	task.delay(3.5, function()
		if toastToken ~= token then return end
		local fade = TweenService:Create(toast, TweenInfo.new(0.5), { TextTransparency = 1, BackgroundTransparency = 1 })
		fade.Completed:Once(function()
			if toastToken == token then
				toast.Visible = false
			end
		end)
		fade:Play()
	end)
	refresh()
end

function QuestsController:Init()
	buildGui()
end

function QuestsController:Start()
	MenuManager.register("Quests", {
		key = QUESTS_KEY,
		group = "panel",
		setOpen = function(open)
			panel.Visible = open
			if open then
				refresh()
			end
		end,
	})

	Network.OnClientEvent("QuestCompleted"):Connect(onQuestCompleted)

	DataController:OnReady(function()
		refresh()
		pcall(function()
			DataController:OnChange("Quests", refresh)
		end)
		pcall(function()
			DataController:OnChange("Streak", refresh)
		end)
	end)
end

return QuestsController
