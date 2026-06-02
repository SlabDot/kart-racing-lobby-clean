--@title: KartSelectorController
--@author: wharkk
--@date: 05/09/26
--[[@description:
	Kart picker shown to the local player. When nothing is spawned,
	every button is green and clicking one fires SpawnKart. While a
	kart is active, that button turns red (click to DespawnKart) and
	the other buttons dim out, so switching karts is a two step flow:
	despawn the current one, wait for the server cooldown, then click
	the next.

	Reads kart Models from ReplicatedStorage.Assets.KartModels and
	derives normalized stat bars from each model's optional
	Configuration overrides via Shared.Kart.KartStatsBars. SELECTOR_ORDER
	pins display order; entries whose Model is missing from KartModels
	are skipped.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Shared
local Kart = Shared:WaitForChild("Kart")
local KartStatsBars = require(Kart:WaitForChild("KartStatsBars"))
local Network = require(Shared.Network)

local kartModels = ReplicatedStorage.Assets:WaitForChild("KartModels")

local SELECTOR_ORDER = { "Default", "Speedy", "Heavy", "GoKart" }
local STAT_BARS = {
	{ label = "Speed", field = "Speed" },
	{ label = "Accel", field = "Accel" },
	{ label = "Brake", field = "Brake" },
	{ label = "Grip", field = "Grip" },
}

local DESPAWN_COLOR = Color3.fromRGB(200, 70, 70)
local DISABLED_COLOR = Color3.fromRGB(110, 110, 110)

local KartSelectorController = {}

local player = Players.LocalPlayer
local container: Instance
local template: TextButton
local spawnColor: Color3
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

local function populateButton(button: TextButton, key: string, bars: { [string]: number })
	local title = button:FindFirstChildOfClass("TextLabel")
	if title then
		title.Text = key
	end

	local barsHolder = button:FindFirstChildOfClass("Frame")
	if not barsHolder then
		return
	end

	for _, bar in STAT_BARS do
		setBarFill(barsHolder, bar.label, bars[bar.field] or 0)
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
end

function KartSelectorController:Start()
	for _, key in SELECTOR_ORDER do
		local model = kartModels:FindFirstChild(key)
		if not model or not model:IsA("Model") then
			warn(string.format(
				"[KartSelectorController] '%s' missing from KartModels, skipped", key))
			continue
		end

		local bars = KartStatsBars.Compute(model)

		local button = template:Clone()
		button.Name = key
		button.Visible = true

		populateButton(button, key, bars)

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
