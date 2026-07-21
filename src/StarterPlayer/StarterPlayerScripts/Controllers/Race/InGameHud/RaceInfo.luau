--@title: InGameHud.RaceInfo
--[[@description:
	The status-readout sections of the InGameHUD: the top "Tier and Lap" block (lap counter + race
	clock) and the right-side "Mini Leaderboard" (ranked rows + a Global/Team filter toggle). Both are
	fed by the same server broadcasts the old RaceTopHud used — RoundPhase / LapUpdated / RacePositions —
	so this is a re-skin of that data onto the authored design, scoped to the local player's match.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Network = require(ReplicatedStorage.Scripts.Network)
local Enums = require(ReplicatedStorage.Scripts.Enums)
local RoundConfig = require(ReplicatedStorage.Config.RoundConfig)
local MatchScene = Import("Scripts/MatchScene")
local UIAnim = Import("UIAnim")
local LapDisplay = Import("LapDisplay")

local RaceInfo = {}

local GOLD = Color3.fromRGB(240, 200, 80)
local WHITE = Color3.fromRGB(255, 255, 255)
local DIM = Color3.fromRGB(150, 156, 168)
local WARNING = Color3.fromRGB(255, 80, 80)

local player = Players.LocalPlayer

local ctx: any
local lapMain: TextLabel? = nil
local lapShadow: TextLabel? = nil
local timerMain: TextLabel? = nil
local timerShadow: TextLabel? = nil
local rows: { Frame } = {}
local globalBtn: GuiButton? = nil
local teamBtn: GuiButton? = nil

local phase: string? = nil
local racingStartedAt: number? = nil
local raceDuration = RoundConfig.RaceDuration
local lastOrder: { any } = {}
local mode = "global" -- "global" | "team"

local function ordinal(n: number): string
	local two = n % 100
	if two >= 11 and two <= 13 then
		return `{n}th`
	end
	local suffix = ({ "st", "nd", "rd" })[n % 10] or "th"
	return `{n}{suffix}`
end

local function setPair(main: TextLabel?, shadow: TextLabel?, text: string)
	if main then main.Text = text end
	if shadow then shadow.Text = text end
end

-- Set every TextLabel under a small authored node (main + its Shadow mirror) to the same string.
local function setNode(node: Instance?, text: string)
	if not node then return end
	for _, d in node:GetDescendants() do
		if d:IsA("TextLabel") then d.Text = text end
	end
end

local function fmtClock(seconds: number): string
	if seconds >= 60 then
		return string.format("%d:%02d Left!", seconds // 60, seconds % 60)
	end
	return string.format("%ds Left!", seconds)
end

local function renderClock()
	if phase == Enums.Phase.Racing and racingStartedAt then
		local remaining = math.max(0, raceDuration - (os.clock() - racingStartedAt))
		local seconds = math.ceil(remaining)
		setPair(timerMain, timerShadow, fmtClock(seconds))
		if timerMain then
			timerMain.TextColor3 = if seconds <= RoundConfig.WarningEffectStartingTime and seconds % 2 == 0
				then WARNING else Color3.fromRGB(34, 200, 255)
		end
	end
end

-- LEADERBOARD ---------------------------------------------------------------

local function usernameFor(userId: number, fallback: string): string
	local p = Players:GetPlayerByUserId(userId)
	return if p then "@" .. p.Name else fallback
end

local function myTeamId(): any
	local kart = MatchScene.findByOwner(player.UserId)
	return kart and kart:GetAttribute("TeamId")
end

local function filteredOrder(): { any }
	if mode ~= "team" then
		return lastOrder
	end
	local team = myTeamId()
	if team == nil then
		return lastOrder -- no teams in this mode: fall back to the full field
	end
	local out: { any } = {}
	for _, entry in lastOrder do
		local kart = MatchScene.findByOwner(tonumber(entry.userId) or -1)
		if kart and kart:GetAttribute("TeamId") == team then
			table.insert(out, entry)
		end
	end
	return out
end

local function fillRow(row: Frame, entry: any, rank: number)
	local dau = row:FindFirstChild("DisplayAndUser")
	local displayName = dau and dau:FindFirstChild("DisplayName")
	local username = dau and dau:FindFirstChild("Username")
	local isMe = tonumber(entry.userId) == player.UserId

	setNode(displayName, tostring(entry.name or "?"))
	setNode(username, usernameFor(tonumber(entry.userId) or -1, ""))
	setNode(row:FindFirstChild("LapsDone"), string.format("%d Laps", LapDisplay.count(entry.lap)))
	setNode(row:FindFirstChild("Place"), if entry.finished then "FIN" else ordinal(rank))

	-- Highlight the local player's row by gilding its display name.
	if displayName then
		local nameMain = displayName:FindFirstChild("DisplayName")
		if nameMain and nameMain:IsA("TextLabel") then
			nameMain.TextColor3 = if isMe then GOLD else WHITE
		end
	end
end

local function renderLeaderboard()
	local order = filteredOrder()
	for i, row in rows do
		local entry = order[i]
		if entry then
			row.Visible = true
			fillRow(row, entry, i)
		else
			row.Visible = false
		end
	end
end

local function setModeButtons()
	local function tint(btn: GuiButton?, on: boolean)
		if not btn then return end
		local title = btn:FindFirstChild("Title")
		if title then
			for _, d in title:GetDescendants() do
				if d:IsA("TextLabel") and d.Name ~= "Shadow" then
					d.TextColor3 = if on then GOLD else DIM
				end
			end
		end
	end
	tint(globalBtn, mode == "global")
	tint(teamBtn, mode == "team")
end

-- EVENTS --------------------------------------------------------------------

local function onRoundPhase(payload: any)
	if type(payload) ~= "table" then return end
	phase = payload.phase
	if phase == Enums.Phase.Countdown then
		setPair(lapMain, lapShadow, LapDisplay.counter(0))
		racingStartedAt = nil
		setPair(timerMain, timerShadow, fmtClock(raceDuration))
	elseif phase == Enums.Phase.Racing then
		raceDuration = tonumber(payload.duration) or RoundConfig.RaceDuration
		racingStartedAt = os.clock()
		lastOrder = {}
		renderClock()
		renderLeaderboard()
	else
		racingStartedAt = nil
		lastOrder = {}
		renderLeaderboard()
	end
end

local function onLapUpdated(payload: any)
	if type(payload) ~= "table" or payload.userId ~= player.UserId then return end
	setPair(lapMain, lapShadow, LapDisplay.counter(payload.lap))
end

local function onRacePositions(payload: any)
	if type(payload) ~= "table" or type(payload.order) ~= "table" then return end
	lastOrder = payload.order
	renderLeaderboard()
end

function RaceInfo.mount(context: any)
	ctx = context

	local tierLap = ctx.find("RaceInfoHud")
	if tierLap then
		local lapBlock = tierLap:FindFirstChild("Lap")
		local timerBlock = tierLap:FindFirstChild("Timer")
		lapMain = lapBlock and lapBlock:FindFirstChild("Lap") :: TextLabel?
		lapShadow = lapBlock and lapBlock:FindFirstChild("Shadow") :: TextLabel?
		timerMain = timerBlock and timerBlock:FindFirstChild("Timer") :: TextLabel?
		timerShadow = timerBlock and timerBlock:FindFirstChild("Shadow") :: TextLabel?
	end

	local mini = ctx.find("MiniLeaderboard")
	local content = mini and mini:FindFirstChild("Content")
	if content then
		for _, child in content:GetChildren() do
			if child:IsA("Frame") and child.Name == "LB1" then
				table.insert(rows, child)
			end
		end
	end
	local bottom = mini and mini:FindFirstChild("BottomButtons")
	globalBtn = bottom and bottom:FindFirstChild("GlobalButton") :: GuiButton?
	teamBtn = bottom and bottom:FindFirstChild("TeamButton") :: GuiButton?
	if globalBtn then
		UIAnim.bindButton(globalBtn)
		globalBtn.Activated:Connect(function()
			mode = "global"
			setModeButtons()
			renderLeaderboard()
		end)
	end
	if teamBtn then
		UIAnim.bindButton(teamBtn)
		teamBtn.Activated:Connect(function()
			mode = "team"
			setModeButtons()
			renderLeaderboard()
		end)
	end
	setModeButtons()
	renderLeaderboard()
end

function RaceInfo.start()
	-- Off the loader Start barrier: the match remotes are server-created and may land after boot.
	task.spawn(function()
		Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
		Network.OnClientEvent("LapUpdated"):Connect(onLapUpdated)
		Network.OnClientEvent("RacePositions"):Connect(onRacePositions)
	end)
	task.spawn(function()
		while true do
			task.wait(1 / 10)
			renderClock()
		end
	end)
end

return RaceInfo
