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
local CLOCK_CALM = Color3.fromRGB(34, 200, 255)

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
local overtime = false
local lastOrder: { any } = {}
local mode = "global" -- "global" | "team"

local lapBlock: GuiObject? = nil
local timerBlock: GuiObject? = nil
local lastShownSecond: number? = nil
local lastRankOf: { [number]: number } = {} -- userId -> rank at the previous broadcast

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
	if overtime then
		return string.format("OVERTIME %ds", seconds)
	end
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
		local warnAt = RoundConfig.WarningEffectStartingTime
		local urgent = seconds <= warnAt
		if timerMain then
			-- Ramps toward the warning colour as the window closes, instead of flipping between two
			-- colours on even seconds -- that read as a glitch rather than as time running out.
			-- Overtime is pinned at full heat: every second of it is the last one.
			local heat = if overtime then 1 elseif urgent then 1 - math.clamp(seconds / math.max(warnAt, 1), 0, 1) else 0
			timerMain.TextColor3 = CLOCK_CALM:Lerp(WARNING, heat)
		end
		-- A heartbeat on each whole second of the warning window: renderClock runs at 10Hz, so gate the
		-- punch on the DISPLAYED second changing rather than on elapsed time.
		if urgent and seconds ~= lastShownSecond and timerBlock then
			-- The beat gets harder as the clock runs down: barely there at the top of the window,
			-- unmissable on the last few seconds.
			local heat = 1 - math.clamp(seconds / math.max(warnAt, 1), 0, 1)
			UIAnim.punch(timerBlock, 1.10 + heat * 0.22)
		end
		lastShownSecond = seconds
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

-- Overtakes are called out on the LOCAL player's row only — every row reacting turns a shuffling
-- field into noise. It's a stroke flash rather than a scale punch because the rows sit under the
-- authored list layout, where scaling one row shifts every row under it.
local GAIN = Color3.fromRGB(120, 255, 160)
local LOSS = Color3.fromRGB(255, 120, 120)

local function reactToRank(row: Frame, entry: any, rank: number)
	local userId = tonumber(entry.userId)
	if not userId then
		return
	end
	local prev = lastRankOf[userId]
	lastRankOf[userId] = rank
	if prev == nil or prev == rank or userId ~= player.UserId then
		return
	end
	UIAnim.flash(row, if rank < prev then GAIN else LOSS)
end

local function renderLeaderboard()
	local order = filteredOrder()
	for i, row in rows do
		local entry = order[i]
		if entry then
			row.Visible = true
			fillRow(row, entry, i)
			reactToRank(row, entry, i)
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
	-- Any phase edge clears the reaction memory, so a fresh race can't flash an "overtake" off ranks
	-- carried over from the last one.
	lastRankOf = {}
	lastShownSecond = nil
	overtime = false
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
	local text = LapDisplay.counter(payload.lap)
	local changed = lapMain ~= nil and lapMain.Text ~= text
	setPair(lapMain, lapShadow, text)
	if changed and lapBlock then
		-- Completing a lap is the single biggest beat in a race and it used to be a text swap. Punch
		-- the block, flash its rim, and ramp the number through gold and back so the change is
		-- unmissable even in peripheral vision.
		UIAnim.punch(lapBlock, 1.3)
		UIAnim.flash(lapBlock, GOLD)
		if lapMain then
			lapMain.TextColor3 = GOLD
			UIAnim.springTo(lapMain, { TextColor3 = WHITE }, { 1, 3.2 })
		end
	end
end

-- Sudden death: the clock restarts on the overtime window and the race stays in the Racing phase,
-- so the HUD only has to re-base its own timer.
local function onOvertime(payload: any)
	if type(payload) ~= "table" then return end
	overtime = true
	raceDuration = tonumber(payload.duration) or 0
	racingStartedAt = os.clock()
	lastShownSecond = nil
	renderClock()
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
		local lap = tierLap:FindFirstChild("Lap")
		local timer = tierLap:FindFirstChild("Timer")
		lapBlock = if lap and lap:IsA("GuiObject") then lap else nil
		timerBlock = if timer and timer:IsA("GuiObject") then timer else nil
		lapMain = lap and lap:FindFirstChild("Lap") :: TextLabel?
		lapShadow = lap and lap:FindFirstChild("Shadow") :: TextLabel?
		timerMain = timer and timer:FindFirstChild("Timer") :: TextLabel?
		timerShadow = timer and timer:FindFirstChild("Shadow") :: TextLabel?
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
		Network.OnClientEvent("RaceOvertime"):Connect(onOvertime)
	end)
	task.spawn(function()
		while true do
			task.wait(1 / 10)
			renderClock()
		end
	end)
end

return RaceInfo
