--@title: LeaderboardService
--[[@description:
	Drives the world leaderboard board (Workspace."Spawn Area".Leaderboards). One board cycles
	through stat tabs (Win Streaks / Time Played / Most Wins / Highest Level), each backed by an
	OrderedDataStore; present players' stats are pushed on join/leave/periodically, the global top N
	is fetched on a cadence and cached, and the display auto-rotates through the tabs (with a
	"Loading…" state until the first fetch lands). The Duels board renders the live 1v1 queue.
	Every DataStore call is pcall-guarded, every value is read before the first (yielding) write, and a
	stat that can only climb is written with UpdateAsync(max) so a rank can never be written DOWN.

	The STAT board's art now lives in StarterGui (a SurfaceGui adorned to the board part), so it is
	per-player and out of this service's reach: the data and the rotation stay here and go out over
	`LeaderboardState`, and LeaderboardTabsController paints each client's own copy. The Duels and
	Matches boards are still Workspace SurfaceGuis and are still painted here.
]]

local Players = game:GetService("Players")
local DataStoreService = game:GetService("DataStoreService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")
local UserService = game:GetService("UserService")

local Config = require(ReplicatedStorage.Config.LeaderboardConfig)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local Network = require(ReplicatedStorage.Scripts.Network)
local RateLimit = require(ReplicatedStorage.Scripts.RateLimit)
local Zones = require(ReplicatedStorage.Scripts.Zones)
local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")

local LeaderboardService = {}

local SPECTATE_GUI = "Spectate Display"

-- The overhead plate's global-rank tag: best board + place, stamped on the player so NameTagController
-- reads it like every other plate value. Nil on anyone the cached top N doesn't hold.
local BOARD_STAT_ATTR = "BoardStat"
local BOARD_PLACE_ATTR = "BoardPlace"

local BG = Color3.fromRGB(13, 16, 28)
local ROW = Color3.fromRGB(26, 32, 52)
local SUBTLE = Color3.fromRGB(150, 158, 185)
local WHITE = Color3.fromRGB(245, 247, 255)

-- What the clients are painting right now. Kept so a player who joins mid-rotation can be answered
-- with the live board instead of sitting on "Loading…" until the next tab change.
type StatState = {
	tab: number,
	loading: boolean,
	-- Bumped when a fetch replaces a stat's rows. The rotation re-sends the same hundred rows every
	-- six seconds while the fetch behind them only moves once a minute, so this is how the client
	-- knows the tab changed but its contents did not, and can skip the row pass entirely.
	rev: number,
	rows: { { userId: number, display: string, user: string, text: string } },
}

local stores: { [string]: OrderedDataStore } = {}
-- Read and write are the same store everywhere but Studio; see Init.
local writeStores: { [string]: OrderedDataStore } = {}
local nameCache: { [number]: { display: string, user: string } } = {}
local cachedRows: { [string]: { { userId: number, value: number } } } = {}
local rowsRev: { [string]: number } = {}
local revSeq = 0
local statBoard = false -- this place has the stat board model (a match server has none)
local statState: StatState? = nil
local duelsHolder: Frame? = nil
local matchesSurfaces: { MatchesRefs } = {}
local currentTab = 1
-- os.clock() the shown tab may rotate away at. A tap pushes it out to PIN_SECONDS so whoever pressed
-- gets to read the board instead of watching it slide on 6 seconds later.
local nextRotateAt = 0
local PIN_SECONDS = 30

local function comma(n: number): string
	local s = tostring(math.floor(n + 0.5))
	local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	return (out:gsub("^,", ""))
end

-- Coarse on purpose: two units, largest first. A board is read from across the lobby, where "3h 24m"
-- lands and "3h 24m 07s" is a smear.
local function durationText(seconds: number): string
	local s = math.max(0, math.floor(seconds))
	local days, hours, mins = s // 86400, (s % 86400) // 3600, (s % 3600) // 60
	if days > 0 then
		return string.format("%dd %dh", days, hours)
	elseif hours > 0 then
		return string.format("%dh %dm", hours, mins)
	elseif mins > 0 then
		return string.format("%dm", mins)
	end
	return string.format("%ds", s)
end

-- `withUnit` is the slot badge, which appends the board's unit; the pill shows the bare number.
local function valueText(board, value: number, withUnit: boolean?): string
	if board.format == "duration" then
		return durationText(value)
	end
	local unit = if withUnit then board.unit else nil
	return comma(value) .. (if unit and unit ~= "" then " " .. unit else "")
end

local function infoFor(userId: number): { display: string, user: string }
	local p = Players:GetPlayerByUserId(userId)
	if p then
		return { display = p.DisplayName, user = p.Name }
	end
	if nameCache[userId] then
		return nameCache[userId]
	end
	return { display = "User " .. userId, user = "user" .. userId }
end

-- Batch-resolve display + @usernames for absent users (present players read from the Player).
local function cacheNames(userIds: { number })
	local missing: { number } = {}
	for _, uid in userIds do
		if not nameCache[uid] and not Players:GetPlayerByUserId(uid) then
			table.insert(missing, uid)
		end
	end
	if #missing == 0 then
		return
	end
	local ok, infos = pcall(function()
		return UserService:GetUserInfosByUserIdsAsync(missing)
	end)
	if ok and infos then
		for _, info in infos do
			nameCache[info.Id] = { display = info.DisplayName, user = info.Username }
		end
	end
end

-- Older authored art draws every string twice: a "<name>[Shadow]" label with a "<name>[Text]" copy
-- stacked on it, and both need the same string or the shadow shows through as the old sample text.
-- The current Spectate slot uses a single label with a UIStroke instead, so a plain name resolves too.
local function setStacked(root: Instance, name: string, text: string)
	local label = (root:FindFirstChild(name .. "[Shadow]", true) or root:FindFirstChild(name, true)) :: TextLabel?
	if not (label and label:IsA("TextLabel")) then
		return
	end
	label.Text = text
	for _, d in label:GetDescendants() do
		if d:IsA("TextLabel") then
			d.Text = text
		end
	end
end

-- The staging import (Workspace.NewImportDenis) carries its own copy of every board, named the same.
-- Prefer the lobby's, or a recursive find picks whichever the traversal reaches first.
local function boardsFolder(): Instance?
	local lobby = workspace:FindFirstChild("Lobby")
	local scoped = lobby and lobby:FindFirstChild("Leaderboards", true)
	return scoped or workspace:FindFirstChild("Leaderboards", true)
end

local function clear(holder: Frame)
	for _, c in holder:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
end

local function label(parent: Instance, text: string, color: Color3, font: Enum.Font, xAlign: Enum.TextXAlignment): TextLabel
	local l = Instance.new("TextLabel")
	l.BackgroundTransparency = 1
	l.Text = text
	l.TextColor3 = color
	l.TextScaled = true
	l.Font = font
	l.TextXAlignment = xAlign
	l.Parent = parent
	return l
end

-- A SurfaceGui on a MeshPart maps to the MESH bounds (not the resized part), so it renders skewed/
-- offset off the visible screen. We mount the GUI on a flat primitive Part overlaying the Screen's
-- front face instead — created/refreshed here, reused if it already exists.
local function displaySurfaceOf(model: Instance): BasePart?
	local screen = model:FindFirstChild("Screen")
	if not (screen and screen:IsA("BasePart")) then
		return nil
	end
	local surf = model:FindFirstChild("DisplaySurface")
	if not (surf and surf:IsA("BasePart")) then
		local p = Instance.new("Part")
		p.Name = "DisplaySurface"
		p.Anchored = true
		p.CanCollide = false
		p.CanQuery = false
		p.Transparency = 1
		p.Parent = model
		surf = p
	end
	;(surf :: BasePart).Size = Vector3.new(screen.Size.X, screen.Size.Y, 0.2)
	;(surf :: BasePart).CFrame = screen.CFrame * CFrame.new(0, 0, -screen.Size.Z / 2)
	return surf :: BasePart
end

local function ensureSurface(boardModelName: string): Frame?
	local lb = boardsFolder()
	local model = lb and lb:FindFirstChild(boardModelName)
	local surf = model and displaySurfaceOf(model)
	if not surf then
		return nil
	end
	for _, existing in surf:GetChildren() do
		if existing:IsA("SurfaceGui") then
			existing:Destroy()
		end
	end

	local sg = Instance.new("SurfaceGui")
	sg.Name = "LeaderboardDisplay"
	sg.Face = Enum.NormalId.Front
	sg.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	sg.PixelsPerStud = 50
	sg.LightInfluence = 0
	sg.Brightness = 2
	sg.Parent = surf

	local holder = Instance.new("Frame")
	holder.Size = UDim2.fromScale(1, 1)
	holder.BackgroundColor3 = BG
	holder.BorderSizePixel = 0
	holder.Parent = sg
	return holder
end

-- STAT BOARD (broadcast; the art lives in each client's PlayerGui) -----------

-- One wire shape for every client. Names are resolved and the value is formatted HERE: the client
-- has no UserService batch and no reason to re-derive "3h 24m" from a board config it would then
-- have to keep in step with this file.
local function buildState(loading: boolean): StatState
	local board = Config.Boards[currentTab]
	local rows: { { userId: number, display: string, user: string, text: string } } = {}
	if not loading then
		for _, entry in cachedRows[board.stat] or {} do
			local info = infoFor(entry.userId)
			table.insert(rows, {
				userId = entry.userId,
				display = info.display,
				user = info.user,
				text = valueText(board, entry.value, true),
			})
		end
	end
	return {
		tab = currentTab,
		loading = loading,
		rev = if loading then 0 else rowsRev[board.stat] or 0,
		rows = rows,
	}
end

-- Lobby-side only. The board is a prop in the hub: a racer cannot see it, and on a busy server that
-- is most of the room taking a full top-N table every six seconds for a screen they are nowhere near.
-- Nobody misses an update by being away — the client asks (`LeaderboardStateRequest`) as it re-enters.
local function broadcast(loading: boolean)
	if not statBoard then
		return
	end
	local state = buildState(loading)
	statState = state
	for _, p in Players:GetPlayers() do
		local zone = p:GetAttribute(Zones.ATTR)
		-- nil = ZoneService hasn't stamped this player yet, which only happens on the way in — and the
		-- way in is the lobby.
		if zone == nil or Zones.isLobbySide(zone :: string) then
			Network:FireClient("LeaderboardState", p, state)
		end
	end
end

-- Repaint what is already shown (fresh rows landed). Kept apart from showTab so a fetch can refresh
-- the board without also resetting the dwell — a tab that repainted its way to a longer life would
-- make the rotation drift with the fetch cadence.
local function repaintCurrent()
	broadcast(cachedRows[Config.Boards[currentTab].stat] == nil)
end

local function showTab(index: number, pinned: boolean?)
	currentTab = index
	nextRotateAt = os.clock() + (if pinned then PIN_SECONDS else Config.DisplaySeconds)
	repaintCurrent()
end

-- DUELS (unchanged live board) ----------------------------------------------

local function renderDuelsBoard(snapshot: { [string]: any })
	if not duelsHolder then
		return
	end
	clear(duelsHolder)
	label(duelsHolder, "⚔️ LIVE DUELS", WHITE, Enum.Font.GothamBold, Enum.TextXAlignment.Center).Size = UDim2.fromScale(1, 0.08)

	local list = Instance.new("Frame")
	list.Position = UDim2.fromScale(0.04, 0.1)
	list.Size = UDim2.fromScale(0.92, 0.88)
	list.BackgroundTransparency = 1
	list.Parent = duelsHolder
	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0.015, 0)
	layout.Parent = list

	local active = 0
	for stationName, info in snapshot do
		if not stationName:match("^Queue 1v1 %d") then
			continue
		end
		local pads = info.pads or {}
		local a = (type(pads[1]) == "table" and pads[1][1]) or 0
		local b = (type(pads[2]) == "table" and pads[2][1]) or 0
		if a == 0 and b == 0 then
			continue
		end
		active += 1
		local row = Instance.new("Frame")
		row.Size = UDim2.fromScale(1, 0.09)
		row.BackgroundColor3 = ROW
		row.BorderSizePixel = 0
		row.Parent = list
		Instance.new("UICorner").Parent = row
		local text = ("%s  vs  %s"):format(
			if a ~= 0 then infoFor(a).display else "…",
			if b ~= 0 then infoFor(b).display else "…"
		)
		if info.countdown then
			text = text .. "  ▶"
		end
		local l = label(row, text, Color3.fromRGB(225, 225, 240), Enum.Font.GothamMedium, Enum.TextXAlignment.Center)
		l.Size = UDim2.fromScale(1, 1)
	end

	if active == 0 then
		local none = label(list, "No duels right now. Hop on a 1v1 pad!", SUBTLE, Enum.Font.Gotham, Enum.TextXAlignment.Center)
		none.Size = UDim2.fromScale(1, 0.1)
	end
end

-- MATCHES (live instanced races) --------------------------------------------

type MatchSnap = { id: string, players: { number }, bots: number, phase: string?, endsAt: number?, overtime: boolean }

-- One entry per live match scene (real M* matches + debug SIM* ones): id, the connected players'
-- user ids, the AI-racer count, and (for real matches) the current phase from MatchManager.
local function matchesSnapshot(): { MatchSnap }
	local phaseById: { [string]: string? } = {}
	local ok, mm = pcall(function()
		return Import("MatchManager")
	end)
	if ok and mm and mm.GetActiveSnapshot then
		local ok2, snap = pcall(function()
			return mm:GetActiveSnapshot()
		end)
		if ok2 and type(snap) == "table" then
			for _, e in snap do
				phaseById[e.id] = e.phase
			end
		end
	end

	local out: { MatchSnap } = {}
	local root = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	if root then
		for _, scene in root:GetChildren() do
			if not MatchScene.isMatchScene(scene.Name) then
				continue -- the Lobby and the training area are scenes, not matches
			end
			local kf = scene:FindFirstChild("Karts")
			local players: { number } = {}
			local bots = 0
			if kf then
				for _, k in kf:GetChildren() do
					if not k:IsA("Model") then
						continue
					end
					if k:GetAttribute("SimBot") then
						bots += 1
					else
						local oid = k:GetAttribute("OwnerUserId")
						if typeof(oid) == "number" then
							table.insert(players, oid :: number)
						end
					end
				end
			end
			-- A match everyone has left is not something to spectate. Its scene outlives the last kart
			-- by a phase or two, and the row it kept painting had nothing to put in Players but a dash.
			if #players == 0 and bots == 0 then
				continue
			end
			-- The scene carries the phase and the race deadline for anyone the match is streamed to
			-- (Match.setPhase stamps them), so a panel does not need MatchManager to say when a race ends.
			local endsAt = scene:GetAttribute("RaceEndsAt")
			table.insert(out, {
				id = scene.Name,
				players = players,
				bots = bots,
				phase = phaseById[scene.Name] or scene:GetAttribute("Phase"),
				endsAt = if typeof(endsAt) == "number" then endsAt :: number else nil,
				overtime = scene:GetAttribute("Overtime") == true,
			})
		end
	end
	table.sort(out, function(a, b)
		return a.id < b.id
	end)
	return out
end

type MatchesRefs = {
	layout: "Board" | "Slots",
	rows: GuiObject,
	rowTemplate: Frame,
	header: TextLabel?,
	count: TextLabel?,
	empty: GuiObject?,
}

-- Refs out of one authored matches Holder: a RowTemplate we clone per match + a Rows holder + an
-- Empty state (Header/Count live deeper, resolved recursively). Used by the Matches board and any
-- Spectate panel still carrying this design.
local function refsFromHolder(holder: Instance?): MatchesRefs?
	local body = holder and holder:FindFirstChild("Body")
	local rows = body and body:FindFirstChild("Rows")
	local rowTemplate = body and body:FindFirstChild("RowTemplate")
	if not (holder and rows and rowTemplate) then
		return nil
	end
	return {
		layout = "Board",
		rows = rows :: Frame,
		rowTemplate = rowTemplate :: Frame,
		header = holder:FindFirstChild("Header", true) :: TextLabel?,
		count = holder:FindFirstChild("Count", true) :: TextLabel?,
		empty = body:FindFirstChild("Empty") :: GuiObject?,
	}
end

-- The authored DisplayHolder is a plain Frame, so a sixth live match simply spilled off the bottom of
-- the panel with no way to reach it. Rows go into a scroller built once inside it instead; the
-- authored art keeps its own layout and its template slot. Named `Rows` because that is what the
-- client binder looks for.
local SCROLLER_NAME = "Rows"

local function scrollerFor(holder: Instance): ScrollingFrame
	local existing = holder:FindFirstChild(SCROLLER_NAME)
	if existing and existing:IsA("ScrollingFrame") then
		return existing
	end
	local sf = Instance.new("ScrollingFrame")
	sf.Name = SCROLLER_NAME
	sf.Size = UDim2.fromScale(1, 1)
	sf.BackgroundTransparency = 1
	sf.BorderSizePixel = 0
	sf.ClipsDescendants = true
	sf.ScrollingDirection = Enum.ScrollingDirection.Y
	sf.AutomaticCanvasSize = Enum.AutomaticSize.Y
	sf.CanvasSize = UDim2.new()
	sf.ScrollBarThickness = 6
	sf.ScrollBarImageTransparency = 0.35
	sf.Active = true -- a world SurfaceGui only scrolls a frame that takes input
	local layout = holder:FindFirstChildOfClass("UIListLayout")
	if layout then
		local copy = layout:Clone()
		copy.Parent = sf
	end
	sf.Parent = holder
	return sf
end

-- The authored Spectate panel art: a DisplayHolder list whose single UserSlot is the row template.
-- No header, live count or empty state — the slot list is the whole design.
local function refsFromDisplayHolder(holder: Instance?): MatchesRefs?
	local slot = holder and holder:FindFirstChild("UserSlot")
	if not (holder and slot and slot:IsA("Frame")) then
		return nil
	end
	slot.Visible = false
	return { layout = "Slots", rows = scrollerFor(holder), rowTemplate = slot }
end

-- Every AUTHORED SurfaceGui (designed in Studio, visible in edit) that renders the live-match list:
-- the Leaderboards "Matches" board plus the Spectate panels in the Spawn Area. One snapshot paints
-- all of them; a panel carrying both layouts prefers the authored DisplayHolder art.
local function findMatchesSurfaces(): { MatchesRefs }
	local list: { MatchesRefs } = {}

	local lb = boardsFolder()
	local model = lb and lb:FindFirstChild(Config.MatchesBoardModel)
	local boardSg = model and model:FindFirstChild("MatchesDisplay", true)
	local boardRefs = boardSg and refsFromHolder(boardSg:FindFirstChild("Holder"))
	if boardRefs then
		table.insert(list, boardRefs)
	end

	-- Found by the authored SurfaceGui's name rather than by folder, so a panel paints wherever it's
	-- parented (the Spawn Area pair and the import-staging copies alike).
	for _, d in workspace:GetDescendants() do
		if d:IsA("SurfaceGui") and d.Name == SPECTATE_GUI then
			local r = refsFromDisplayHolder(d:FindFirstChild("DisplayHolder"))
				or refsFromHolder(d:FindFirstChild("Holder"))
			if r then
				table.insert(list, r)
			end
		end
	end
	return list
end

-- Pill / accent-bar tint per round phase (matches the authored sample colors). Substring-matched so
-- it's robust to the exact Enums.Phase casing; nil phase (bot-only SIM matches) → neutral.
local function phaseColor(phase: string?): Color3
	local p = string.lower(phase or "")
	if p:find("rac") then
		return Color3.fromRGB(60, 200, 110)
	elseif p:find("count") then
		return Color3.fromRGB(250, 190, 60)
	elseif p:find("load") then
		return Color3.fromRGB(90, 160, 255)
	elseif p:find("post") then
		return Color3.fromRGB(180, 120, 255)
	elseif p:find("inter") then
		return Color3.fromRGB(110, 120, 150)
	end
	return Color3.fromRGB(90, 100, 130)
end

local ROW_PREFIX = "Row_"

-- The client spectate-binder (MatchesBoardController) reads this attribute to know which match a
-- click landed on, so every painted row carries it whatever the layout.
local function newRow(refs: MatchesRefs, id: string): Frame
	local row = refs.rowTemplate:Clone()
	row.Name = ROW_PREFIX .. id
	row.Visible = true
	row:SetAttribute("MatchId", id)
	row.Parent = refs.rows
	return row
end

-- What a row's clock says. A running race stamps its deadline on the row and the CLIENT ticks it
-- down from there (MatchesBoardController), so the panel counts in real time without the server
-- repainting a label every second; this is the text it starts from, and the whole text for a match
-- that has no clock to show.
local function phaseText(m: MatchSnap): string
	local p = string.lower(m.phase or "")
	if m.overtime then
		return "OT"
	elseif p:find("count") then
		return "GO!"
	elseif p:find("load") or p:find("vote") or p:find("select") then
		return "SOON"
	elseif p:find("post") or p:find("inter") then
		return "OVER"
	end
	return "LIVE"
end

local function clockText(endsAt: number): string
	local left = math.max(0, math.floor(endsAt - workspace:GetServerTimeNow() + 0.5))
	return string.format("%d:%02d", left // 60, left % 60)
end

-- The match id ("M30") is a server-side handle, not something a player can act on; what they want off
-- a panel is how much of the race is left.
local function timeText(m: MatchSnap): string
	return if m.endsAt then clockText(m.endsAt) else phaseText(m)
end

local function setClock(row: Frame, label: TextLabel?, m: MatchSnap)
	row:SetAttribute("RaceEndsAt", m.endsAt)
	if not label then
		return
	end
	label.Text = timeText(m)
	label.TextScaled = true -- "M3" fitted at a fixed size; "12:04" does not
end

local function fillBoardRow(row: Frame, m: MatchSnap)
	setClock(row, row:FindFirstChild("MatchId") :: TextLabel?, m)
	local names: { string } = {}
	for _, uid in m.players do
		table.insert(names, infoFor(uid).display)
	end
	local who = if #names > 0 then table.concat(names, ", ") else "—"
	if m.bots > 0 then
		who ..= string.format("  +%d 🤖", m.bots)
	end
	local infoL = row:FindFirstChild("Info") :: TextLabel?
	if infoL then
		infoL.Text = who
	end

	local color = phaseColor(m.phase)
	local pill = row:FindFirstChild("PhasePill") :: GuiObject?
	if pill then
		pill.BackgroundColor3 = color
		local lbl = pill:FindFirstChild("Label") :: TextLabel?
		if lbl then
			lbl.Text = m.phase or "Live"
		end
	end
	local bar = row:FindFirstChild("AccentBar") :: GuiObject?
	if bar then
		bar.BackgroundColor3 = color
	end
end

local SLOT_NAMES_PER_LINE = 2

local function slotPlayersText(m: MatchSnap): string
	local parts: { string } = {}
	for _, uid in m.players do
		table.insert(parts, "@" .. infoFor(uid).user)
	end
	if m.bots > 0 then
		table.insert(parts, "+" .. m.bots)
	end
	if #parts == 0 then
		return "—"
	end
	local lines: { string } = {}
	for i = 1, #parts, SLOT_NAMES_PER_LINE do
		local last = math.min(i + SLOT_NAMES_PER_LINE - 1, #parts)
		table.insert(lines, table.concat(parts, ",", i, last))
	end
	return table.concat(lines, ",<br/>")
end

local function fillSlotRow(row: Frame, m: MatchSnap)
	setClock(row, row:FindFirstChild("Round", true) :: TextLabel?, m)
	setStacked(row, "Players", slotPlayersText(m))

	-- The art has no phase pill, so the slot's divider carries the phase colour instead. The divider is
	-- a white frame under a UIGradient, so tinting BackgroundColor3 shows nothing -- the gradient is the
	-- colour, and it gets rebuilt rather than disabled so the divider keeps its shading.
	local line = row:FindFirstChild("Line") :: GuiObject?
	if line then
		local color = phaseColor(m.phase)
		local grad = line:FindFirstChildOfClass("UIGradient")
		if grad then
			grad.Color = ColorSequence.new(color, color:Lerp(Color3.new(0, 0, 0), 0.25))
		else
			line.BackgroundColor3 = color
		end
	end
end

-- The authored art has no Empty state, and a panel with nothing painted on it reads as broken rather
-- than idle. Borrow a slot for the message; no MatchId, so a click falls through to the browse list.
local EMPTY_ROW = ROW_PREFIX .. "Empty"

local function buildEmptySlot(refs: MatchesRefs)
	if refs.rows:FindFirstChild(EMPTY_ROW) then
		return
	end
	local row = refs.rowTemplate:Clone()
	row.Name = EMPTY_ROW
	row.Visible = true
	setStacked(row, "Round", "") -- a dash here reads as a match with no name, not as an idle panel
	setStacked(row, "Players", "No matches running<br/>queue up to start one!")
	local btn = row:FindFirstChild("UseButton", true) :: GuiObject?
	if btn then
		btn.Visible = false
	end
	row.Parent = refs.rows
end

-- nil (not "") so the first paint always runs — clearing the edit-time sample rows.
local lastMatchesSig: string? = nil

-- Rows are POOLED: a match that was already on the panel keeps its row (and with it the client's hit
-- target, its hover pose and any press in flight), and only the text inside it changes. The previous
-- pass destroyed and re-cloned every row on each repaint, which killed the buttons under the player's
-- cursor and made a panel someone was reading flicker.
local function paintMatches(refs: MatchesRefs, snapshot: { MatchSnap })
	local live: { [string]: boolean } = {}
	for i, m in snapshot do
		live[m.id] = true
		local existing = refs.rows:FindFirstChild(ROW_PREFIX .. m.id)
		local row = if existing and existing:IsA("Frame") then existing else newRow(refs, m.id)
		row.LayoutOrder = i
		if refs.layout == "Slots" then
			fillSlotRow(row, m)
		else
			fillBoardRow(row, m)
		end
	end
	-- Anything left: a match that ended, plus the authored sample rows on the first paint. The Slots
	-- template lives outside the scroller, so it is never in reach here.
	for _, c in refs.rows:GetChildren() do
		if c:IsA("Frame") and c ~= refs.rowTemplate and not live[string.sub(c.Name, #ROW_PREFIX + 1)] then
			if not (c.Name == EMPTY_ROW and #snapshot == 0) then
				c:Destroy()
			end
		end
	end
	if refs.empty then
		refs.empty.Visible = #snapshot == 0
	end
	if refs.count then
		refs.count.Text = string.format("%d LIVE", #snapshot)
	end
	if refs.layout == "Slots" and #snapshot == 0 then
		buildEmptySlot(refs)
	end
end

local function renderMatchesBoard(snapshot: { MatchSnap })
	if #matchesSurfaces == 0 then
		return
	end
	-- Only repaint when the data actually changed, so the live Spectate buttons aren't destroyed and
	-- rebuilt under the player's cursor every tick.
	local parts = {}
	for _, m in snapshot do
		table.insert(
			parts,
			string.format("%s|%s|%s|%d|%d", m.id, m.phase or "", table.concat(m.players, ","), m.bots, math.floor(m.endsAt or 0))
		)
	end
	local sig = table.concat(parts, ";")
	if sig == lastMatchesSig then
		return
	end
	lastMatchesSig = sig

	for _, refs in matchesSurfaces do
		paintMatches(refs, snapshot)
	end
end

-- DATA ----------------------------------------------------------------------

-- userId -> stat -> the number this server last got into the store. A profile saves far more often
-- than its ranked stats change, and an unchanged rewrite still spends write budget.
local lastWritten: { [number]: { [string]: number } } = {}

local function writeValue(board, key: string, value: number): boolean
	local store = writeStores[board.store]
	if not store then
		return false
	end
	return (pcall(function()
		if board.monotonic then
			-- nil cancels the update, so a value another server already beat costs no write.
			store:UpdateAsync(key, function(old)
				return if (tonumber(old) or -1) >= value then nil else value
			end)
		else
			store:SetAsync(key, value)
		end
	end))
end

-- Every value is read BEFORE the first write, because a write YIELDS. Read inside the write loop, the
-- profile could be released across that yield -- which is exactly what happens on the closing save --
-- and the boards not yet written read nil, fell to `or 0`, and overwrote a real rank with zero. That
-- emptied the Level board (last in the list, so hit every time) of everyone who had ever left.
-- Nothing here writes a value it did not actually read.
local function pushFor(player: Player)
	if not DataService:GetProfile(player) then
		return
	end
	local userId = player.UserId
	if userId <= 0 then
		return -- Studio's anonymous local player; a negative id is a bot's, never a rank
	end

	local values: { [string]: number } = {}
	for _, board in Config.Boards do
		local raw = tonumber(DataService:Get(player, board.path or board.stat))
		if raw then
			values[board.stat] = math.floor(raw) -- an OrderedDataStore rejects a fractional value
		end
	end

	local key = tostring(userId)
	local written = lastWritten[userId] or {}
	lastWritten[userId] = written
	for _, board in Config.Boards do
		local value = values[board.stat]
		if value and written[board.stat] ~= value and writeValue(board, key, value) then
			written[board.stat] = value
		end
	end
end

-- Their best standing across the boards: lowest place wins, and a tie goes to the earlier board.
local function bestPlacement(userId: number): (string?, number?)
	local bestStat: string?, bestPlace: number? = nil, nil
	for _, board in Config.Boards do
		for place, entry in cachedRows[board.stat] or {} do
			if entry.userId == userId then
				if not bestPlace or place < bestPlace then
					bestStat, bestPlace = board.stat, place
				end
				break
			end
		end
	end
	return bestStat, bestPlace
end

-- A placement pinned by an admin (/boardtag) so the plate and the chat tag can be looked at without
-- being top 100. Held here rather than written straight onto the attributes because the next fetch
-- re-stamps everyone off the real cache and would wipe it a minute later.
local previewed: { [number]: { stat: string, place: number } } = {}

local function stampPlacement(player: Player)
	local pin = previewed[player.UserId]
	if pin then
		player:SetAttribute(BOARD_STAT_ATTR, pin.stat)
		player:SetAttribute(BOARD_PLACE_ATTR, pin.place)
		return
	end
	local stat, place = bestPlacement(player.UserId)
	player:SetAttribute(BOARD_STAT_ATTR, stat)
	player:SetAttribute(BOARD_PLACE_ATTR, place)
end

-- stat = nil clears the pin and puts the player's real standing back.
function LeaderboardService.preview(player: Player, stat: string?, place: number?)
	previewed[player.UserId] = if stat then { stat = stat, place = place or 1 } else nil
	stampPlacement(player)
end

local function fetchAll()
	for _, board in Config.Boards do
		local store = stores[board.store]
		local ok, pages = false, nil
		if store then
			ok, pages = pcall(function()
				return store:GetSortedAsync(false, Config.TopN)
			end)
		end
		-- A failed read leaves the last good top N up. Assigned unconditionally, one throttled fetch
		-- blanked the board for a whole refresh cycle.
		if ok and pages then
			local rows: { { userId: number, value: number } } = {}
			local min = board.min or 1
			for _, entry in pages:GetCurrentPage() do
				local uid = tonumber(entry.key)
				-- Dropped here rather than never pushed: the value has to keep being written even when
				-- it is worthless, or a streak that broke would rank on the number it broke from.
				if uid and uid > 0 and entry.value >= min then
					table.insert(rows, { userId = uid, value = entry.value })
				end
			end
			cachedRows[board.stat] = rows
			revSeq += 1
			rowsRev[board.stat] = revSeq
			local ids: { number } = {}
			for _, r in rows do
				table.insert(ids, r.userId)
			end
			cacheNames(ids)
		end
	end
	for _, p in Players:GetPlayers() do
		stampPlacement(p)
	end
	-- The shown tab is holding whatever the last fetch gave it (or "Loading…" on the first pass), and
	-- with the rotation now deadline-driven nothing else repaints it until it changes.
	repaintCurrent()
end

local function duelsSnapshot(): { [string]: any }
	local ok, queue = pcall(function()
		return Import("LobbyQueueService")
	end)
	if ok and queue and queue.GetSnapshot then
		local ok2, snap = pcall(queue.GetSnapshot)
		if ok2 and type(snap) == "table" then
			return snap
		end
	end
	return {}
end

-- Every real account on the cached boards, best-first, deduped across tabs. BotIdentity draws bot
-- faces from here FIRST: ids that certainly exist and belong to people who actually play this game.
-- Reads the cache only -- no web call, safe from any thread; empty until the first fetch lands.
function LeaderboardService.topUserIds(limit: number?): { number }
	local out: { number } = {}
	local seen: { [number]: boolean } = {}
	for _, board in Config.Boards do
		for _, entry in cachedRows[board.stat] or {} do
			local id = entry.userId
			if typeof(id) == "number" and id > 0 and not seen[id] then
				seen[id] = true
				table.insert(out, id)
				if limit and #out >= limit then
					return out
				end
			end
		end
	end
	return out
end

function LeaderboardService:Init()
	-- Studio READS the live boards, so a playtest shows the board every player sees rather than the
	-- two or three test profiles a playtest has ever ranked. It WRITES to a copy: DataService already
	-- keeps Studio on its own profile store ("Test"), so those numbers belong to a fresh test profile
	-- and have no business on a real account -- the stray userId -1 that sat on the Level board came
	-- in exactly that way. Live is one store doing both.
	local suffix = if RunService:IsStudio() then "_studio" else ""
	local function open(name: string): OrderedDataStore?
		local ok, store = pcall(function()
			return DataStoreService:GetOrderedDataStore(name)
		end)
		return if ok then store else nil
	end
	for _, board in Config.Boards do
		stores[board.store] = open(board.store)
		writeStores[board.store] = if suffix == "" then stores[board.store] else open(board.store .. suffix)
	end
	-- The board MODEL is the only thing left to look for: the art moved to StarterGui, so its presence
	-- says nothing about whether this place has a board to feed.
	local lb = boardsFolder()
	statBoard = (lb and lb:FindFirstChild(Config.StatBoardModel)) ~= nil
	duelsHolder = ensureSurface(Config.DuelsBoardModel)
	matchesSurfaces = findMatchesSurfaces()
end

function LeaderboardService:Start()
	if not (statBoard or duelsHolder or #matchesSurfaces > 0) then
		return -- no boards in this place (e.g. a match server)
	end

	-- Mirrored on the profile's own save, not on PlayerRemoving: DataService loads first, so it ends
	-- the session before a PlayerRemoving listener here can run and pushFor finds no profile to read --
	-- which left a leaver's final numbers unranked until they next came back. OnSave fires before every
	-- save, autosave and closing alike, so what ranks is what persists.
	Players.PlayerAdded:Connect(stampPlacement) -- from cache; the next fetch re-stamps everyone
	for _, p in Players:GetPlayers() do
		stampPlacement(p)
	end

	DataService.ProfileLoaded:Connect(function(player: Player, profile)
		pushFor(player)
		profile.OnSave:Connect(function()
			pushFor(player)
		end)
	end)
	for _, p in Players:GetPlayers() do
		if DataService:GetProfile(p) then
			task.spawn(pushFor, p)
		end
	end

	-- First paint: Loading until the first fetch lands.
	broadcast(true)

	-- A client asks for the board when its GUI is ready (and again if it is rebuilt on respawn); a
	-- broadcast it missed by a second would otherwise leave it on "Loading…" until the next rotation.
	local helloLimit = RateLimit.New(2)
	Network.getRemoteEvent("LeaderboardStateRequest").OnServerEvent:Connect(function(player)
		if not (statBoard and helloLimit:CheckRate(player)) then
			return
		end
		Network:FireClient("LeaderboardState", player, statState or buildState(true))
	end)

	-- Fetch the global top N on a cadence into the cache.
	task.spawn(function()
		while true do
			fetchAll()
			task.wait(Config.RefreshSeconds)
		end
	end)

	-- Push present players' stats on a cadence.
	task.spawn(function()
		while true do
			task.wait(Config.PushSeconds)
			local present: { [number]: true } = {}
			for _, p in Players:GetPlayers() do
				present[p.UserId] = true
				pushFor(p)
			end
			for userId in lastWritten do
				if not present[userId] then
					lastWritten[userId] = nil
				end
			end
		end
	end)

	-- Auto-rotate the displayed tab from cache, unless a tap has pinned one.
	task.spawn(function()
		showTab(currentTab)
		while true do
			task.wait(0.25)
			if os.clock() >= nextRotateAt then
				showTab((currentTab % #Config.Boards) + 1)
			end
		end
	end)

	-- Tapping a tab on the board jumps straight to that stat (LeaderboardTabsController raycasts the
	-- press). The board is ONE shared world object, so this switches it for everyone in the server —
	-- hence the pin (nobody can strobe it) and the rate limit (nobody can spam it).
	local tapLimit = RateLimit.New(2)
	Network.getRemoteEvent("LeaderboardTabRequest").OnServerEvent:Connect(function(player, index)
		if not tapLimit:CheckRate(player) then
			return
		end
		if typeof(index) ~= "number" or index ~= index then
			return
		end
		index = math.floor(index)
		if index < 1 or index > #Config.Boards then
			return
		end
		if index == currentTab then
			nextRotateAt = os.clock() + PIN_SECONDS -- re-tapping the shown tab just holds it longer
			return
		end
		showTab(index, true)
	end)

	-- Duels board: cheap local read, refresh fast so it feels live.
	task.spawn(function()
		while true do
			renderDuelsBoard(duelsSnapshot())
			task.wait(2)
		end
	end)

	-- Matches board + Spectate panels: live instanced races (players + AI fill + phase), same fast cadence.
	if #matchesSurfaces > 0 then
		task.spawn(function()
			while true do
				renderMatchesBoard(matchesSnapshot())
				task.wait(2)
			end
		end)
	end
end

return LeaderboardService
