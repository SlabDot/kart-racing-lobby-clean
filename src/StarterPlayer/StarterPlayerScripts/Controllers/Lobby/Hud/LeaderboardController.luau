--!strict
--@title: LeaderboardController
--[[@description:
	The in-server player list, on Tab: the authored StarterGui.Leaderboard, one row per player with
	their Level and win streak. Both ride player ATTRIBUTES (DataService PUBLIC_ATTRS), so the board
	needs no remote — the leaderstats folder is empty by design (it fed a topbar readout we don't want).

	This REPLACES the Roblox player list, which is switched off for the whole session here (it is the
	only owner of that flag now). Tab is shared with the match scoreboard: that board owns the key
	while racing or spectating, this one everywhere else EXCEPT training, where it stays shut. A row
	opens that player's PlayerInfoPanel beside the board; the header X closes the board. Client-only. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")
local UserInputService = game:GetService("UserInputService")

local Icon = require(ReplicatedStorage.Scripts.Utilities.ClientModuleUtils._Icon) -- TopbarPlus v3

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local UI = Import("UI")
local UIAnim = Import("UIAnim")
local UiSound = Import("UiSound")
local DisplayName = Import("Scripts/DisplayName")
local PlayerCard = Import("Scripts/PlayerCard")
local PlayerState = Import("PlayerState")
local InputMode = Import("InputMode")
local IconConfig = Import("Config/IconConfig")
local ScoreboardController = require(script.Parent.ScoreboardController)
local PlayerInfoPanel = require(script.Parent.PlayerInfoPanel)

local LeaderboardController = {}

-- Clearance past the screen edge, so the board starts fully outside it rather than peeking.
local SLIDE_PAD = 60
-- Entrance travel. Barely overshoots, unlike the default POP: a full-height panel pinned to the screen
-- edge that swings ~80px past home and back reads as slipping rather than landing.
local BOARD_IN = { 0.78, 4.6 }
-- Rows arrive top-down BEHIND the board instead of with it, so the list reads as filling rather than as
-- a finished picture sliding on. Capped, or the last row of a full server lands after the board settles.
local ROW_CASCADE = 0.028
local ROW_CASCADE_MAX = 10
local ROW_FADE = 0.16
-- Long enough for the entrance to be over, so measureTravel reads a board that has stopped moving.
local SETTLE_TIME = 0.6

-- The standings button, sized and scaled to match the settings gear so the two read as one topbar set —
-- and ordered to sit directly against it. Right-aligned icons run left to right, so the gear's 2 keeps
-- the screen corner and this takes the slot beside it; NetInfoController's ping readout moved out to 0.
local ICON_IMAGE = IconConfig.TROPHY -- trophy; the closest verified mark we have for standings
local ICON_SCALE = 0.7
local ICON_SIZE = 44
local ICON_ORDER = 1
local standingsIcon: any = nil

local board: ScreenGui?
local main: Frame?
local list: ScrollingFrame?
local template: Frame?
local endCap: Frame?
local layout: UIListLayout?
-- Where the artist parked the cap: the bottom of a FULL board, and the lowest it may ever sit.
local endHome: UDim2?
-- The two authored looks of a row: the plain Frame and its FrameHovered twin. Rows swap between these
-- fills rather than animating — a row is a full-width strip, and scaling one reads as the list lurching.
local restFill: Color3?
local hoverFill: Color3?

local rows: { [Player]: Frame } = {}
local selected: Frame? = nil
local watched: { [Player]: RBXScriptConnection } = {}
-- Bumped by every open and close, so a reopen inside the exit animation can't be switched off by the
-- previous close's delayed Enabled = false.
local gen = 0

local function isOpen(): boolean
	return board ~= nil and board.Enabled
end

local function statOf(p: Player, key: string): number
	return tonumber(p:GetAttribute(key)) or 0
end

local function byRank(a: Player, b: Player): boolean
	local la, lb = statOf(a, "Level"), statOf(b, "Level")
	if la ~= lb then
		return la > lb
	end
	local sa, sb = statOf(a, "WinStreak"), statOf(b, "WinStreak")
	if sa ~= sb then
		return sa > sb
	end
	return a.DisplayName < b.DisplayName
end

local function setLabel(row: Frame, name: string, text: string)
	local label = row:FindFirstChild(name)
	if label and label:IsA("TextLabel") then
		label.Text = text
	end
end

-- The device glyph, off the same DeviceType attribute + shared art the nameplates and the queue cards
-- use (PlayerCard.DEVICE_ICON) — one map, so a player never wears a pad on their head and a keyboard
-- on the board. The authored Image is a placeholder, so the slot stays HIDDEN until their client has
-- reported: a default glyph would state a device we do not know yet, and it would be wrong for the
-- two thirds of players who are not on it.
local function setDevice(row: Frame, p: Player)
	local slot = row:FindFirstChild("Platform")
	if not (slot and slot:IsA("ImageLabel")) then
		return
	end
	local device = p:GetAttribute("DeviceType")
	local art = if type(device) == "string" then PlayerCard.DEVICE_ICON[device] else nil
	slot.Visible = art ~= nil
	if art then
		slot.Image = art
	end
end

local function paint(row: Frame, lit: boolean)
	if restFill and hoverFill then
		row.BackgroundColor3 = if lit then hoverFill :: Color3 else restFill :: Color3
	end
end

-- The lit row is the one whose card is up, so hovering another may tint it but must not un-tint that.
local function selectRow(row: Frame?)
	if selected and selected ~= row then
		paint(selected :: Frame, false)
	end
	selected = row
	if row then
		paint(row, true)
	end
end

local function ensureRow(p: Player): Frame?
	local existing = rows[p]
	if existing then
		return existing
	end
	if not (template and list) then
		return nil
	end
	local row = (template :: Frame):Clone()
	row.Name = "Row_" .. p.UserId
	row.Visible = true
	DisplayName.fit(row:FindFirstChild("PlayerName"))
	paint(row, false)
	local hit = row:FindFirstChild("TextButton")
	if hit and hit:IsA("GuiButton") then
		hit.Active = true -- authored buttons ship Active = false, which silently swallows Activated
		hit.MouseEnter:Connect(function()
			paint(row, true)
		end)
		hit.MouseLeave:Connect(function()
			paint(row, row == selected)
		end)
		-- MouseLeave is not fired for a button that is hidden or covered while the cursor is on it (the
		-- board closing under a hover, a panel opening over it), which used to leave that one row lit
		-- for the rest of the session. GuiState is the engine's own hit test and does say so.
		hit:GetPropertyChangedSignal("GuiState"):Connect(function()
			local state = hit.GuiState
			if state == Enum.GuiState.Idle or state == Enum.GuiState.NonInteractable then
				paint(row, row == selected)
			end
		end)
		hit.Activated:Connect(function()
			UiSound.play(UiSound.OPEN, 0.45)
			PlayerInfoPanel.toggle(p)
			selectRow(if PlayerInfoPanel.viewing() == p then row else nil)
		end)
	end
	row.Parent = list
	rows[p] = row
	return row
end

local function repaint()
	if not list then
		return
	end
	local players = Players:GetPlayers()
	table.sort(players, byRank)
	local live: { [Player]: true } = {}
	for i, p in players do
		local row = ensureRow(p)
		if row then
			live[p] = true
			row.LayoutOrder = i
			setLabel(row, "PlayerName", p.DisplayName)
			setLabel(row, "Winstreak", tostring(statOf(p, "WinStreak")))
			setLabel(row, "Level", tostring(statOf(p, "Level")))
			setDevice(row, p)
		end
	end
	for p, row in rows do
		if not live[p] then
			if PlayerInfoPanel.viewing() == p then
				PlayerInfoPanel.hide() -- their card outlived them
			end
			row:Destroy()
			rows[p] = nil
		end
	end
end

-- The cap closes the list, so it belongs under the LAST row, not at the bottom of a board drawn for a
-- full server. Measured rather than derived from the row count so it also lands right mid-animation.
local function fitEnd()
	if not (endCap and list and main and layout and endHome) then
		return
	end
	local height = (main :: Frame).AbsoluteSize.Y
	if height <= 0 then
		return
	end
	local top = (list :: ScrollingFrame).AbsolutePosition.Y - (main :: Frame).AbsolutePosition.Y
	local filled = math.min((layout :: UIListLayout).AbsoluteContentSize.Y, (list :: ScrollingFrame).AbsoluteSize.Y)
	local centre = (top + filled + (endCap :: Frame).AbsoluteSize.Y / 2) / height
	local home = endHome :: UDim2
	;(endCap :: Frame).Position = UDim2.new(home.X.Scale, home.X.Offset, math.min(centre, home.Y.Scale), home.Y.Offset)
end

local function refresh()
	if isOpen() then
		repaint()
	end
end

-- Every row starts invisible and lights up a beat after the one above it. The board itself is slid
-- WITHOUT a fade for this (skipFade): the tree fade walks every descendant, so a fading board over
-- fading rows is two writers on one transparency and the rows land wherever the loser stopped.
-- Stamped with the open's generation, so a close mid-cascade abandons the pending rows to the board's
-- own exit fade instead of re-lighting them behind it.
local function cascadeRows(token: number)
	if UIAnim.isReduced() then
		return
	end
	local ordered: { Frame } = {}
	for _, row in rows do
		table.insert(ordered, row)
	end
	table.sort(ordered, function(a, b)
		return a.LayoutOrder < b.LayoutOrder
	end)
	for i, row in ordered do
		UIAnim.fadeTree(row, 1, 0)
		task.delay(ROW_CASCADE * math.min(i - 1, ROW_CASCADE_MAX), function()
			if token == gen and row.Parent then
				UIAnim.fadeTree(row, 0, ROW_FADE)
			end
		end)
	end
end

-- How far right the board has to travel to sit entirely off-screen. Measured from where it actually is
-- rather than from its width, so it still clears the edge if the design is moved in Studio.
--
-- CACHED, and only ever taken while the board is parked at home. Measured live it read the position the
-- board had already flown to: closing during the entrance asked for a slide from OFF-SCREEN to further
-- off-screen still, so a fast double-tap of Tab threw it several screens out. Nothing is laid out on the
-- frame the board is first enabled, so until one open has settled this falls back to a slice of the
-- viewport rather than a slide from nowhere.
local travel: Vector2? = nil

local function measureTravel()
	local frame = main
	if not frame or frame.AbsoluteSize.X <= 1 then
		return
	end
	travel = Vector2.new(workspace.CurrentCamera.ViewportSize.X - frame.AbsolutePosition.X + SLIDE_PAD, 0)
end

local function slideAway(): Vector2
	return travel or Vector2.new(workspace.CurrentCamera.ViewportSize.X * 0.4, 0)
end

function LeaderboardController.open()
	if not (board and main) or isOpen() then
		return
	end
	repaint() -- fill BEFORE it is on screen; a board that populates as it slides reads as a stutter
	for _, row in rows do
		paint(row, row == selected) -- the board opens with nothing lit but the card that is up
	end
	gen += 1
	local token = gen
	board.Enabled = true
	local frame = main :: Frame
	frame.Visible = true -- slideOut leaves it hidden; slideIn only moves, it never re-shows
	fitEnd()
	cascadeRows(token)
	UIAnim.slideIn(frame, slideAway(), { preset = BOARD_IN, skipFade = true })
	UiSound.play(UiSound.OPEN, 0.4)
	-- The only moment the geometry is worth reading: enabled, laid out, and back at rest. See travel.
	task.delay(SETTLE_TIME, function()
		if token == gen then
			measureTravel()
		end
	end)
end

function LeaderboardController.close()
	if not (board and main) or not isOpen() then
		return
	end
	gen += 1
	local token = gen
	PlayerInfoPanel.hide() -- the card belongs to the board; it never outlives it
	local frame = main :: Frame
	UIAnim.slideOut(frame, slideAway(), function()
		if board and token == gen then
			board.Enabled = false
		end
	end)
	UiSound.play(UiSound.CLOSE, 0.4)
end

function LeaderboardController.toggle()
	if isOpen() then
		LeaderboardController.close()
	else
		LeaderboardController.open()
	end
end

-- Level and WinStreak land after the join (the profile replicates), and change mid-session on a win.
-- DeviceType lands later still — the client has to boot far enough to report it — and changes again
-- whenever they swap input (DeviceController re-reports), which is what keeps a player who plugs in a
-- pad from wearing a keyboard for the rest of the session.
local function watch(p: Player)
	watched[p] = p.AttributeChanged:Connect(function(name: string)
		if name == "Level" or name == "WinStreak" or name == "DeviceType" then
			refresh()
		end
	end)
	refresh()
end

local function unwatch(p: Player)
	local conn = watched[p]
	if conn then
		conn:Disconnect()
		watched[p] = nil
	end
	refresh()
end

-- The cached board is only good while it is the one on screen. A ScreenGui re-copied on respawn leaves
-- this holding an orphan: every open() then enables a board nobody can see, and Tab reads as dead.
local function boardIsLive(): boolean
	local pg = Players.LocalPlayer and Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
	return board ~= nil and pg ~= nil and board:IsDescendantOf(pg)
end

local function resolve(wait: boolean): boolean
	local found = UI.get("Leaderboard") or (if wait then UI.wait("Leaderboard", 10) else nil)
	if not (found and found:IsA("ScreenGui")) then
		if wait then
			warn("[Leaderboard] StarterGui.Leaderboard missing; the player list is disabled")
		end
		return false
	end

	local frame = found:FindFirstChild("Main")
	local scroll = if frame then frame:FindFirstChild("ScrollingFrame") else nil
	local proto = if scroll then scroll:FindFirstChild("Frame") else nil
	if not (frame and frame:IsA("Frame") and scroll and scroll:IsA("ScrollingFrame") and proto and proto:IsA("Frame")) then
		warn("[Leaderboard] Main.ScrollingFrame.Frame missing; the player list is disabled")
		return false
	end

	board, main, list, template = found, frame, scroll, proto
	table.clear(rows) -- the old rows belong to the board we just dropped
	selected = nil
	found.Enabled = false

	-- EVERY authored Frame in the list is art (the prototype and its hovered twin), never an entry —
	-- rows are clones named Row_<userId>, and a UIListLayout skips a hidden child. Hidden as a set
	-- rather than one by one, so a template renamed or duplicated in Studio can't leave a ghost row
	-- sitting in the board.
	local art: { Frame } = {}
	for _, child in scroll:GetChildren() do
		if child:IsA("Frame") and not child.Name:match("^Row_") then
			child.Visible = false
			table.insert(art, child)
		end
	end

	-- The hovered look is the second authored row, not a colour picked here — and it is taken as "the
	-- authored frame that is not the prototype" rather than by name. The twin has shipped as both
	-- "FrameHovered" and a second "Frame", and while it was the latter the name lookup silently cost
	-- the board every hover it had.
	local named = scroll:FindFirstChild("FrameHovered")
	local lit: Frame? = if named and named:IsA("Frame") then named else nil
	if not lit then
		for _, frame in art do
			if frame ~= proto then
				lit = frame
				break
			end
		end
	end
	restFill, hoverFill = nil, nil
	if lit then
		restFill, hoverFill = proto.BackgroundColor3, (lit :: Frame).BackgroundColor3
	else
		warn("[Leaderboard] only one authored row under ScrollingFrame; rows won't light on hover")
	end

	local card = found:FindFirstChild("PlayerInfo")
	if card and card:IsA("Frame") then
		PlayerInfoPanel.bind(card, function()
			selectRow(nil)
		end)
	else
		warn("[Leaderboard] PlayerInfo missing; rows open nothing")
	end

	local cap = frame:FindFirstChild("End")
	local rowLayout = scroll:FindFirstChildOfClass("UIListLayout")
	endCap, layout, endHome = nil, nil, nil
	if cap and cap:IsA("Frame") and rowLayout then
		endCap, layout, endHome = cap, rowLayout, cap.Position
	end
	return true
end

-- Re-resolve on demand rather than only at boot, so a board lost to a respawn costs one stale press
-- instead of the rest of the session.
local function ensureBoard(): boolean
	if boardIsLive() then
		return true
	end
	return resolve(false)
end

-- "Nothing turns it back on" was not true: TopbarPlus re-enabled the core list whenever a dropdown icon
-- deselected (patched out in _Icon), and Tab then opened Roblox's list instead of ours. Re-asserted
-- rather than set once, so any future library that "restores" it loses the argument.
local function hideCoreList()
	pcall(function()
		StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.PlayerList, false)
	end)
end

function LeaderboardController:Init()
	-- Before the lookup below — the match scoreboard needs Tab to reach it too, so a missing authored
	-- board must not hand the key back to the core list.
	hideCoreList()
	resolve(true)
end

function LeaderboardController:Start()
	-- Tab is wired FIRST, and unconditionally: it is the only way into this board, and hanging it off a
	-- boot-time lookup meant one bad lookup cost the player their list for the whole session. The
	-- handler re-resolves (ensureBoard) before it opens anything.
	-- The device swap is the moment it went wrong in practice: play on a pad, put it down, press Tab on
	-- the keyboard and the core list was back.
	InputMode.changed(hideCoreList)

	UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
		if processed or input.KeyCode ~= Enum.KeyCode.Tab then
			return
		end
		hideCoreList()
		-- The match board holds Tab while racing/spectating; an exclusive context (garage, queue,
		-- results, profile) has already blanked the screen down to itself; and training is its own room
		-- with its own HUD. None of the three is somewhere this board may raise itself over.
		if ScoreboardController.ownsTab() or UI.exclusiveActive() or PlayerState.isTraining() then
			return
		end
		if not ensureBoard() then
			warn("[Leaderboard] no live board to open; the authored ScreenGui is gone from PlayerGui")
			return
		end
		LeaderboardController.toggle()
	end)

	-- THE STANDINGS BUTTON. Registered before the `board` bail-out below: touch and console have no Tab
	-- at all, so this is their only way to either board, and a missing authored player list must not
	-- also cost them the match scoreboard.
	--
	-- Deliberately NOT the same handler as Tab. Tab stands down when the match board owns it, because
	-- ScoreboardController binds the key itself as a HOLD. A button has nothing to hold, so here the
	-- match case is answered rather than declined: in a race or spectating it toggles the scoreboard,
	-- everywhere else the player list, and the player presses one thing to see "who is winning" wherever
	-- they are.
	local function toggleStandings()
		hideCoreList()
		if ScoreboardController.ownsTab() then
			ScoreboardController.toggle()
			return
		end
		-- Same three refusals as Tab, minus the one just handled.
		if UI.exclusiveActive() or PlayerState.isTraining() then
			return
		end
		if not ensureBoard() then
			warn("[Leaderboard] no live board to open; the authored ScreenGui is gone from PlayerGui")
			return
		end
		LeaderboardController.toggle()
	end

	-- Down whenever a press would be refused, so the button is never a control that does nothing. The
	-- match case is asked FIRST and separately: spectating raises an exclusive context that whitelists
	-- the scoreboard on purpose, so "an exclusive is up" is not a refusal there.
	local function syncStandingsIcon()
		if not standingsIcon then
			return
		end
		-- The showroom refuses OUTRIGHT, ahead of the scoreboard's claim: it is a room of its own with its
		-- own chrome, and the topbar is exempt from exclusive blanking (see UI's whitelist), so `showcase`
		-- alone never takes this icon down.
		-- ...and the MATCH refuses outright too, for a reason of layout rather than of function: the
		-- standings board now starts at the top of the screen in that corner, and this icon sat on it.
		-- What the button opens is what the board is already showing, live.
		local usable = not PlayerState.isShowroom()
			and not PlayerState.isMatch()
			and (ScoreboardController.ownsTab()
				or not (UI.exclusiveActive() or PlayerState.isTraining()))
		standingsIcon:setEnabled(usable)
	end

	standingsIcon = Icon.new()
	standingsIcon:setImage(ICON_IMAGE)
	standingsIcon:setImageScale(ICON_SCALE)
	standingsIcon:modifyTheme({
		{ "Widget", "MinimumWidth", ICON_SIZE },
		{ "Widget", "MinimumHeight", ICON_SIZE },
		{ "Widget", "DesiredWidth", ICON_SIZE },
	})
	standingsIcon:setCaption("Standings")
	standingsIcon:setCaptionHint(Enum.KeyCode.Tab)
	standingsIcon:align("Right")
	standingsIcon:setOrder(ICON_ORDER)
	standingsIcon:oneClick(true) -- momentary: each press is a toggle, with no selected state to keep in sync
	standingsIcon.selected:Connect(toggleStandings)
	UI.onChanged(syncStandingsIcon)
	PlayerState.observe(syncStandingsIcon)
	-- The garage opened from training moves NO zone (Training outranks Garage), so observe above never
	-- fires for it — this is the only signal that the showroom went up or came down.
	PlayerState.ShowroomChanged:Connect(syncStandingsIcon)
	syncStandingsIcon()

	if not board then
		return
	end

	if layout and main then
		(layout :: UIListLayout):GetPropertyChangedSignal("AbsoluteContentSize"):Connect(fitEnd)
		;(main :: Frame):GetPropertyChangedSignal("AbsoluteSize"):Connect(fitEnd)
	end

	local stats = (main :: Frame):FindFirstChild("Stats")
	local close = if stats then stats:FindFirstChild("Close") else nil
	local closeHit = if close then close:FindFirstChild("TextButton") else nil
	if close and close:IsA("GuiObject") and closeHit and closeHit:IsA("GuiButton") then
		UIAnim.bindButton(closeHit, { target = close })
		closeHit.Activated:Connect(LeaderboardController.close)
	else
		warn("[Leaderboard] Stats.Close.TextButton missing; the board can only be closed with Tab")
	end

	-- Walking into training closes it. The registry blanks a "manual" HUD once any context is up, so
	-- this is really about animating out rather than snapping — and about the board staying shut on the
	-- way back, since only Tab reopens it.
	PlayerState.observe(function()
		if PlayerState.isTraining() then
			LeaderboardController.close()
		end
	end)
	-- And so does the showroom, which is not a zone change (see the icon sync above).
	PlayerState.ShowroomChanged:Connect(function()
		if PlayerState.isShowroom() then
			LeaderboardController.close()
		end
	end)

	for _, p in Players:GetPlayers() do
		watch(p)
	end
	Players.PlayerAdded:Connect(watch)
	Players.PlayerRemoving:Connect(unwatch)
end

return LeaderboardController
