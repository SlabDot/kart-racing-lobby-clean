--!strict
--@title: LeaderboardController
--[[@description:
	The in-server player list, on Tab: the authored StarterGui.Leaderboard, one row per player with
	their Level and win streak. Both ride player ATTRIBUTES (DataService PUBLIC_ATTRS), so the board
	needs no remote — the leaderstats folder is empty by design (it fed a topbar readout we don't want).

	This REPLACES the Roblox player list, which is switched off for the whole session here (it is the
	only owner of that flag now). Tab is shared with the match scoreboard: that board owns the key
	while racing or spectating, this one everywhere else EXCEPT training, where it stays shut. A row
	opens that player's profile card; the header X closes the board. Client-only. ]]

local Players = game:GetService("Players")
local StarterGui = game:GetService("StarterGui")
local UserInputService = game:GetService("UserInputService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local UI = Import("UI")
local UIAnim = Import("UIAnim")
local UiSound = Import("UiSound")
local DisplayName = Import("Scripts/DisplayName")
local PlayerState = Import("PlayerState")
local PlayerProfileController = Import("PlayerProfileController")
local ScoreboardController = require(script.Parent.ScoreboardController)

local LeaderboardController = {}

-- A full-width row swelling reads as the list lurching, so it barely moves — and no `lift`, since a
-- UIListLayout owns the Position of every row.
local ROW_HOVER = 1.03
-- Clearance past the screen edge, so the board starts fully outside it rather than peeking.
local SLIDE_PAD = 60

local board: ScreenGui?
local main: Frame?
local list: ScrollingFrame?
local template: Frame?
local endCap: Frame?
local layout: UIListLayout?
-- Where the artist parked the cap: the bottom of a FULL board, and the lowest it may ever sit.
local endHome: UDim2?

local rows: { [Player]: Frame } = {}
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
	local hit = row:FindFirstChild("TextButton")
	if hit and hit:IsA("GuiButton") then
		UIAnim.bindButton(hit, { hover = ROW_HOVER, target = row })
		hit.Activated:Connect(function()
			UiSound.play(UiSound.OPEN, 0.45)
			PlayerProfileController.openUserId(p.UserId, p.DisplayName, p.Name)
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
			setLabel(row, "PlayerName", DisplayName.clip(p.DisplayName))
			setLabel(row, "Winstreak", tostring(statOf(p, "WinStreak")))
			setLabel(row, "Level", tostring(statOf(p, "Level")))
		end
	end
	for p, row in rows do
		if not live[p] then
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

-- How far right the board has to travel to sit entirely off-screen. Measured from where it actually is
-- rather than from its width, so it still clears the edge if the design is moved in Studio. Nothing has
-- been laid out on the frame the board is first enabled, so AbsoluteSize of 0 falls back to a slice of
-- the viewport instead of a slide from nowhere.
local function offscreenRight(frame: Frame): Vector2
	local viewport = workspace.CurrentCamera.ViewportSize
	if frame.AbsoluteSize.X <= 1 then
		return Vector2.new(viewport.X * 0.4, 0)
	end
	return Vector2.new(viewport.X - frame.AbsolutePosition.X + SLIDE_PAD, 0)
end

function LeaderboardController.open()
	if not (board and main) or isOpen() then
		return
	end
	repaint() -- fill BEFORE it is on screen; a board that populates as it slides reads as a stutter
	gen += 1
	board.Enabled = true
	local frame = main :: Frame
	frame.Visible = true -- slideOut leaves it hidden; slideIn only moves, it never re-shows
	fitEnd()
	UIAnim.slideIn(frame, offscreenRight(frame))
	UiSound.play(UiSound.OPEN, 0.4)
end

function LeaderboardController.close()
	if not (board and main) or not isOpen() then
		return
	end
	gen += 1
	local token = gen
	local frame = main :: Frame
	UIAnim.slideOut(frame, offscreenRight(frame), function()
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
local function watch(p: Player)
	watched[p] = p.AttributeChanged:Connect(function(name: string)
		if name == "Level" or name == "WinStreak" then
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

function LeaderboardController:Init()
	-- The whole point of this board: the Roblox list is off for the session, and nothing turns it back
	-- on. Unconditional, and before the lookup below — the match scoreboard needs Tab to reach it too,
	-- so a missing authored board must not hand the key back to the core list.
	pcall(function()
		StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.PlayerList, false)
	end)

	local found = UI.wait("Leaderboard", 10)
	if not (found and found:IsA("ScreenGui")) then
		warn("[Leaderboard] StarterGui.Leaderboard missing; the player list is disabled")
		return
	end

	local frame = found:FindFirstChild("Main")
	local scroll = if frame then frame:FindFirstChild("ScrollingFrame") else nil
	local proto = if scroll then scroll:FindFirstChild("Frame") else nil
	if not (frame and frame:IsA("Frame") and scroll and scroll:IsA("ScrollingFrame") and proto and proto:IsA("Frame")) then
		warn("[Leaderboard] Main.ScrollingFrame.Frame missing; the player list is disabled")
		return
	end

	board, main, list, template = found, frame, scroll, proto
	found.Enabled = false
	proto.Visible = false -- the authored row is the prototype; a UIListLayout skips it while hidden

	local cap = frame:FindFirstChild("End")
	local rowLayout = scroll:FindFirstChildOfClass("UIListLayout")
	if cap and cap:IsA("Frame") and rowLayout then
		endCap, layout, endHome = cap, rowLayout, cap.Position
	end
end

function LeaderboardController:Start()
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

	for _, p in Players:GetPlayers() do
		watch(p)
	end
	Players.PlayerAdded:Connect(watch)
	Players.PlayerRemoving:Connect(unwatch)

	UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
		if processed or input.KeyCode ~= Enum.KeyCode.Tab then
			return
		end
		-- The match board holds Tab while racing/spectating; an exclusive context (garage, queue,
		-- results, profile) has already blanked the screen down to itself; and training is its own room
		-- with its own HUD. None of the three is somewhere this board may raise itself over.
		if ScoreboardController.ownsTab() or UI.exclusiveActive() or PlayerState.isTraining() then
			return
		end
		LeaderboardController.toggle()
	end)
end

return LeaderboardController
