--@title: LeaderboardService
--[[@description:
	Drives the world leaderboard board (Workspace."Spawn Area".Leaderboards). One board cycles
	through stat tabs (Win Streaks / Time Played / Most Wins / Highest Level), each backed by an
	OrderedDataStore; present players' stats are pushed on join/leave/periodically, the global top N
	is fetched on a cadence and cached, and the display auto-rotates through the tabs (with a
	"Loading…" state until the first fetch lands). The Duels board renders the live 1v1 queue. All
	rendered server-side (replicates to every client). Every DataStore call is pcall-guarded.

	The stat board paints whichever art it finds: the imported UserSlot card list ("Slots") or the
	original Holder/Rows design ("Board").
]]

local Players = game:GetService("Players")
local DataStoreService = game:GetService("DataStoreService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local UserService = game:GetService("UserService")

local Config = require(ReplicatedStorage.Config.LeaderboardConfig)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local Network = require(ReplicatedStorage.Scripts.Network)
local RateLimit = require(ReplicatedStorage.Scripts.RateLimit)
local DisplayName = require(ReplicatedStorage.Scripts.DisplayName)
local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")

local LeaderboardService = {}

local SPECTATE_GUI = "Spectate Display"

local BG = Color3.fromRGB(13, 16, 28)
local PANEL = Color3.fromRGB(20, 26, 44)
local ROW = Color3.fromRGB(26, 32, 52)
local TOP_ROW = Color3.fromRGB(38, 44, 70)
local SUBTLE = Color3.fromRGB(150, 158, 185)
local WHITE = Color3.fromRGB(245, 247, 255)

-- "Board" = the original Holder/Rows design, "Slots" = the imported UserSlot card list. Only the
-- rows holder and the row template differ; the chrome around them is looked up the same way.
type StatRefs = {
	layout: "Board" | "Slots",
	rows: Instance, rowTemplate: Frame,
	header: TextLabel?, live: GuiObject?,
	loading: GuiObject?, empty: GuiObject?, tabs: { GuiObject? },
}

local stores: { [string]: OrderedDataStore } = {}
local nameCache: { [number]: { display: string, user: string } } = {}
local cachedRows: { [string]: { { userId: number, value: number } } } = {}
local statRefs: StatRefs? = nil
local duelsHolder: Frame? = nil
local matchesSurfaces: { MatchesRefs } = {}
local currentTab = 1
-- os.clock() the shown tab may rotate away at. A tap pushes it out to PIN_SECONDS so whoever pressed
-- gets to read the board instead of watching it slide on 6 seconds later.
local nextRotateAt = 0
local PIN_SECONDS = 14

local function accentOf(board): Color3
	local a = board.accent
	return if a then Color3.fromRGB(a[1], a[2], a[3]) else Color3.fromRGB(120, 90, 255)
end

-- An Icon element is authored as either art or an emoji, per tab, and the two are mid-migration —
-- so paint by what the element IS rather than by what the board has. Transparency likewise: an
-- ImageLabel ignores TextTransparency, which is what dimmed the inactive tabs.
local function paintIcon(icon: Instance?, board, transparency: number?)
	if icon and icon:IsA("ImageLabel") then
		if board.iconImage then
			icon.Image = board.iconImage
		end
		icon.ImageTransparency = transparency or 0
	elseif icon and icon:IsA("TextLabel") then
		icon.Text = board.icon
		icon.TextTransparency = transparency or 0
	end
end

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

-- The authored art draws every string twice: a "<name>[Shadow]" label with a "<name>[Text]" copy
-- stacked on it. Both need the same string or the shadow shows through as the old sample text.
local function setStacked(root: Instance, name: string, text: string)
	local label = root:FindFirstChild(name .. "[Shadow]", true) :: TextLabel?
	if not label then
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
		warn("[LeaderboardService] no Screen part for board " .. boardModelName)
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

-- BOARD (fills the authored Workspace SurfaceGui) ----------------------------

local function findStatSurface(): StatRefs?
	local lb = boardsFolder()
	local model = lb and lb:FindFirstChild(Config.StatBoardModel)
	-- Authored SurfaceGui lives on the DisplaySurface part (mounted off the Screen mesh).
	local sg = model and model:FindFirstChild("LeaderboardDisplay", true)
	if not sg then
		warn("[LeaderboardService] authored LeaderboardDisplay missing on the stat board")
		return nil
	end

	-- Slots art: a scrolling list of UserSlot cards. Header / Live / Loading / Empty / Tabs sit
	-- alongside it under the SurfaceGui, outside the list the rows are painted into.
	local list = sg:FindFirstChild("DisplayHolder")
	list = list and list:FindFirstChild("ScrollingFrame")
	local slot = list and list:FindFirstChild("UserSlot")
	local legacyHolder = sg:FindFirstChild("Holder")
	local tabsFrame = sg:FindFirstChild("Tabs") or (legacyHolder and legacyHolder:FindFirstChild("Tabs"))
	local tabs: { GuiObject? } = {}
	for i = 1, #Config.Boards do
		tabs[i] = tabsFrame and tabsFrame:FindFirstChild("Tab" .. i) :: GuiObject?
	end
	if list and slot and slot:IsA("Frame") then
		slot.Visible = false
		return {
			layout = "Slots",
			rows = list,
			rowTemplate = slot,
			header = sg:FindFirstChild("Header") :: TextLabel?,
			live = sg:FindFirstChild("Live") :: GuiObject?,
			loading = sg:FindFirstChild("Loading") :: GuiObject?,
			empty = sg:FindFirstChild("Empty") :: GuiObject?,
			tabs = tabs,
		}
	end

	local holder = legacyHolder
	local body = holder and holder:FindFirstChild("Body")
	if not (holder and body and tabsFrame) then
		warn("[LeaderboardService] authored LeaderboardDisplay missing on the stat board")
		return nil
	end
	return {
		layout = "Board",
		rows = body:FindFirstChild("Rows") :: Frame,
		rowTemplate = body:FindFirstChild("RowTemplate") :: Frame,
		header = holder:FindFirstChild("Header") :: TextLabel?,
		live = holder:FindFirstChild("Live") :: GuiObject?,
		loading = body:FindFirstChild("Loading") :: TextLabel?,
		empty = body:FindFirstChild("Empty") :: TextLabel?,
		tabs = tabs,
	}
end

-- Identity for the client's row hit-target (LeaderboardTabsController opens the profile card). Set
-- before the row is parented so it replicates WITH the row — a ChildAdded listener that has to poll
-- for a late attribute is a race the client loses on the first paint.
local function stampIdentity(row: Instance, userId: number, info: { display: string, user: string })
	row:SetAttribute("UserId", userId)
	row:SetAttribute("DisplayName", info.display)
	row:SetAttribute("Username", info.user)
end

-- Repaint the row already holding this rank rather than rebuilding it. The list used to be destroyed
-- and re-cloned wholesale on every tab switch and every fetch, which flashed the board, snapped the
-- scroll back to the top, and — because the client hangs a hit target on each row as it arrives —
-- pulled the press target out from under the cursor. Every painter below is idempotent, so a reused
-- row ends up identical to a fresh one. Returns whether it still needs parenting: a new row is
-- parented LAST, so its identity attributes replicate with it.
local function rowFor(refs: StatRefs, rank: number): (Frame, boolean)
	local existing = (refs.rows :: Instance):FindFirstChild("Row" .. rank)
	if existing and existing:IsA("Frame") and existing ~= refs.rowTemplate then
		return existing, false
	end
	local row = refs.rowTemplate:Clone()
	row.Name = "Row" .. rank
	return row, true
end

-- Drop rows past the end of a list that just got shorter.
local function pruneRows(refs: StatRefs, keep: number)
	for _, c in (refs.rows :: Instance):GetChildren() do
		if c:IsA("Frame") and c ~= refs.rowTemplate then
			local rank = tonumber(c.Name:match("^Row(%d+)$") or "")
			if not rank or rank > keep then
				c:Destroy()
			end
		end
	end
end

local function buildRow(refs: StatRefs, rank: number, userId: number, value: number, board, isTop: boolean)
	local info = infoFor(userId)
	local row, isNew = rowFor(refs, rank)
	row.LayoutOrder = rank
	row.Visible = true
	stampIdentity(row, userId, info)
	row.Size = UDim2.fromScale(1, if isTop then 0.2 else 0.145)
	row.BackgroundColor3 = if isTop then TOP_ROW else ROW
	local stroke = row:FindFirstChild("Stroke")
	if stroke and stroke:IsA("UIStroke") then
		stroke.Enabled = isTop
		stroke.Color = accentOf(board)
	end
	local rankL = row:FindFirstChild("Rank") :: TextLabel?
	if rankL then
		rankL.Text = "#" .. rank
		rankL.TextColor3 = if isTop then accentOf(board) else SUBTLE
	end
	local avatar = row:FindFirstChild("Avatar") :: ImageLabel?
	if avatar then
		avatar.Image = "rbxthumb://type=AvatarHeadShot&id=" .. userId .. "&w=150&h=150"
	end
	local nameL = row:FindFirstChild("PlayerName") :: TextLabel?
	if nameL then
		nameL.Text = info.display
	end
	local userL = row:FindFirstChild("Username") :: TextLabel?
	if userL then
		userL.Text = "@" .. info.user
	end
	local pill = row:FindFirstChild("Pill")
	if pill then
		(pill :: Frame).BackgroundColor3 = accentOf(board)
		paintIcon(pill:FindFirstChild("Icon"), board)
		local val = pill:FindFirstChild("Value") :: TextLabel?
		if val then
			val.Text = valueText(board, value)
		end
	end
	if isNew then
		row.Parent = refs.rows
	end
end

local RANK_TIERS = { "1st", "2nd", "3rd", "4th" }

-- The slot card, its accent line and its place text each ship one gradient per podium tier, named
-- for it. Leave this row's tier enabled and switch the rest off; past 4th they all wear 4th's.
local function applyRankTier(row: Instance, rank: number)
	local tier = RANK_TIERS[math.min(rank, #RANK_TIERS)]
	for _, d in row:GetDescendants() do
		if d:IsA("UIGradient") and table.find(RANK_TIERS, d.Name) then
			d.Enabled = d.Name == tier
		end
	end
end

local ORDINALS = { "st", "nd", "rd" }

local function ordinal(n: number): string
	local tens = n % 100
	local suffix = if tens >= 11 and tens <= 13 then "th" else ORDINALS[n % 10] or "th"
	return n .. suffix
end

-- The slot's value label and its badge both keep the art's names ("Wins", inside an ImageLabel called
-- "Streak") on every tab; `unit` is what the label actually reads.
local SLOT_VALUE = "Wins"

-- The badge is found through the value label it holds rather than by its own name: that name is the
-- stat the art happened to ship with, and the flame stayed on the badge through Time Played, Most
-- Wins and Highest Level alike.
local function slotBadge(row: Instance): Instance?
	local value = row:FindFirstChild(SLOT_VALUE .. "[Shadow]", true)
	return value and value.Parent
end

local function buildSlotRow(refs: StatRefs, rank: number, userId: number, value: number, board)
	local info = infoFor(userId)
	local row, isNew = rowFor(refs, rank)
	row.LayoutOrder = rank
	row.Visible = true
	stampIdentity(row, userId, info)
	applyRankTier(row, rank)
	setStacked(row, "Place", ordinal(rank))
	setStacked(row, "Displayname", DisplayName.clip(info.display))
	setStacked(row, "Username", DisplayName.clipUser(info.user))
	setStacked(row, SLOT_VALUE, valueText(board, value, true))
	paintIcon(slotBadge(row), board)
	if isNew then
		row.Parent = refs.rows :: any
	end
end

local function renderStatBoard(boardIndex: number, rows: { { userId: number, value: number } }?, loading: boolean)
	local refs = statRefs
	if not refs then
		return
	end
	local board = Config.Boards[boardIndex]

	if refs.header then
		refs.header.Text = if loading then "Loading…" else board.title
	end
	if refs.live then
		refs.live.Visible = not loading
	end
	if refs.loading then
		refs.loading.Visible = loading
	end
	if refs.empty then
		refs.empty.Visible = (not loading) and (not rows or #rows == 0)
	end
	-- Paint with the list hidden and reveal it once every row is final. One property instead of the
	-- ~50 the rows themselves change, so if replication splits the batch across frames the worst a
	-- client sees is a blank list for a frame — never half of the previous tab's names and gradients
	-- sitting next to half of the new one's.
	local holder = refs.rows :: any
	holder.Visible = false
	if not loading and rows then
		for rank, entry in rows do
			if refs.layout == "Slots" then
				buildSlotRow(refs, rank, entry.userId, entry.value, board)
			else
				buildRow(refs, rank, entry.userId, entry.value, board, rank == 1)
			end
		end
	end
	-- Slots art keeps its template inside the list it paints into, so pruning never touches it.
	pruneRows(refs, if loading or not rows then 0 else #rows)
	holder.Visible = (not loading) and rows ~= nil and #rows > 0

	for i, tab in refs.tabs do
		if tab then
			local active = i == boardIndex
			tab.BackgroundColor3 = if active then accentOf(Config.Boards[i]) else PANEL
			tab.BackgroundTransparency = if active then 0 else 0.2
			paintIcon(tab:FindFirstChild("Icon"), Config.Boards[i], if active then 0 else 0.25)
		end
	end
end

-- Repaint what is already shown (fresh rows landed). Kept apart from showTab so a fetch can refresh
-- the board without also resetting the dwell — a tab that repainted its way to a longer life would
-- make the rotation drift with the fetch cadence.
local function repaintCurrent()
	local board = Config.Boards[currentTab]
	local rows = cachedRows[board.stat]
	renderStatBoard(currentTab, rows, rows == nil)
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

type MatchSnap = { id: string, players: { number }, bots: number, phase: string? }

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
			if scene.Name == MatchScene.LOBBY_SCENE then
				continue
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
			table.insert(out, { id = scene.Name, players = players, bots = bots, phase = phaseById[scene.Name] })
		end
	end
	table.sort(out, function(a, b)
		return a.id < b.id
	end)
	return out
end

type MatchesRefs = {
	layout: "Board" | "Slots",
	rows: Frame,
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

-- The authored Spectate panel art: a DisplayHolder list whose single UserSlot is the row template.
-- No header, live count or empty state — the slot list is the whole design.
local function refsFromDisplayHolder(holder: Instance?): MatchesRefs?
	local slot = holder and holder:FindFirstChild("UserSlot")
	if not (holder and slot and slot:IsA("Frame")) then
		return nil
	end
	slot.Visible = false
	return { layout = "Slots", rows = holder :: Frame, rowTemplate = slot }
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

-- The client spectate-binder (MatchesBoardController) reads this attribute to know which match a
-- click landed on, so every painted row carries it whatever the layout.
local function newRow(refs: MatchesRefs, id: string, order: number): Frame
	local row = refs.rowTemplate:Clone()
	row.Name = "Row_" .. id
	row.LayoutOrder = order
	row.Visible = true
	row:SetAttribute("MatchId", id)
	return row
end

local function buildBoardRow(refs: MatchesRefs, m: MatchSnap, order: number)
	local row = newRow(refs, m.id, order)

	local idL = row:FindFirstChild("MatchId") :: TextLabel?
	if idL then
		idL.Text = m.id
	end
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
	row.Parent = refs.rows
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

local function buildSlotRow(refs: MatchesRefs, m: MatchSnap, order: number)
	local row = newRow(refs, m.id, order)
	setStacked(row, "Round", m.id)
	setStacked(row, "Players", slotPlayersText(m))

	-- The art has no phase pill, so the slot's divider carries the phase colour instead.
	local line = row:FindFirstChild("Line") :: GuiObject?
	if line then
		line.BackgroundColor3 = phaseColor(m.phase)
	end
	row.Parent = refs.rows
end

-- The authored art has no Empty state, and a panel with nothing painted on it reads as broken rather
-- than idle. Borrow a slot for the message; no MatchId, so a click falls through to the browse list.
local function buildEmptySlot(refs: MatchesRefs)
	local row = refs.rowTemplate:Clone()
	row.Name = "Row_Empty"
	row.Visible = true
	setStacked(row, "Round", "—")
	setStacked(row, "Players", "No matches running<br/>queue up to start one!")
	local btn = row:FindFirstChild("UseButton", true) :: GuiObject?
	if btn then
		btn.Visible = false
	end
	row.Parent = refs.rows
end

-- nil (not "") so the first paint always runs — clearing the edit-time sample rows.
local lastMatchesSig: string? = nil

local function paintMatches(refs: MatchesRefs, snapshot: { MatchSnap })
	-- Slots layout keeps its template inside the list it paints into, so never destroy it.
	for _, c in refs.rows:GetChildren() do
		if c:IsA("Frame") and c ~= refs.rowTemplate then
			c:Destroy()
		end
	end
	if refs.empty then
		refs.empty.Visible = #snapshot == 0
	end
	if refs.count then
		refs.count.Text = string.format("%d LIVE", #snapshot)
	end
	if refs.layout == "Slots" then
		if #snapshot == 0 then
			buildEmptySlot(refs)
		end
		for i, m in snapshot do
			buildSlotRow(refs, m, i)
		end
	else
		for i, m in snapshot do
			buildBoardRow(refs, m, i)
		end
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
		table.insert(parts, m.id .. "|" .. (m.phase or "") .. "|" .. table.concat(m.players, ",") .. "|" .. m.bots)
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

local function pushFor(player: Player)
	if not DataService:GetProfile(player) then
		return
	end
	for _, board in Config.Boards do
		local value = tonumber(DataService:Get(player, board.path or board.stat)) or 0
		local store = stores[board.store]
		if store then
			pcall(function()
				store:SetAsync(tostring(player.UserId), value)
			end)
		end
	end
end

local function fetchAll()
	for _, board in Config.Boards do
		local rows: { { userId: number, value: number } } = {}
		local store = stores[board.store]
		if store then
			local ok, pages = pcall(function()
				return store:GetSortedAsync(false, Config.TopN)
			end)
			if ok and pages then
				local min = board.min or 1
				for _, entry in pages:GetCurrentPage() do
					local uid = tonumber(entry.key)
					-- Dropped here rather than never pushed: the value has to keep being written even when
					-- it is worthless, or a streak that broke would rank on the number it broke from.
					if uid and entry.value >= min then
						table.insert(rows, { userId = uid, value = entry.value })
					end
				end
			end
		end
		cachedRows[board.stat] = rows
		local ids: { number } = {}
		for _, r in rows do
			table.insert(ids, r.userId)
		end
		cacheNames(ids)
	end
	-- The shown tab is holding whatever the last fetch gave it (or "Loading…" on the first pass), and
	-- with the rotation now deadline-driven nothing else repaints it until it changes.
	if statRefs then
		repaintCurrent()
	end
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

function LeaderboardService:Init()
	for _, board in Config.Boards do
		local ok, store = pcall(function()
			return DataStoreService:GetOrderedDataStore(board.store)
		end)
		stores[board.store] = if ok then store else nil
	end
	statRefs = findStatSurface()
	if statRefs then
		-- The place FILE ships whatever rows were saved into it last (blank cards off an older template),
		-- and rowFor would repaint one of those instead of cloning the authored slot. Wipe them before
		-- the first paint so every row on the board was built here.
		pruneRows(statRefs :: StatRefs, 0)
	end
	duelsHolder = ensureSurface(Config.DuelsBoardModel)
	matchesSurfaces = findMatchesSurfaces()
end

function LeaderboardService:Start()
	if not (statRefs or duelsHolder or #matchesSurfaces > 0) then
		return -- no boards in this place (e.g. a match server)
	end

	DataService.ProfileLoaded:Connect(pushFor)
	Players.PlayerRemoving:Connect(pushFor)
	for _, p in Players:GetPlayers() do
		if DataService:GetProfile(p) then
			task.spawn(pushFor, p)
		end
	end

	-- First paint: Loading until the first fetch lands.
	renderStatBoard(currentTab, nil, true)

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
			for _, p in Players:GetPlayers() do
				pushFor(p)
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
