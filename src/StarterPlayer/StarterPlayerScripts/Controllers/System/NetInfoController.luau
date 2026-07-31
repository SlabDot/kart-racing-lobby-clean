--@title: NetInfoController
--[[@description: The thin white "Europe · 42 ms" readout in the bottom-right corner — server region
	(ReplicatedStorage "ServerRegion", written by ServerRegionService) and the local player's live
	ping. No background, always on. Client-only. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local NetInfoController = {}

local REGION_ATTR = "ServerRegion"
local REFRESH = 1

local player = Players.LocalPlayer
local label: TextLabel

local function text(): string
	local ping = math.floor(player:GetNetworkPing() * 1000 + 0.5)
	local region = ReplicatedStorage:GetAttribute(REGION_ATTR)
	local ms = `{ping} ms`
	return if type(region) == "string" and region ~= "" then `{region}  ·  {ms}` else ms
end

function NetInfoController:Init()
	local gui = Instance.new("ScreenGui")
	gui.Name = "NetInfo"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = false
	gui.DisplayOrder = 50
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	label = Instance.new("TextLabel")
	label.Name = "Readout"
	label.AnchorPoint = Vector2.new(1, 1)
	label.Position = UDim2.new(1, -14, 1, -10)
	label.Size = UDim2.fromOffset(240, 18)
	label.BackgroundTransparency = 1
	label.FontFace = Font.new("rbxasset://fonts/families/GothamSSm.json", Enum.FontWeight.Light)
	label.TextColor3 = Color3.new(1, 1, 1)
	label.TextTransparency = 0.25
	label.TextSize = 14
	label.TextXAlignment = Enum.TextXAlignment.Right
	label.Text = ""
	label.Parent = gui

	gui.Parent = player:WaitForChild("PlayerGui")
end

function NetInfoController:Start()
	task.spawn(function()
		while true do
			label.Text = text()
			task.wait(REFRESH)
		end
	end)
end

return NetInfoController
