--@title: MatchHudController
--[[@description:
	Minimal race HUD for the in-lobby (instanced) matches — the client end of the match loop.
	Listens to the per-match round events that Match fires to its members (RoundPhase / Countdown /
	LapUpdated / RacePositions / Scoreboard) and shows a countdown, a lap + position bar, and a
	results card. Because Match scopes those events to the layer's members, this only ever reflects
	the local player's own match. Code-built so it doesn't depend on the authored race GUIs (which
	live in the round-system place, not the lobby). Skipped on reserved match servers, where the
	full authored RaceHUD runs instead.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")

local Network = require(ReplicatedStorage.Scripts.Network)
local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local LapDisplay = Import("LapDisplay")

local MatchHudController = {}

local player = Players.LocalPlayer

local PANEL = Color3.fromRGB(20, 24, 36)
local GREEN = Color3.fromRGB(95, 205, 130)
local GOLD = Color3.fromRGB(240, 200, 80)

local screen: ScreenGui
local countdown: TextLabel
local bar: Frame
local lapLabel: TextLabel
local posLabel: TextLabel
local results: Frame
local timer: TextLabel

-- Time-limited race: countdown clock, no lap goal. Duration arrives on the Racing phase.
local racingStartedAt: number? = nil
local raceDuration = 120

local function corner(p: Instance, r: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, r)
	c.Parent = p
end

local function label(parent: Instance, size: UDim2, pos: UDim2, font: Enum.Font, color: Color3): TextLabel
	local l = Instance.new("TextLabel")
	l.Size, l.Position = size, pos
	l.BackgroundTransparency = 1
	l.Text = ""
	l.TextColor3 = color
	l.TextScaled = true
	l.Font = font
	l.Parent = parent
	return l
end

local function buildUI()
	screen = Instance.new("ScreenGui")
	screen.Name = "MatchHud"
	screen.ResetOnSpawn = false
	screen.IgnoreGuiInset = true
	screen.DisplayOrder = 6
	screen.Parent = player:WaitForChild("PlayerGui")

	countdown = label(screen, UDim2.fromScale(0.3, 0.25), UDim2.fromScale(0.35, 0.3), Enum.Font.GothamBlack, Color3.fromRGB(255, 255, 255))
	countdown.Visible = false
	local cs = Instance.new("UIStroke")
	cs.Thickness = 4
	cs.Color = Color3.fromRGB(0, 0, 0)
	cs.Parent = countdown

	bar = Instance.new("Frame")
	bar.Size = UDim2.fromScale(0.26, 0.07)
	bar.Position = UDim2.fromScale(0.37, 0.03)
	bar.BackgroundColor3 = PANEL
	bar.BackgroundTransparency = 0.2
	bar.Visible = false
	corner(bar, 10)
	bar.Parent = screen
	lapLabel = label(bar, UDim2.fromScale(0.5, 0.8), UDim2.fromScale(0.02, 0.1), Enum.Font.GothamBold, Color3.fromRGB(235, 238, 248))
	lapLabel.TextXAlignment = Enum.TextXAlignment.Left
	posLabel = label(bar, UDim2.fromScale(0.45, 0.8), UDim2.fromScale(0.53, 0.1), Enum.Font.GothamBlack, GOLD)
	posLabel.TextXAlignment = Enum.TextXAlignment.Right

	timer = label(screen, UDim2.fromScale(0.16, 0.05), UDim2.fromScale(0.42, 0.115), Enum.Font.GothamBold, Color3.fromRGB(34, 200, 255))
	timer.Visible = false

	results = Instance.new("Frame")
	results.AnchorPoint = Vector2.new(0.5, 0.5)
	results.Position = UDim2.fromScale(0.5, 0.5)
	results.Size = UDim2.fromScale(0.34, 0.5)
	results.BackgroundColor3 = PANEL
	results.Visible = false
	corner(results, 16)
	results.Parent = screen
	label(results, UDim2.fromScale(0.8, 0.1), UDim2.fromScale(0.1, 0.04), Enum.Font.GothamBlack, GOLD).Text = "RESULTS"
end

local function setBar(visible: boolean)
	bar.Visible = visible
	timer.Visible = visible
	if visible then
		lapLabel.Text = LapDisplay.counter(0)
		posLabel.Text = ""
	end
end

local function flashGo()
	countdown.Text = "GO!"
	countdown.TextColor3 = GREEN
	countdown.Visible = true
	task.delay(0.8, function()
		countdown.Visible = false
		countdown.TextColor3 = Color3.fromRGB(255, 255, 255)
	end)
end

local function showResults(list: { any })
	for _, c in results:GetChildren() do
		if c:IsA("Frame") then
			c:Destroy()
		end
	end
	for i, entry in list do
		if i > 8 then
			break
		end
		local row = Instance.new("Frame")
		row.Size = UDim2.fromScale(0.9, 0.1)
		row.Position = UDim2.fromScale(0.05, 0.16 + (i - 1) * 0.1)
		row.BackgroundColor3 = if entry.userId == player.UserId then Color3.fromRGB(40, 60, 50) else Color3.fromRGB(30, 35, 50)
		corner(row, 8)
		row.Parent = results
		label(row, UDim2.fromScale(0.15, 0.8), UDim2.fromScale(0.03, 0.1), Enum.Font.GothamBlack, GOLD).Text = "#" .. tostring(entry.position or i)
		label(row, UDim2.fromScale(0.5, 0.8), UDim2.fromScale(0.2, 0.1), Enum.Font.GothamMedium, Color3.fromRGB(230, 234, 246)).Text = entry.name or "?"
		local coins = label(row, UDim2.fromScale(0.28, 0.8), UDim2.fromScale(0.69, 0.1), Enum.Font.GothamBold, GOLD)
		coins.Text = `+{entry.coins or 0} ⚡`
		coins.TextXAlignment = Enum.TextXAlignment.Right
	end
	results.Visible = true
	task.delay(13, function()
		results.Visible = false
	end)
end

function MatchHudController:Init() end

function MatchHudController:Start()
	-- Reserved match servers run the full authored RaceHUD; this minimal HUD is only for the
	-- instanced lobby.
	if MatchmakingConfig.IsMatchPlace() then
		return
	end
	-- Fallback only: if an authored race HUD ships in THIS place — the legacy RaceTopHud (driven by
	-- RaceHUDController) or the unified RaceInfoHud (driven by the InGameHud controller) — that real
	-- HUD runs in-lobby and this code-built stand-in would just double up. Check StarterGui (always
	-- populated) rather than PlayerGui (populated late) so the guard is race-free.
	if StarterGui:FindFirstChild("RaceTopHud", true) or StarterGui:FindFirstChild("RaceInfoHud", true) then
		return
	end
	buildUI()

	-- Off the loader's Start barrier: OnClientEvent waits for the remotes (created by
	-- MatchManager) and we must never stall the loader on that.
	task.spawn(function()

	Network.OnClientEvent("RoundPhase"):Connect(function(data)
		if type(data) ~= "table" then
			return
		end
		local phase = data.phase
		if phase == "Racing" then
			raceDuration = tonumber(data.duration) or raceDuration
			racingStartedAt = os.clock()
			setBar(true)
		elseif phase == "Loading" then
			setBar(false)
			results.Visible = false
		elseif phase == "Intermission" then
			setBar(false)
			countdown.Visible = false
		end
	end)

	-- The authored image overlay (SharedUI.Countdown, driven by CountdownController) owns the 3/2/1/GO
	-- visuals whenever it ships; this code-built text is only a last-resort fallback without it.
	--
	-- Asked for the NUMBERED IMAGES, not the name: three shop/quest restock clocks ship a label called
	-- Countdown too, and any of them satisfying this would switch off the fallback on a place where the
	-- real overlay is missing — leaving no countdown at all.
	local hasOverlay = false
	for _, node in StarterGui:GetDescendants() do
		if node.Name == "Countdown" and node:FindFirstChild("1") then
			hasOverlay = true
			break
		end
	end
	Network.OnClientEvent("Countdown"):Connect(function(n)
		if type(n) ~= "number" or hasOverlay then
			return
		end
		if n > 0 then
			countdown.Text = tostring(n)
			countdown.Visible = true
		else
			flashGo()
		end
	end)

	Network.OnClientEvent("LapUpdated"):Connect(function(data)
		if type(data) == "table" and data.userId == player.UserId then
			lapLabel.Text = LapDisplay.counter(data.lap)
		end
	end)

	Network.OnClientEvent("RacePositions"):Connect(function(data)
		if type(data) ~= "table" or type(data.order) ~= "table" then
			return
		end
		for rank, userId in data.order do
			if userId == player.UserId then
				posLabel.Text = `P{rank}/{data.total}`
				return
			end
		end
	end)

	Network.OnClientEvent("Scoreboard"):Connect(function(list)
		if type(list) == "table" then
			showResults(list)
		end
	end)

	end)

	-- Race clock: count the (server-sent) race duration down while racing.
	task.spawn(function()
		while true do
			task.wait(0.25)
			if timer.Visible and racingStartedAt then
				local remaining = math.max(0, raceDuration - (os.clock() - racingStartedAt))
				timer.Text = string.format("%d:%02d", math.floor(remaining / 60), math.floor(remaining % 60))
			end
		end
	end)
end

return MatchHudController
