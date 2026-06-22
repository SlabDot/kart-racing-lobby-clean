--@title: QuestsController
--[[@description: Quest-completion toast. The daily-task viewer now lives in the authored
	lobby UI (LobbyUIController drives Import UI.TasksFrame); this controller only pops a
	center-top toast when QuestService fires QuestCompleted. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)

local QuestsController = {}

local player = Players.LocalPlayer
local DONE = Color3.fromRGB(120, 220, 140)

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

function QuestsController:Init() end

function QuestsController:Start()
	Network.OnClientEvent("QuestCompleted"):Connect(toast)
end

return QuestsController
