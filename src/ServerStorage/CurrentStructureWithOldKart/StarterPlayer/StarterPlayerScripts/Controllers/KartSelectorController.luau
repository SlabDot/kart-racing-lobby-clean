--@title: KartSelectorController
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Kart picker shown to the local player. When nothing is spawned,
	every button is green and clicking one fires SpawnKart. While a
	kart is active, that button turns red (click to DespawnKart) and
	the other buttons dim out, so switching karts is a two step flow:
	despawn the current one, wait for the server cooldown, then click
	the next.

	Populates a TextButton template (child of this module) per stats
	key, parents it under PlayerGui.KartSelector.Frame, and sets
	normalized stat bars from KartStatsProcessor.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Shared
local KartSystem = Shared.KartSystem
local Config = ReplicatedStorage.Config

local KartStats = require(Config.KartStats)
local KartStatsProcessor = require(KartSystem.KartStatsProcessor)
local Network = require(Shared.Network)

local SELECTOR_ORDER = { "Default", "Speedy", "Heavy", "GoKart" }
local STAT_BARS = {
	{ label = "Speed", field = "TopSpeedNorm" },
	{ label = "Accel", field = "AccelerationNorm" },
	{ label = "Brake", field = "BrakingNorm" },
	{ label = "Grip", field = "HandlingNorm" },
}

local DESPAWN_COLOR = Color3.fromRGB(200, 70, 70)
local DISABLED_COLOR = Color3.fromRGB(110, 110, 110)

local KartSelectorController = {}

local player = Players.LocalPlayer
local container: Instance
local template: TextButton
local spawnColor: Color3
local processed: { [string]: any }
local currentKey: string? = nil
local buttons: { [string]: TextButton } = {}

local function findBarByLabel(barsHolder, label)
	for _, row in barsHolder:QueryDescendants("Frame") do
		local rowLabel = row:FindFirstChildOfClass("TextLabel")
		if rowLabel and rowLabel.Text == label then
			return row
		end
	end
	
	return nil
end

local function setBarFill(barsHolder, label, value)
	local row = findBarByLabel(barsHolder, label)
	if not row then
		return
	end
	
	local track = row:FindFirstChildOfClass("Frame")
	local fill = track and track:FindFirstChildOfClass("Frame")
	if fill then
		fill.Size = UDim2.fromScale(math.clamp(value, 0, 1), fill.Size.Y.Scale)
	end
end

local function populateButton(button: TextButton, key: string)
	local kartStats = processed[key]
	if not kartStats then
		return 
	end

	local title = button:FindFirstChildOfClass("TextLabel")
	if title then 
		title.Text = key
	end

	local barsHolder = button:FindFirstChildOfClass("Frame")
	if not barsHolder then 
		return 
	end

	for _, bar in STAT_BARS do
		setBarFill(barsHolder, bar.label, kartStats[bar.field] or 0)
	end
end

local function refreshColors()
	for key, button in buttons do
		if key == currentKey then
			button.BackgroundColor3 = DESPAWN_COLOR
		elseif currentKey then
			button.BackgroundColor3 = DISABLED_COLOR
		else
			button.BackgroundColor3 = spawnColor
		end
	end
end

local function onButtonClicked(key: string)
	if currentKey == key then
		currentKey = nil
		
		Network:FireServer("DespawnKart")
		
		refreshColors()
		
	elseif currentKey == nil then
		currentKey = key
		
		Network:FireServer("SpawnKart", key)
		
		refreshColors()
	end
end

function KartSelectorController:Init()
	local playerGui = player:WaitForChild("PlayerGui")
	container = playerGui:WaitForChild("KartSelector"):WaitForChild("Frame")
	template = script:WaitForChild("Template") :: TextButton
	spawnColor = template.BackgroundColor3
	processed = KartStatsProcessor.Process(KartStats)
end

function KartSelectorController:Start()
	for _, key in SELECTOR_ORDER do
		local button = template:Clone()
		button.Name = key
		button.Visible = true

		populateButton(button, key)

		button.Activated:Connect(function()
			onButtonClicked(key)
		end)

		button.Parent = container
		buttons[key] = button
	end

	player.CharacterAdded:Connect(function()
		currentKey = nil
		refreshColors()
	end)
end

return KartSelectorController
