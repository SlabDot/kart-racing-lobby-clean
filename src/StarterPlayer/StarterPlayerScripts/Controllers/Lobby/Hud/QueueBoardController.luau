--!nonstrict
--@title: QueueBoardController
--[[@description: The lobby queue board. One card per queue station anyone is standing in — the authored
	LobbyUI.QueueBoard card, cloned per station into the board's own list layout. Pressing Join stands you
	on a free pad of that station; the VS between the teams counts a filling station down.
	Driven by the "QueueSnapshot" broadcast from LobbyQueueService; the station YOU are standing in is
	left out, because that one is already the QueueCard VsHudController raises.
	The board authors ONE CARD PER SHAPE -- `Card_1v1`, `Card_2v2`, `Card_2v2v2`, ... -- and a station
	takes the card matching its own. Anything with no card authored for it is grown out of the fallback
	instead, so a shape added to the world is never a station with nowhere to show.
	The authored geometry is the design: on a card drawn for the station's own shape nothing here writes
	a Size at all. The tile and team-box measurements below are for the FALLBACK card only, which is a
	1v1 grown into a shape nobody drew. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Controllers = script:FindFirstAncestor("Controllers")
local Shared = Controllers:WaitForChild("Shared")
local UI = require(Shared:WaitForChild("UI"))
local UIAnim = require(Shared:WaitForChild("UIAnim"))
local UiSound = require(Shared:WaitForChild("UiSound"))
local ShadowText = require(Shared:WaitForChild("ShadowText"))
local InputMode = require(Shared:WaitForChild("InputMode"))
local Network = require(ReplicatedStorage.Scripts.Network)
local PlayerThumb = require(ReplicatedStorage.Scripts.PlayerThumb)

local QueueBoardController = {}

local player = Players.LocalPlayer

local MAX_CARDS = 4 -- what the board's authored height holds

local COUNT_FROM = 3 -- seconds left when a filling station starts counting down out loud
local CUE_VOL = 0.3
local CUE_JOIN, CUE_JOIN_VOL, CUE_JOIN_PITCH = "Hop", 0.3, 1.15

local ENTER_SCALE = 0.82
local EXIT_SCALE = 0.85
local EXIT_TIME = 0.16
local TILE_PUNCH = 1.2
local COUNT_PUNCH = 1.25
local GLOW_MULT, GLOW_PERIOD = 1.035, 0.8

-- The authored row, as fractions of the CARD's width: the span the teams share (gaps included), the gap
-- itself, one VS between a pair, and the height of a team box.
-- Roblox's own touch jump button sits in the bottom-right corner, which is where the board stacks, so
-- on a phone the board starts above it. Measured off the live button where the PlayerModule has built
-- one; the numbers below are that module's own, for the frames before it exists.
-- Both branches of the PlayerModule's own updateSize: a short screen gets a 70 px button 90 px off the
-- bottom, anything taller a 120 px one 1.75 button heights up.
local JUMP_TOP, JUMP_TOP_SMALL = 120 * 1.75, 70 + 20
local JUMP_SIZE, JUMP_SIZE_SMALL = 120, 70
local JUMP_SMALL_VIEW = 500
-- Clearing the button OUTRIGHT put the board a third of the way up a phone. The bottom card comes back
-- down over the button's top half instead, which is its dead ring rather than the part a thumb lands on.
local JUMP_SINK = 0.5
local JUMP_GAP = 12

local ROW_SPAN = 0.92
local GAP = 0.02
local VS_W = 0.2387
local BOX_H = 0.2427

local board: Frame
local basePosition: UDim2 -- where the art parks the board; the mobile lift is measured off it
-- "2v2" -> the authored card for that shape. The key is the SHAPE, not the station: two pads run 1v1
-- and the art is about what the row looks like, not about which corner of the lobby it is in.
local templates: { [string]: Frame } = {}
local cardTemplate: Frame -- what a shape with no card of its own is grown out of
local sideTemplate: Frame
local separatorTemplate: TextLabel
local vsText = "VS"

-- Live cards, keyed by station name so a repaint reuses them (a rebuild every snapshot would restart
-- every avatar load and every animation on the board).
type Entry = {
	frame: Frame,
	sides: { Frame }, -- one team box per pad, in draw order
	seps: { TextLabel }, -- the VS between each pair; all of them carry the countdown
	drawn: { { number } }, -- roster last painted per side, so only a slot that FILLS pops
	spoken: number?, -- last second announced, so 3-2-1 chirps once per number rather than per snapshot
	sawIdle: boolean, -- this card has been seen NOT counting; until then its countdown is silent
	glow: (() -> ())?,
	-- Cloned from a card the art draws for this exact shape, so its tiles and team boxes are already
	-- the right size and nothing here may write over them.
	authored: boolean,
}
local cards: { [string]: Entry } = {}

-- How the tiles inside one team box stack. The art packs a 4-team into 2x2 rather than a strip, and a
-- box only wraps at the width code gives it, so the same shape has to be picked here.
local function tileGrid(teamSize: number): (number, number)
	local perRow = math.ceil(math.sqrt(teamSize))
	return perRow, math.ceil(teamSize / perRow)
end

-- One avatar footprint for the whole card, as a fraction of a team box's HEIGHT: tall enough to fill
-- the box, narrow enough that every box and separator still sits inside the row. Only ever applied to a
-- fallback card -- a shape the art draws is left at the size it was drawn.
-- Height is deliberately the unit. Every box is AutomaticSize.X, so its width is whatever its tiles add
-- up to — a tile measured against its own box's width is a feedback loop, and it resolved differently
-- on cards with identical authored numbers.
local function tileScale(sides: number, teamSize: number): number
	local perRow, rows = tileGrid(teamSize)
	local vs = VS_W * 2 / sides
	local box = (ROW_SPAN - (vs + GAP * 2) * (sides - 1)) / sides
	return math.min(1 / rows, box / (perRow * BOX_H))
end

local function jumpClearance(): number
	local view = workspace.CurrentCamera.ViewportSize
	local gui = player:FindFirstChild("PlayerGui")
	local touch = gui and gui:FindFirstChild("TouchGui")
	local frame = touch and touch:FindFirstChild("TouchControlFrame")
	local button = frame and frame:FindFirstChild("JumpButton")
	if button and button:IsA("GuiObject") and button.Visible and button.AbsoluteSize.Y > 0 then
		local top = math.max(0, view.Y - button.AbsolutePosition.Y)
		return math.max(0, top - button.AbsoluteSize.Y * JUMP_SINK) + JUMP_GAP
	end
	if not (InputMode.isTouch() or InputMode.isTouchDevice()) then
		return 0
	end
	local small = view.Y <= JUMP_SMALL_VIEW
	local top = if small then JUMP_TOP_SMALL else JUMP_TOP
	local size = if small then JUMP_SIZE_SMALL else JUMP_SIZE
	return top - size * JUMP_SINK + JUMP_GAP
end

local function place()
	if board then
		board.Position = basePosition - UDim2.fromOffset(0, jumpClearance())
	end
end

local function rowOf(card: Frame): Frame?
	local row = card:FindFirstChild("Frame")
	return (row and row:IsA("Frame")) and row or nil
end

-- The row's own children ARE the sides: a Frame is a team box, a TextLabel is a separator. Read that
-- way rather than by name so a cloned third side needs no name nobody would recognise.
local function readRow(card: Frame): ({ Frame }, { TextLabel })
	local sides: { Frame } = {}
	local seps: { TextLabel } = {}
	local row = rowOf(card)
	for _, c in (row and row:GetChildren() or {}) do
		if c:IsA("TextLabel") then
			table.insert(seps, c)
		elseif c:IsA("Frame") then
			table.insert(sides, c)
		end
	end
	local function byOrder(a: GuiObject, b: GuiObject)
		return a.LayoutOrder < b.LayoutOrder
	end
	table.sort(sides, byOrder)
	table.sort(seps, byOrder)
	return sides, seps
end

-- Grow/shrink a side to `n` avatars, cloned from the designer's own PlayerHolder.
local function tilesOf(holder: Frame, n: number): { Frame }
	local out: { Frame } = {}
	for _, c in holder:GetChildren() do
		if c:IsA("Frame") and c.Name == "PlayerHolder" then
			table.insert(out, c)
		end
	end
	if #out == 0 then
		return out
	end
	for i = #out, n + 1, -1 do
		out[i]:Destroy()
		out[i] = nil
	end
	for i = #out + 1, n do
		local tile = out[1]:Clone()
		tile.Parent = holder
		out[i] = tile
	end
	for i, tile in out do
		tile.LayoutOrder = i
	end
	return out
end

-- The tile is the QueueCard's PlayerHolder: an occupied slot wears the headshot, a free one falls back to
-- the authored Empty dots rather than vanishing. `scale` is nil on a card the art drew for this shape:
-- the designer already sized those tiles, and measuring them again only overrode the drawing.
local function fillTile(tile: Frame, uid: number?, scale: number?)
	local occupied = uid ~= nil and uid ~= 0
	if scale then
		tile.SizeConstraint = Enum.SizeConstraint.RelativeYY
		tile.Size = UDim2.fromScale(scale, scale)
	end
	tile.Visible = true

	local avatar = tile:FindFirstChild("Avatar")
	if avatar and avatar:IsA("ImageLabel") then
		avatar.Visible = occupied
		if occupied then
			PlayerThumb.set(avatar, uid :: number)
		end
	end
	for name, shown in { Shine = occupied, Empty = not occupied } do
		local part = tile:FindFirstChild(name)
		if part and part:IsA("GuiObject") then
			part.Visible = shown
			if name == "Empty" then
				UIAnim.dots(part, shown)
			end
		end
	end
end

-- Grow/shrink a card to `n` team boxes, then re-lay the row: N boxes and N-1 separators, sharing the
-- span the designer drew for two.
local function setSideCount(entry: Entry, n: number, teamSize: number)
	local row = rowOf(entry.frame)
	if not row then
		return
	end
	while #entry.sides > n do
		local last = table.remove(entry.sides)
		if last then
			last:Destroy()
		end
		table.remove(entry.drawn)
	end
	while #entry.sides < n do
		local side = sideTemplate:Clone()
		side.Parent = row
		table.insert(entry.sides, side)
		table.insert(entry.drawn, {})
	end

	local wanted = math.max(n - 1, 0)
	while #entry.seps > wanted do
		local last = table.remove(entry.seps)
		if last then
			last:Destroy()
		end
	end
	while #entry.seps < wanted do
		local sep = separatorTemplate:Clone()
		sep.Parent = row
		table.insert(entry.seps, sep)
	end

	-- A box's width is only ever its authored MINIMUM (AutomaticSize.X), and that minimum is also what
	-- makes the tiles inside it wrap. So it is written as exactly one row of them -- but only on a
	-- fallback card: where the art drew this shape it already drew the wrap it wanted.
	local perRow = tileGrid(teamSize)
	local box = perRow * tileScale(n, teamSize) * BOX_H
	for i, side in entry.sides do
		side.LayoutOrder = (i - 1) * 2
		if not entry.authored then
			side.Size = UDim2.fromScale(box, side.Size.Y.Scale)
		end
	end
	for i, sep in entry.seps do
		sep.LayoutOrder = (i - 1) * 2 + 1
		if not entry.authored then
			sep.Size = UDim2.fromScale(VS_W * 2 / n, sep.Size.Y.Scale)
		end
	end
end

-- The shape as the art names it: 2 teams of 2 is "2v2", 3 teams of 2 is "2v2v2". Derived rather than
-- read off the snapshot, which carries the numbers but not the word -- and the word is what the
-- authored cards are keyed by.
local function modeKey(teamCount: number, teamSize: number): string
	local parts = table.create(teamCount)
	for _ = 1, teamCount do
		table.insert(parts, tostring(teamSize))
	end
	return table.concat(parts, "v")
end

local function makeCard(stationName: string, mode: string): Entry
	local authored = templates[mode]
	local card = (authored or cardTemplate):Clone()
	card.Name = "Station_" .. stationName
	card.Visible = true
	-- Only where the art draws one. The caption is the whole reason a shape gets its own card, and a
	-- fallback card grown to some other shape would otherwise keep the wrong one.
	local caption = card:FindFirstChild("Mode")
	if caption and caption:IsA("TextLabel") then
		ShadowText.set(caption, mode .. " Race")
	end
	local join = card:FindFirstChild("Join")
	local button = join and join:FindFirstChildWhichIsA("GuiButton")
	if button then
		local joinArt = join:FindFirstChild("Background")
		UIAnim.bindButton(button, {
			target = join :: GuiObject,
			lift = 3,
			wobble = 3,
			lights = if joinArt and joinArt:IsA("GuiObject") then { joinArt } else nil,
			lightDim = 0.3,
		})
		button.Activated:Connect(function()
			UiSound.play(UiSound.OPEN, 0.45)
			Network:FireServer("QueueJoinRequest", stationName)
		end)
	end
	card.Parent = board
	-- Grows into the list rather than appearing in it. punch() sets the scale NOW and springs to 1, so
	-- there is no frame where the card sits full-size before the entrance starts.
	UIAnim.fadeTree(card, 1, 0)
	UIAnim.punch(card, ENTER_SCALE)
	UIAnim.fadeTree(card, 0)
	local sides, seps = readRow(card)
	local drawn: { { number } } = {}
	for _ in sides do
		table.insert(drawn, {})
	end
	return {
		frame = card,
		sides = sides,
		seps = seps,
		drawn = drawn,
		spoken = nil,
		sawIdle = false,
		authored = authored ~= nil,
	}
end

local function stopGlow(entry: Entry)
	if entry.glow then
		entry.glow()
		entry.glow = nil
	end
end

local function dropCard(entry: Entry)
	stopGlow(entry)
	local card = entry.frame
	-- Renamed and shoved to the end of the list while it leaves: the same station can be re-added on the
	-- very next snapshot, and two frames answering to one station name is a card that never gets painted.
	card.Name = card.Name .. "_out"
	card.LayoutOrder = 1000
	UIAnim.scaleTo(card, EXIT_SCALE)
	UIAnim.fadeTree(card, 1, EXIT_TIME, function()
		card:Destroy()
	end)
end

local function paintSide(entry: Entry, index: number, members: { number }, teamSize: number, size: number?, silent: boolean)
	local holder = entry.sides[index]
	if not holder then
		return
	end
	local before = entry.drawn[index] or {}
	local after: { number } = {}
	for i, tile in tilesOf(holder, teamSize) do
		local uid = members[i] or 0
		after[i] = uid
		-- Painted every time, not only on a change: a slot the diff calls "unchanged" can still be
		-- wearing the last occupant's avatar after the card was reused. The diff owns the pop, never
		-- the content.
		fillTile(tile, uid, size)
		if uid ~= 0 and uid ~= (before[i] or 0) and not silent then
			UIAnim.punch(tile, TILE_PUNCH)
			UiSound.play(CUE_JOIN, CUE_JOIN_VOL, CUE_JOIN_PITCH)
		end
	end
	entry.drawn[index] = after
end

local function paint(entry: Entry, info: any, silent: boolean): (boolean, number?)
	local card = entry.frame
	local teamSize = math.max(tonumber(info.teamSize) or 1, 1)
	local teamCount = math.max(tonumber(info.teamCount) or 1, 1)
	local size = if entry.authored then nil else tileScale(teamCount, teamSize)
	local pads = info.pads or {}

	setSideCount(entry, teamCount, teamSize)
	for i = 1, teamCount do
		paintSide(entry, i, pads[i] or {}, teamSize, size, silent)
	end

	local countdown = tonumber(info.countdown)
	local starting = countdown ~= nil and info.starting == true
	local counting = starting and (countdown :: number) <= COUNT_FROM and (countdown :: number) > 0
	local word = if counting then tostring(countdown) else vsText
	for _, versus in entry.seps do
		ShadowText.set(versus, word)
		if counting and entry.spoken ~= countdown then
			UIAnim.punch(versus, COUNT_PUNCH)
		end
	end

	local art = card:FindFirstChild("Background")
	if counting and not entry.glow and art and art:IsA("GuiObject") then
		entry.glow = UIAnim.pulse(art, GLOW_MULT, GLOW_PERIOD)
	elseif not counting then
		stopGlow(entry)
	end
	return counting, countdown
end

-- A station you can no longer walk into: every seat taken, or the party already on its way out. The
-- board is a JOIN surface -- a card whose Join button can only be refused is worse than no card, and a
-- full station is one countdown away from being a match anyway.
local function closed(info: any): boolean
	if info.launching == true then
		return true
	end
	local capacity = tonumber(info.capacity)
		or (math.max(tonumber(info.teamCount) or 1, 1) * math.max(tonumber(info.teamSize) or 1, 1))
	return (tonumber(info.count) or 0) >= capacity
end

local function myStation(snap: any): string?
	for name, info in snap do
		for _, members in (info.pads or {}) do
			if type(members) == "table" and table.find(members, player.UserId) then
				return name
			end
		end
	end
	return nil
end

local function onSnapshot(snap: any)
	if type(snap) ~= "table" then
		return
	end
	local mine = myStation(snap)
	place()

	local wanted: { { name: string, info: any } } = {}
	for name, info in snap do
		if name ~= mine and (tonumber(info.count) or 0) > 0 and not closed(info) then
			table.insert(wanted, { name = name, info = info })
		end
	end
	-- Fullest first: the station nearest to starting is the one worth walking to.
	table.sort(wanted, function(a, b)
		local ca, cb = tonumber(a.info.count) or 0, tonumber(b.info.count) or 0
		if ca ~= cb then
			return ca > cb
		end
		return a.name < b.name
	end)

	local used: { [string]: boolean } = {}
	for i = 1, math.min(#wanted, MAX_CARDS) do
		local item = wanted[i]
		local entry = cards[item.name]
		local fresh = entry == nil
		if not entry then
			entry = makeCard(item.name, modeKey(
				math.max(tonumber(item.info.teamCount) or 1, 1),
				math.max(tonumber(item.info.teamSize) or 1, 1)))
			cards[item.name] = entry
		end
		entry.frame.LayoutOrder = i
		used[item.name] = true

		local counting, countdown = paint(entry, item.info, fresh)
		-- One chirp per NUMBER, not per snapshot: the board repaints at the poll rate, and the same
		-- second arrives more than once. A card that has never been seen idle stays silent — the
		-- station you just stepped off is mid-countdown the instant it becomes a board card, and
		-- announcing it there is the 3-2-1 following you off the pad.
		if counting then
			if entry.sawIdle and entry.spoken ~= countdown then
				UiSound.play(UiSound.TICK, CUE_VOL, 0.8 + (COUNT_FROM - (countdown :: number)) * 0.15)
			end
			entry.spoken = countdown
		else
			entry.spoken = nil
			entry.sawIdle = true
		end
	end

	for name, entry in cards do
		if not used[name] then
			cards[name] = nil
			dropCard(entry)
		end
	end
end

function QueueBoardController:Init()
	player:WaitForChild("PlayerGui")
	-- Bounded: on a reserved match server the lobby HUD never arrives, and a bare WaitForChild here
	-- would stall the whole loader.
	local found = UI.wait("QueueBoard", 5)
	if not found then
		warn("[QueueBoardController] LobbyUI.QueueBoard is missing; queue board disabled")
		return
	end
	board = found :: Frame
	basePosition = board.Position

	-- One card per authored shape, plus the one everything else is grown out of. 1v1 is the fallback
	-- by name rather than by position: it is the smallest row, so growing it is only ever adding.
	local generic: Frame? = nil
	for _, c in board:GetChildren() do
		local mode = c:IsA("Frame") and string.match(c.Name, "^Card_(.+)$")
		if mode then
			templates[mode] = (c :: Frame):Clone()
		elseif c:IsA("Frame") and not generic then
			generic = c :: Frame
		end
	end
	if not next(templates) then
		-- An un-renamed board: whatever card is in it is THE card, exactly as this worked before the
		-- shapes were authored separately.
		if not generic then
			warn("[QueueBoardController] LobbyUI.QueueBoard has no Card_<shape> and no card; queue board disabled")
			board = nil :: any
			return
		end
		warn("[QueueBoardController] no Card_<shape> in the QueueBoard; every station gets the one card")
		templates["1v1"] = (generic :: Frame):Clone()
	end
	cardTemplate = templates["1v1"]
	if not cardTemplate then
		-- No 1v1 authored: take the first shape by name so the fallback is the same card every session
		-- rather than whatever GetChildren happened to hand back first.
		local keys = {}
		for mode in templates do
			table.insert(keys, mode)
		end
		table.sort(keys)
		cardTemplate = templates[keys[1]]
	end

	-- Down to one avatar per side on the FALLBACK only: paint clones back up to the station's team
	-- size, and the mock roster the designer left in would otherwise be the floor rather than the
	-- template. The per-shape cards are already drawn at their own size.
	local sides, seps = readRow(cardTemplate)
	for _, holder in sides do
		tilesOf(holder, 1)
	end
	if not (sides[1] and seps[1]) then
		warn("[QueueBoardController] the QueueBoard fallback card has no team box or no VS; queue board disabled")
		board = nil :: any
		return
	end
	vsText = seps[1].Text
	-- Cloned before a card ever paints: a 1v1 station DESTROYS the extra sides, and these are the only
	-- copies left to build a 1v1v1 card back up from.
	sideTemplate = sides[#sides]:Clone()
	separatorTemplate = seps[#seps]:Clone()

	-- Whatever the designer left in the board (the mock cards) is not state; the snapshot is.
	for _, c in board:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
end

function QueueBoardController:Start()
	if not board then
		return
	end
	-- The jump button arrives with the character, well after this runs, and goes away again on a device
	-- that stops being touched, so the lift is re-measured rather than decided once.
	InputMode.bind(place)
	workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(place)
	-- QueueSnapshot is created lazily by LobbyQueueService, which only runs on the hub; on a reserved
	-- match server it never appears. Bounded AND off the Start thread: the loader runs every Start in
	-- one chain, so waiting here for a remote that is never coming charged the whole boot 10 seconds on
	-- exactly the servers that can least afford it — the ones where a race is already waiting.
	task.spawn(function()
		local events = ReplicatedStorage:WaitForChild("Events", 10)
		local remote = events and events:WaitForChild("QueueSnapshot", 10)
		if not remote then
			return
		end
		(remote :: RemoteEvent).OnClientEvent:Connect(onSnapshot)
	end)
end

return QueueBoardController
