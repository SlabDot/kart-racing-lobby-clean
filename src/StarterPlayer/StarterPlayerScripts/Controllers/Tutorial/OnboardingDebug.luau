--!strict
--@title: OnboardingDebug
--[[@description:
	Every player in the server wears a plate saying where onboarding has them: before the first race,
	mid-race, which lobby beat, or done -- plus Mini Mode ownership and Volts.

	TWO WAYS ON, because they answer different questions. Settings > Karts > Onboarding Plates leaves
	them up while you walk the lobby; holding F4 is the peek, for when you are looking at one player
	and do not want to open a menu. Either one runs the same poll.

	The roster comes from Services/Round/Tutorial/LobbyGuideService, which re-checks admin -- the
	setting row is staff-gated and the attribute read here is client-side, so neither is the guard.
]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)

local OnboardingDebug = {}

local KEY = Enum.KeyCode.F4
local SETTING = "Setting_OnboardingPlates"
local REMOTE = "OnboardingRoster"
local REFRESH = 2

local localPlayer = Players.LocalPlayer
local plates: { [number]: BillboardGui } = {}
local held = false
local running = false

local function clear()
	for id, plate in plates do
		plate:Destroy()
		plates[id] = nil
	end
end

local function line(parent: Instance, order: number, text: string, colour: Color3, size: number)
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, size)
	label.LayoutOrder = order
	label.Font = Enum.Font.GothamBold
	label.TextScaled = true
	label.TextColor3 = colour
	label.TextStrokeTransparency = 0.4
	label.Text = text
	label.Parent = parent
end

local function plateFor(player: Player): BillboardGui?
	local head = player.Character and player.Character:FindFirstChild("Head")
	if not head then
		return nil
	end
	local plate = plates[player.UserId]
	if plate and plate.Adornee == head then
		return plate
	end
	if plate then
		plate:Destroy()
	end
	plate = Instance.new("BillboardGui")
	plate.Name = "OnboardingPlate"
	plate.Adornee = head
	-- Four lines now, so the plate is taller rather than the text smaller: the fractions in `draw`
	-- sum to 1, and squeezing a fourth into the old height cost every line a fifth of its size.
	plate.Size = UDim2.fromScale(9, 3.8)
	plate.StudsOffsetWorldSpace = Vector3.new(0, 4, 0)
	plate.AlwaysOnTop = true
	plate.MaxDistance = 300
	plate.Parent = localPlayer:WaitForChild("PlayerGui")
	local list = Instance.new("UIListLayout")
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Parent = plate
	plates[player.UserId] = plate
	return plate
end

local function draw(rows: { [string]: any })
	for id, plate in plates do
		if not rows[tostring(id)] then
			plate:Destroy()
			plates[id] = nil
		end
	end
	for _, player in Players:GetPlayers() do
		local row = rows[tostring(player.UserId)]
		if typeof(row) ~= "table" then
			continue
		end
		local plate = plateFor(player)
		if not plate then
			continue
		end
		for _, child in plate:GetChildren() do
			if child:IsA("TextLabel") then
				child:Destroy()
			end
		end
		local stuck = row.stage ~= "onboarded"
		line(plate, 1, player.Name, Color3.fromRGB(255, 255, 255), 0.24)
		line(plate, 2, row.stage, if stuck then Color3.fromRGB(255, 196, 64) else Color3.fromRGB(120, 235, 130), 0.32)
		line(plate, 3, string.format("MiniMode %s  ·  races %d (mm %d)  ·  %d Volts",
			if row.owns then "owned" else "NOT owned", row.races, row.matchmade, row.volts),
			if row.owns then Color3.fromRGB(200, 200, 200) else Color3.fromRGB(255, 120, 120), 0.22)
		-- The session, straight from the server (WatchDog owns the wording). Blue because it is not a
		-- verdict on the player like the two lines above it -- it is the shape of their visit.
		line(plate, 4, tostring(row.session or ""), Color3.fromRGB(140, 190, 255), 0.22)
	end
end

-- Polled rather than pushed: it is on screen only while a key is down, and a stage that moves inside
-- those two seconds is not what anyone is holding the key to see.
local function wanted(): boolean
	return held or localPlayer:GetAttribute(SETTING) == true
end

local function watch()
	while wanted() do
		local ok, rows = Network.invoke(REMOTE)
		if not wanted() then
			break
		end
		if ok and typeof(rows) == "table" then
			draw(rows)
		end
		task.wait(REFRESH)
	end
	running = false
	clear()
end

-- One loop however many ways it was asked for: the key can go down while the setting is already on.
local function arm()
	if running or not wanted() then
		return
	end
	running = true
	task.spawn(watch)
end

function OnboardingDebug:Init() end

function OnboardingDebug:Start()
	UserInputService.InputBegan:Connect(function(input, processed)
		if processed or input.KeyCode ~= KEY or held then
			return
		end
		if localPlayer:GetAttribute("IsAdmin") ~= true then
			return
		end
		held = true
		arm()
	end)
	UserInputService.InputEnded:Connect(function(input)
		if input.KeyCode == KEY then
			held = false
		end
	end)
	-- Also covers the profile hydrating on join, which is when a saved ON lands.
	localPlayer:GetAttributeChangedSignal(SETTING):Connect(arm)
	arm()
end

return OnboardingDebug
