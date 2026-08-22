--@title: ScoreboardController
--[[@description: Hold Tab in a match (or while spectating one) for the authored scoreboard. Two
	boards under StarterGui.Match: Scoreboard (two teams — your side vs the enemy) and ScoreboardSolo
	(one centered column titled "SCOREBOARD", for solo / free-for-all). The controller picks which by
	the match's team count. Each row: headshot, display name, @username, Place / Laps, a Ping
	signal meter and a device badge — the first read live off the kart attributes the server stamps
	(LapTracker), the badge off the player's own DeviceType, so they work for racers and spectators
	alike. Owns Tab only while in a match/spectate; LeaderboardController's player list has the key
	everywhere else (and owns the core-list switch). Client-only. ]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local DisplayName = Import("Scripts/DisplayName")
local PlayerCard = Import("Scripts/PlayerCard")
local LapDisplay = Import("LapDisplay")
local PlayerState = Import("PlayerState")
local UI = Import("UI")

local ScoreboardController = {}

local player = Players.LocalPlayer

local ROWS_PER_TEAM = 5
local REFRESH = 0.3

type Entry = {
	userId: number,
	avatarId: number, -- whose avatar to draw; 0 = none (see DisplayName.avatarIdFor)
	name: string,
	user: string?,
	teamId: string?,
	place: number?,
	lap: number,
	lapGoal: number?,
	ping: number?,
	device: string?, -- "pc" | "mobile" | "console"; nil for a bot, and until their client reports
}

-- A bound scoreboard variant. enemyRows is nil on the solo board (it has no enemy column).
type Board = {
	gui: ScreenGui,
	localRows: { Frame },
	localTitle: Instance,
	enemyRows: { Frame }?,
}

local teamBoard: Board?
local soloBoard: Board?
local ready = false
local isOpen = false

local function headshot(userId: number): string
	return `rbxthumb://type=AvatarHeadShot&id={userId}&w=150&h=150`
end

-- Set a Title+Shadow pair (shadow sits behind and must carry the same text). `mainName` is the
-- foreground label — "Title" for stat/caption cells, "DisplayName" for the name block.
local function setText(frame: Instance, mainName: string, text: string)
	local main = frame:FindFirstChild(mainName)
	if main and main:IsA("TextLabel") then
		main.Text = text
	end
	local shadow = frame:FindFirstChild("Shadow")
	if shadow and shadow:IsA("TextLabel") then
		shadow.Text = text
	end
end

-- The boards are Frames inside the MatchUI container now, not ScreenGuis of their own. Scoped to that
-- container, NOT a name walk over the whole PlayerGui: the admin panel's Football tab also ships a
-- frame called "Scoreboard", it has no Main, and whichever one the walk reached first decided the
-- session. Measured on a live client — it found the admin one.
local CONTAINER = "MatchUI"

local function findGui(pg: Instance, name: string, wait: boolean): GuiObject?
	local deadline = os.clock() + (if wait then 10 else 0)
	repeat
		local host = pg:FindFirstChild(CONTAINER)
		local found = if host then host:FindFirstChild(name, true) else nil
		if found and found:IsA("GuiObject") then
			return found :: GuiObject
		end
		if not wait then
			return nil
		end
		task.wait(0.1)
	until os.clock() >= deadline
	return nil
end

local function ensureHeadshot(row: Frame): ImageLabel
	local inner = row.Base.PlayerHeadshot.Inner
	local img = inner:FindFirstChild("Headshot") :: ImageLabel?
	if not img then
		img = Instance.new("ImageLabel")
		img.Name = "Headshot"
		img.BackgroundTransparency = 1
		img.Size = UDim2.fromScale(1, 1)
		img.ScaleType = Enum.ScaleType.Crop
		img.ZIndex = 3
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(1, 0)
		corner.Parent = img
		img.Parent = inner
	end
	return img :: ImageLabel
end

-- The match the local player is in (racing) or, failing that, the one being spectated.
local function activeMatchId(): string?
	local mid = player:GetAttribute(MatchLayer.KART_ATTR)
	if typeof(mid) == "string" and mid ~= "" then
		return mid
	end
	local vid = MatchLayer.viewLayer(player)
	if vid ~= "" then
		return vid
	end
	return nil
end

-- Karts spawn on the grid only once Loading starts — i.e. after the map vote AND kart/ability
-- selection. Gating on their existence keeps Tab dead during Voting/Selection (nothing to show yet)
-- and works for spectators too, who never receive the per-match RoundPhase remote.
local function gridReady(matchId: string): boolean
	local kf = MatchScene.kartsFolder(matchId)
	if not kf then
		return false
	end
	for _, k in kf:GetChildren() do
		if k:IsA("Model") then
			return true
		end
	end
	return false
end

-- Ping = a 3-bar signal meter (authored Ping.Icon.Low/Mid/High, ascending). Light Low→Mid→High by
-- quality and tint the lit bars green/orange/red; unlit bars go dim. Thresholds are ms.
local PING_GOOD = Color3.fromRGB(85, 220, 120)
local PING_OK = Color3.fromRGB(240, 190, 70)
local PING_BAD = Color3.fromRGB(235, 90, 90)
local PING_OFF = Color3.fromRGB(58, 63, 78)
local PING_BARS = { "Low", "Mid", "High" }

local function pingLevel(ping: number?): (number, Color3)
	if not ping then
		return 0, PING_OFF
	elseif ping <= 100 then
		return 3, PING_GOOD
	elseif ping <= 200 then
		return 2, PING_OK
	end
	return 1, PING_BAD
end

-- Their DeviceType, or nil for anyone who cannot have one: a bot owns a negative id that resolves to
-- no Player at all, and a real player who has not booted far enough to report yet.
local function deviceOf(p: Player?): string?
	local device = if p then p:GetAttribute("DeviceType") else nil
	return if type(device) == "string" then device :: string else nil
end

-- The badge pinned to the headshot (PlayerHeadshot.Platform > Bg + Icon), off the same shared art the
-- nameplates and the lobby board use. Its authored Icon is a placeholder glyph, so the whole badge
-- stays DOWN until we know — which also means an AI racer never wears one, since nothing behind it
-- ever reports. The Bg plate is left exactly as authored; it was drawn for this badge.
local function setDevice(base: Instance, device: string?)
	local head = base:FindFirstChild("PlayerHeadshot")
	local badge = head and head:FindFirstChild("Platform")
	if not (badge and badge:IsA("GuiObject")) then
		return
	end
	local art = if device then PlayerCard.DEVICE_ICON[device] else nil
	badge.Visible = art ~= nil
	local icon = badge:FindFirstChild("Icon")
	if art and icon and icon:IsA("ImageLabel") then
		icon.Image = art
	end
end

local function setPing(cell: Instance, ping: number?)
	-- The bars sit straight in the cell on the re-authored boards; older art wraps them in an `Icon`.
	local icon = cell:FindFirstChild("Icon") or cell
	local lit, color = pingLevel(ping)
	for i, name in PING_BARS do
		local bar = icon:FindFirstChild(name)
		if bar and bar:IsA("Frame") then
			bar.BackgroundColor3 = if i <= lit then color else PING_OFF
		end
	end
end

local function matchEntries(matchId: string): { Entry }
	local out: { Entry } = {}
	local kf = MatchScene.kartsFolder(matchId)
	if not kf then
		return out
	end
	for _, k in kf:GetChildren() do
		if not k:IsA("Model") then
			continue
		end
		local oid = k:GetAttribute("OwnerUserId")
		local isBot = k:GetAttribute("SimBot") == true
		local uid = if typeof(oid) == "number" then oid :: number else 0
		local p = if uid > 0 then Players:GetPlayerByUserId(uid) else nil
		local ping = tonumber(k:GetAttribute("Ping"))
		if isBot then
			ping = 100 -- bots have no real connection; show a normal-looking signal
		elseif uid == player.UserId and not ping then
			ping = math.floor(player:GetNetworkPing() * 1000 + 0.5) -- our own, before the first server stamp
		end
		-- An AI racer shows its rolled name and @handle, exactly like a player row.
		local display, handle = DisplayName.forKart(k)
		table.insert(out, {
			userId = uid,
			avatarId = DisplayName.avatarIdFor(k),
			name = display or "Racer",
			user = handle,
			teamId = k:GetAttribute("TeamId"),
			place = tonumber(k:GetAttribute("Place")),
			lap = LapDisplay.count(k:GetAttribute("Lap")),
			lapGoal = tonumber(k:GetAttribute("LapGoal")),
			ping = ping,
			device = deviceOf(p),
		})
	end
	return out
end

local function byPlace(a: Entry, b: Entry): boolean
	local pa = a.place or math.huge
	local pb = b.place or math.huge
	if pa ~= pb then
		return pa < pb
	end
	return a.name < b.name
end

-- Exactly two teams → your team left, the rest right. Anything else (free-for-all, solo) → one list.
local function splitTeams(entries: { Entry }): ({ Entry }, { Entry }?)
	local ids: { string } = {}
	local seen: { [string]: boolean } = {}
	for _, e in entries do
		local t = e.teamId or "?"
		if not seen[t] then
			seen[t] = true
			table.insert(ids, t)
		end
	end
	if #ids ~= 2 then
		return entries, nil
	end
	table.sort(ids)
	local myKart = MatchScene.findByOwner(player.UserId)
	local myTeam = myKart and myKart:GetAttribute("TeamId")
	local leftId = if myTeam == ids[1] or myTeam == ids[2] then myTeam else ids[1]
	local left, right = {}, {}
	for _, e in entries do
		table.insert((if e.teamId == leftId then left else right), e)
	end
	return left, right
end

local function fillRow(row: Frame, e: Entry)
	row.Visible = true
	local base = row.Base
	-- avatarId, not userId: an AI racer's owner id is negative, but when its name came off a real
	-- account that account's avatar is what belongs in the circle. 0 = draw nothing.
	ensureHeadshot(row).Image = if e.avatarId > 0 then headshot(e.avatarId) else ""
	DisplayName.fit(base.Users.DisplayName)
	DisplayName.fit(base.Users.User)
	setText(base.Users.DisplayName, "DisplayName", DisplayName.text(e.name))
	;(base.Users.User :: TextLabel).Text = if e.user then DisplayName.user(e.user) else ""
	setText(base.Stats.Place, "Title", if e.place then "#" .. e.place else "—")
	setText(base.Stats.Laps, "Title", if e.lapGoal then `{e.lap}/{e.lapGoal}` else tostring(e.lap))
	setPing(base.Stats.Ping, e.ping)
	setDevice(base, e.device)
end

local function fillTeam(rows: { Frame }, list: { Entry })
	table.sort(list, byPlace)
	for i, row in rows do
		if list[i] then
			fillRow(row, list[i])
		else
			row.Visible = false
		end
	end
end

local function setBoardEnabled(board: Board?, on: boolean)
	if board then
		board.gui.Visible = on
	end
end

local function populate(matchId: string)
	local left, right = splitTeams(matchEntries(matchId))
	local teamed = right ~= nil
	local board = if teamed then teamBoard else (soloBoard or teamBoard)
	if not board then
		return
	end

	setText(board.localTitle, "Title", if teamed then "YOUR TEAM" else "SCOREBOARD")
	fillTeam(board.localRows, left)
	if teamed and right and board.enemyRows then
		fillTeam(board.enemyRows, right)
	end

	-- Show only the chosen board.
	setBoardEnabled(teamBoard, board == teamBoard)
	setBoardEnabled(soloBoard, board == soloBoard)
end

function ScoreboardController.show()
	if isOpen or not ready then
		return
	end
	local mid = activeMatchId()
	if not mid or not gridReady(mid) then
		return -- only after the grid spawns (past voting/selection); nothing to show before that
	end
	-- Refuse while a screen that blanks us is up. Asked as "would the winning exclusive context hide
	-- this node", NOT as "is any exclusive up": `spectate` whitelists both boards on purpose (watching a
	-- match is exactly when you want the standings), while `results` does not — so Tab over the win
	-- screen put the board on top of it and then fought the re-hide watcher for the rest of PostRace.
	local ref = teamBoard or soloBoard
	if ref and UI.blockedBy(ref.gui) then
		return
	end
	isOpen = true
	populate(mid)
end

-- No early-out on `isOpen`. That flag is our INTENT, and the boards can be on screen without it: the
-- exclusive restore hands back everything it blanked when the last context clears, so a board blanked
-- by `results` came back ON in the lobby with the controller believing it was shut — and Tab belongs to
-- the player list there, so nothing could ever close it again. Two boolean writes; make them
-- unconditionally and the state can't drift.
function ScoreboardController.hide()
	isOpen = false
	setBoardEnabled(teamBoard, false)
	setBoardEnabled(soloBoard, false)
end

-- Tab is HELD to read this board, which leaves touch and console with no way in at all — neither has a
-- key to hold. The topbar standings button drives this instead, and a button is a toggle: pressed once
-- to bring the board up, again to send it away. `isOpen` is intent rather than what is on screen (see
-- hide), so ask show/hide to reconcile rather than trusting it to be the whole story.
function ScoreboardController.toggle()
	if isOpen then
		ScoreboardController.hide()
	else
		ScoreboardController.show()
	end
end

-- Own Tab only while in a match/spectate; LeaderboardController has the key everywhere else and reads
-- this to stand down. Zone as well as the layer attribute: a MatchId that outlives the match (a
-- teardown that missed one attribute) would otherwise leave this board bound to Tab in the lobby, over
-- the player list. Lobby-side always wins.
function ScoreboardController.ownsTab(): boolean
	return ready and activeMatchId() ~= nil and not PlayerState.isLobby()
end

local function refreshContext()
	if not ScoreboardController.ownsTab() then
		ScoreboardController.hide()
	end
end

-- Never yields. A WaitForChild here is a trap: handed a frame that will never grow the child (the wrong
-- "Scoreboard"), it hangs this thread for the whole session with nothing in the log but an infinite-yield
-- warning, and the board is never cached. A board that isn't authored the way we expect is a warning
-- and a nil, not a stall.
-- The art authors as many rows as it feels like -- one on the team board, five identically named `LB1`s
-- on the solo one -- so the seats are normalised here instead of looked up by name. Named LB1..LB5
-- because the column's UIListLayout sorts by Name.
local function buildRows(content: Frame?): { Frame }?
	if not content then
		return nil
	end
	local authored: { Frame } = {}
	for _, c in content:GetChildren() do
		if c:IsA("Frame") and c:FindFirstChild("Base") then
			table.insert(authored, c)
		end
	end
	if #authored == 0 then
		return nil
	end
	local rows: { Frame } = {}
	for i = 1, ROWS_PER_TEAM do
		local row = authored[i] or authored[1]:Clone()
		row.Name = "LB" .. i
		row.Parent = content
		rows[i] = row
	end
	for i = ROWS_PER_TEAM + 1, #authored do
		authored[i]:Destroy()
	end
	return rows
end

local function cacheBoard(g: GuiObject): Board?
	local main = g:FindFirstChild("Main")
	local content = if main then main:FindFirstChild("ContentLocalTeam") else nil
	local header = if main then main:FindFirstChild("LocalTeamHeader") else nil
	local title = if header then header:FindFirstChild("Title") else nil
	local rows = buildRows(content :: Frame?)
	if not (main and rows and title) then
		warn(`[ScoreboardController] {g:GetFullName()} is not a board (Main/ContentLocalTeam rows/LocalTeamHeader.Title); ignored`)
		return nil
	end
	return {
		gui = g,
		localRows = rows,
		localTitle = title,
		enemyRows = buildRows(main:FindFirstChild("ContentEnemyTeam") :: Frame?),
	}
end

function ScoreboardController:Init() end

-- Bind off the loader's Start barrier: the authored boards may be absent (e.g. a reserved match
-- place), and findGui would otherwise stall the loader for its whole timeout waiting for them.
function ScoreboardController:Start()
	task.spawn(function()
		local pg = player:WaitForChild("PlayerGui")
		local teamGui = findGui(pg, "Scoreboard", true)
		if not teamGui then
			warn("[ScoreboardController] MatchUI.Scoreboard not found; scoreboard disabled")
			return
		end
		teamBoard = cacheBoard(teamGui)
		if not teamBoard then
			return -- cacheBoard has warned; a half-cached board would fail row by row instead
		end
		teamGui.Visible = false

		local soloGui = findGui(pg, "ScoreboardSolo", false)
		if soloGui then
			soloBoard = cacheBoard(soloGui)
			soloGui.Visible = false
		end
		ready = true

		-- Claim both boards, so the exclusive restore asks US whether they should come back rather than
		-- handing back everything it blanked. Answered at restore time, which is the only moment the
		-- answer is knowable: holding Tab as the race ends means we were legitimately up when `results`
		-- blanked us, and by the time that context clears we are in the lobby and want nothing.
		UI.own(teamGui, function()
			return isOpen
		end)
		if soloGui then
			UI.own(soloGui, function()
				return isOpen
			end)
		end

		player:GetAttributeChangedSignal(MatchLayer.KART_ATTR):Connect(refreshContext)
		player:GetAttributeChangedSignal(MatchLayer.VIEW_ATTR):Connect(refreshContext)
		PlayerState.Changed:Connect(refreshContext)
		refreshContext()

		UserInputService.InputBegan:Connect(function(input, gameProcessed)
			if not gameProcessed and input.KeyCode == Enum.KeyCode.Tab then
				ScoreboardController.show()
			end
		end)
		UserInputService.InputEnded:Connect(function(input)
			if input.KeyCode == Enum.KeyCode.Tab then
				ScoreboardController.hide()
			end
		end)

		local acc = 0
		RunService.Heartbeat:Connect(function(dt)
			if not isOpen then
				return
			end
			acc += dt
			if acc < REFRESH then
				return
			end
			acc = 0
			local mid = activeMatchId()
			if mid then
				populate(mid)
			else
				ScoreboardController.hide()
			end
		end)
	end)
end

return ScoreboardController
