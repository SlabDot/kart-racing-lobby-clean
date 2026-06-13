--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: RaceResultsController
--[[@description:
	The single end-of-race card. VISUALS are AUTHORED at StarterGui.RaceResults.Root.Card:
		Header                       -- VICTORY / DEFEAT / RACE OVER
		Podium.Slot1/Slot2/Slot3     -- top-3 tiers, each: Avatar, PlayerName, Time (+ static Bar/PlaceNum)
		WinnerLabel                  -- winner name / winning team
		YourResult.PlaceLabel        -- your placement · laps · time
		YourResult.CoinsLabel        -- your rewards (Volts / XP / level-up)
		Standings (ScrollingFrame)   -- full field, one RowTemplate clone per racer
	This driver finds those nodes and fills them from the Scoreboard payload; a missing
	GUI disables the presentation gracefully. Replaces both the old 4-label win screen
	AND the separate Scoreboard panel (consolidated here).

	Events: Scoreboard -> fill + show the card; RacerFinished -> finish toasts;
	RoundPhase -> hide on Intermission/Voting, spectator notice on Racing; Countdown/
	LapUpdated -> reserved race SFX.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")

local Shared = ReplicatedStorage.Shared
local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local SoundKit = require(Shared.SoundKit)
local HudScale = require(script.Parent.HudScale)
local Notice = require(script.Parent:WaitForChild("Notice"))

local GOLD = Color3.fromRGB(34, 200, 255) -- cyan accent (victory / winner line)
local RED = Color3.fromRGB(255, 90, 90)
local WHITE = Color3.fromRGB(235, 235, 245)
local DIM = Color3.fromRGB(180, 185, 200)

local HEADSHOT_TYPE = Enum.ThumbnailType.HeadShot
local HEADSHOT_SIZE = Enum.ThumbnailSize.Size150x150
local MAX_THUMBNAIL_CACHE = 24

local RaceResultsController = {}

local player = Players.LocalPlayer

-- Bound nodes (nil until buildGui resolves the authored card).
local card: Frame?
local headerLabel: TextLabel?
local slots: { Frame } = {}
local winnerLabel: TextLabel?
local placeLabel: TextLabel?
local coinsLabel: TextLabel?
local standings: ScrollingFrame?
local rowTemplate: Frame?

-- ===== headshot LRU cache (moved from the retired ScoreboardController) =====
local thumbCache: { [number]: string } = {}
local thumbOrder: { number } = {}

local function touch(userId: number)
	for i, id in thumbOrder do
		if id == userId then
			table.remove(thumbOrder, i)
			break
		end
	end
	table.insert(thumbOrder, userId)
end

local function loadHeadshot(userId: number, image: ImageLabel)
	if userId <= 0 then
		return
	end
	local cached = thumbCache[userId]
	if cached then
		touch(userId)
		image.Image = cached
		return
	end
	task.spawn(function()
		local ok, content = pcall(function()
			return Players:GetUserThumbnailAsync(userId, HEADSHOT_TYPE, HEADSHOT_SIZE)
		end)
		if ok and type(content) == "string" then
			if thumbCache[userId] then
				touch(userId)
			else
				if #thumbOrder >= MAX_THUMBNAIL_CACHE then
					local evicted = table.remove(thumbOrder, 1)
					if evicted then
						thumbCache[evicted] = nil
					end
				end
				table.insert(thumbOrder, userId)
			end
			thumbCache[userId] = content
			if image.Parent then
				image.Image = content
			end
		end
	end)
end

-- Find the authored card and bind nodes. Missing → disabled.
local function buildGui()
	local playerGui = player:WaitForChild("PlayerGui") :: PlayerGui
	local found = playerGui:WaitForChild("RaceResults", 10) :: ScreenGui?
	local root = found and found:FindFirstChild("Root") :: Frame?
	local foundCard = root and root:FindFirstChild("Card", true) :: Frame?
	if not (found and root and foundCard) then
		warn("[RaceResults] StarterGui.RaceResults.Root.Card missing; presentation disabled")
		return
	end
	local podium = foundCard:FindFirstChild("Podium")
	local you = foundCard:FindFirstChild("YourResult")
	headerLabel = foundCard:FindFirstChild("Header", true) :: TextLabel?
	winnerLabel = foundCard:FindFirstChild("WinnerLabel", true) :: TextLabel?
	placeLabel = you and you:FindFirstChild("PlaceLabel", true) :: TextLabel?
	coinsLabel = you and you:FindFirstChild("CoinsLabel", true) :: TextLabel?
	standings = foundCard:FindFirstChild("Standings", true) :: ScrollingFrame?
	rowTemplate = standings and standings:FindFirstChild("RowTemplate") :: Frame?

	slots = {}
	if podium then
		for _, slotName in { "Slot1", "Slot2", "Slot3" } do
			local s = podium:FindFirstChild(slotName)
			if s and s:IsA("Frame") then
				table.insert(slots, s)
			end
		end
	end

	if not (headerLabel and winnerLabel and placeLabel and coinsLabel and standings and rowTemplate and #slots > 0) then
		warn("[RaceResults] authored card incomplete; presentation disabled")
		card = nil
		return
	end
	card = foundCard
	rowTemplate.Visible = false
	foundCard.Visible = false
	HudScale.attach(root, { min = 0.7, max = 1.0 })
end

local function ordinal(n: number): string
	local two = n % 100
	if two >= 11 and two <= 13 then
		return `{n}th`
	end
	local suffix = ({ "st", "nd", "rd" })[n % 10] or "th"
	return `{n}{suffix}`
end

-- Race time M:SS.t (e.g. 1:23.4).
local function formatTime(sec: number): string
	local m = math.floor(sec / 60)
	return string.format("%d:%04.1f", m, sec - m * 60)
end

-- A racer's headline stat: finish time if they finished, else lap count.
local function statText(entry: any): string
	if type(entry.raceTime) == "number" then
		return `⏱ {formatTime(entry.raceTime)}`
	end
	local laps = entry.lap or 0
	return `{laps} {if laps == 1 then "lap" else "laps"}`
end

local function localHasKart(): boolean
	local kartsFolder = workspace:FindFirstChild("Karts")
	if not kartsFolder then
		return false
	end
	for _, kart in kartsFolder:GetChildren() do
		if kart:IsA("Model") and kart:GetAttribute("OwnerUserId") == player.UserId then
			return true
		end
	end
	return false
end

local function fillPodium(ordered: { any })
	for rank, slot in slots do
		local entry = ordered[rank]
		if entry then
			slot.Visible = true
			local nameL = slot:FindFirstChild("PlayerName") :: TextLabel?
			local timeL = slot:FindFirstChild("Time") :: TextLabel?
			local avatar = slot:FindFirstChild("Avatar") :: ImageLabel?
			if nameL then
				nameL.Text = entry.name or ""
			end
			if timeL then
				timeL.Text = statText(entry)
			end
			if avatar then
				avatar.Image = ""
				loadHeadshot(tonumber(entry.userId) or 0, avatar)
			end
		else
			slot.Visible = false
		end
	end
end

local function clearStandings()
	local s = standings
	if not s then
		return
	end
	for _, child in s:GetChildren() do
		if child:IsA("GuiObject") and child ~= rowTemplate then
			child:Destroy()
		end
	end
end

local function addStandingRow(entry: any)
	local tpl = rowTemplate
	local s = standings
	if not tpl or not s then
		return
	end
	local row = tpl:Clone()
	row.Name = tostring(entry.name or "Row")
	row.LayoutOrder = tonumber(entry.position) or 99
	row.Visible = true
	local pos = row:FindFirstChild("Position") :: TextLabel?
	local nameL = row:FindFirstChild("Name") :: TextLabel?
	local timeL = row:FindFirstChild("Time") :: TextLabel?
	local icon = row:FindFirstChild("PlayerIcon") :: ImageLabel?
	if pos then
		pos.Text = `#{entry.position or "?"}`
	end
	if nameL then
		nameL.Text = entry.name or ""
	end
	if timeL then
		timeL.Text = statText(entry)
	end
	if icon then
		icon.Image = ""
		loadHeadshot(tonumber(entry.userId) or 0, icon)
	end
	-- Tint the local player's own row so they spot it.
	if entry.userId == player.UserId then
		row.BackgroundColor3 = Color3.fromRGB(46, 54, 74)
	end
	row.Parent = s
end

local function onRacerFinished(payload: any)
	if type(payload) ~= "table" then
		return
	end
	if payload.userId == player.UserId then
		local t = if type(payload.raceTime) == "number" then `  ⏱ {formatTime(payload.raceTime)}` else ""
		Notice.flash(`🏁 FINISHED {ordinal(payload.finishPosition or 0)}!{t}`, { color = GOLD, duration = 3 })
		SoundKit.play("Finish", SoundService, 0.7)
	elseif payload.finishPosition == 1 and type(payload.name) == "string" then
		Notice.flash(`🏁 {payload.name} finished first!`, { color = WHITE, duration = 2 })
	end
end

local function onScoreboard(results: any)
	if type(results) ~= "table" or not card then
		return
	end
	-- Results arrive position-sorted; keep a local ordered copy for the podium.
	local ordered: { any } = {}
	local mine: any = nil
	local winners: { any } = {}
	for _, entry in results do
		table.insert(ordered, entry)
		if entry.userId == player.UserId then
			mine = entry
		end
		if entry.won then
			table.insert(winners, entry)
		end
	end
	table.sort(ordered, function(a, b)
		return (tonumber(a.position) or 99) < (tonumber(b.position) or 99)
	end)

	-- Header.
	local header = headerLabel :: TextLabel
	if mine and mine.won then
		header.Text = "🏆 VICTORY!"
		header.TextColor3 = GOLD
	elseif mine then
		header.Text = "DEFEAT"
		header.TextColor3 = RED
	else
		header.Text = "RACE OVER"
		header.TextColor3 = WHITE
	end

	fillPodium(ordered)

	-- Your result + rewards.
	local placeL = placeLabel :: TextLabel
	local coinsL = coinsLabel :: TextLabel
	if mine then
		local laps = mine.lap or 0
		local timeStr = if type(mine.raceTime) == "number" then `  ·  ⏱ {formatTime(mine.raceTime)}` else ""
		placeL.Text = `You placed {ordinal(mine.position or 0)}  ·  {laps} {if laps == 1 then "lap" else "laps"}{timeStr}`
		local coins = tonumber(mine.coins) or 0
		local xp = tonumber(mine.xp) or 0
		local rewardText = if coins > 0 then `+{coins} ⚡ Volts` else "No payout — finish a lap next time!"
		if xp > 0 then
			rewardText ..= `   ·   +{xp} XP`
		end
		if mine.newLevel then
			rewardText ..= `   ·   ⭐ LEVEL {mine.newLevel}!`
			local bonus = tonumber(mine.levelVolts) or 0
			if bonus > 0 then
				rewardText ..= ` (+{bonus} ⚡)`
			end
		end
		coinsL.Text = rewardText
	else
		placeL.Text = "You spectated this round."
		coinsL.Text = ""
	end

	-- Winner line.
	local winnerL = winnerLabel :: TextLabel
	if #winners == 0 then
		winnerL.Text = ""
	elseif #winners == 1 then
		winnerL.Text = `Winner: {winners[1].name}`
	else
		local names = {}
		for _, w in winners do
			table.insert(names, w.name)
		end
		winnerL.Text = `Winning team: {table.concat(names, ", ")}`
	end

	-- Full standings.
	clearStandings()
	for _, entry in ordered do
		addStandingRow(entry)
	end

	card.Visible = true
end

local function onRoundPhase(payload: any)
	if type(payload) ~= "table" or not card then
		return
	end
	local phase = payload.phase
	if phase == Enums.Phase.Intermission or phase == Enums.Phase.Voting then
		card.Visible = false
	elseif phase == Enums.Phase.Racing then
		card.Visible = false
		task.delay(1, function()
			if not localHasKart() then
				Notice.flash("👀 Spectating this round — you'll race in the next one!", { color = DIM, duration = 4 })
			end
		end)
	end
end

local function onCountdown(count: any)
	if count == 0 then
		SoundKit.play("Go", SoundService, 0.8)
	end
end

local function onLapUpdated(payload: any)
	if type(payload) == "table" and payload.userId == player.UserId and (payload.lap or 0) > 0 then
		SoundKit.play("Lap", SoundService, 0.6)
	end
end

function RaceResultsController:Init()
	buildGui()
end

function RaceResultsController:Start()
	Network.OnClientEvent("RacerFinished"):Connect(onRacerFinished)
	Network.OnClientEvent("Scoreboard"):Connect(onScoreboard)
	Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
	Network.OnClientEvent("Countdown"):Connect(onCountdown)
	Network.OnClientEvent("LapUpdated"):Connect(onLapUpdated)
end

return RaceResultsController
