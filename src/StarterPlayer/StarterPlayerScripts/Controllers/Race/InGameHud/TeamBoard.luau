--@title: InGameHud.TeamBoard
--[[@description:
	The Mini Leaderboard's `Team` board: one authored row per side, the members' faces in it, and the
	side's lap total. Painted by RaceInfo from the same standings the FFA board reads; a pure helper,
	no lifecycle.
]]

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local MatchScene = Import("Scripts/MatchScene")
local UIAnim = Import("UIAnim")
local LapDisplay = Import("LapDisplay")
local DisplayName = Import("Scripts/DisplayName")

local TeamBoard = {}

local GOLD = Color3.fromRGB(240, 200, 80)
local WHITE = Color3.fromRGB(255, 255, 255)
local DIM = Color3.fromRGB(150, 156, 168)
local MISSING = "x" -- the badge a seat wears once its racer is gone
local SWAP_SCALE = 1.07
local ROW_TILT = 2.5
local ROW_PRESET = { 0.68, 3.9 }

type Seat = {
	holder: Frame,
	avatar: ImageLabel?,
	badge: TextLabel?,
	stroke: UIStroke?,
	badgeBase: Color3,
	strokeBase: Color3,
}

type Row = {
	row: Frame,
	pictures: Frame,
	list: UIListLayout?,
	laps: TextLabel?,
	seats: { Seat },
	bar: Frame?, -- the plate behind the faces, resized to what is on it
	barRight: number, -- authored right edge, in row scale: the one edge that never moves
	barMargin: number, -- authored slack around the faces, kept whatever the bar shrinks to
	barMax: number,
	place: number?,
}

type Side = {
	id: string,
	laps: number,
	best: number, -- best member rank, the tiebreak the server scores a team win on
	members: { { userId: number, rank: number? } },
}

local rows: { Row } = {}
local boardList: UIListLayout? = nil
-- Every member ever seen on a side this race, in arrival order. A racer who leaves keeps their seat and
-- wears the X: a side quietly going from three faces to two reads as a UI fault, not as a player gone.
local roster: { [string]: { number } } = {}

-- Which board is up is NOT a player's choice — the shape of the match decides, and the server already
-- collapsed that question: every kart in an all-singleton match carries TeamId "FFA" (1v1, 1v1v1 and
-- free-for-all alike), anything with real sides carries "T1"/"T2"/… (Match.teamTagFor).
local function sideOf(entry: any): string?
	local id = entry.team
	if type(id) ~= "string" or id == "" or id == "FFA" then
		return nil
	end
	return id
end

local function remember(sideId: string, userId: number)
	local seen = roster[sideId]
	if not seen then
		seen = {}
		roster[sideId] = seen
	end
	if not table.find(seen, userId) then
		table.insert(seen, userId)
	end
end

-- Sides in standing order: lap total first, best position as the tiebreak — the same ordering the
-- server picks a team winner by (Match.rankTeams), so the board can't disagree with the result.
local function sides(order: { any }): { Side }
	local byId: { [string]: Side } = {}
	local list: { Side } = {}
	for rank, entry in order do
		local id = sideOf(entry)
		local userId = tonumber(entry.userId)
		if not (id and userId) then
			continue
		end
		remember(id, userId)
		local side = byId[id]
		if not side then
			side = { id = id, laps = 0, best = math.huge, members = {} }
			byId[id], list[#list + 1] = side, side
		end
		side.laps += LapDisplay.count(entry.lap)
		side.best = math.min(side.best, rank)
		table.insert(side.members, { userId = userId, rank = rank })
	end
	for id, seen in roster do
		local side = byId[id]
		if not side then
			continue
		end
		for _, userId in seen do
			local present = false
			for _, m in side.members do
				present = present or m.userId == userId
			end
			if not present then
				table.insert(side.members, { userId = userId })
			end
		end
	end
	table.sort(list, function(a, b)
		if a.laps ~= b.laps then
			return a.laps > b.laps
		end
		return a.best < b.best
	end)
	return list
end

-- Gone is said in COLOUR, never in transparency: the section entrance fades this subtree off a base it
-- captures once, so a hand-written transparency is either wiped by the next fade or baked in as the
-- authored value if it lands first.
local function paintSeat(seat: Seat, member: { userId: number, rank: number? }?, highlightId: number)
	seat.holder.Visible = member ~= nil
	if not member then
		return
	end
	local missing = member.rank == nil
	local avatar = seat.avatar
	if avatar then
		-- A headshot is square and the seat is not, so Fit rather than the art's Stretch.
		avatar.ScaleType = Enum.ScaleType.Fit
		local kart = MatchScene.findByOwner(member.userId)
		local avatarId = if kart then DisplayName.avatarIdFor(kart) else 0
		if avatarId <= 0 and member.userId > 0 then
			avatarId = member.userId -- their kart left with them; the account still has a face
		end
		avatar.Image = if avatarId > 0 then `rbxthumb://type=AvatarHeadShot&id={avatarId}&w=150&h=150` else ""
		avatar.ImageColor3 = if missing then DIM else WHITE
	end
	if seat.badge then
		seat.badge.Text = if missing then MISSING else tostring(member.rank)
		seat.badge.TextColor3 = if missing then DIM else seat.badgeBase
	end
	if seat.stroke then
		-- The only marker of which face is yours: this board has no "You" row to fall back on.
		seat.stroke.Color = if member.userId == highlightId then GOLD
			elseif missing then DIM
			else seat.strokeBase
	end
end

-- SIZE FOLLOWS THE FIELD. The art is drawn as a 5v5 — three rows of five, using less than half the
-- board's height — so a 2v2 read as three short bars with holes in them. Here the sides on show and the
-- faces in them set the size: a seat is as big as its share of the row's width, the row is as tall as
-- that seat needs, and both are capped by the board's own height split between the rows.
--
-- Only the ROW's height is written. Each seat is a square held by an aspect constraint (bind adds one
-- where the art has none), so the faces follow the row and the list re-packs them on its own — which is
-- also what makes hiding a seat in Studio look right without running the game.
local SEAT_HEIGHT = 0.9 -- of the row, the proportion the art was drawn at

local function fitRow(entry: Row, seats: number, shareHeight: number)
	local width = entry.pictures.AbsoluteSize.X -- fixed by the row's X scale, so no feedback with the height
	local pictureShare = entry.pictures.Size.Y.Scale
	if seats <= 0 or width <= 0 or pictureShare <= 0 or shareHeight <= 0 then
		return -- unrendered; the next repaint sizes it
	end
	local padding = if entry.list then entry.list.Padding else UDim.new()
	local gap = padding.Scale * width + padding.Offset
	local laps = if entry.laps then entry.laps.Size.X.Scale * width + entry.laps.Size.X.Offset else 0
	local side = math.max((width - laps - gap * (seats + 1)) / seats, 0)
	local height = math.min(side / (SEAT_HEIGHT * pictureShare), shareHeight)
	local board = entry.row.Parent :: GuiObject
	entry.row.Size = UDim2.new(entry.row.Size.X.Scale, entry.row.Size.X.Offset, height / board.AbsoluteSize.Y, 0)
	for _, seat in entry.seats do
		seat.holder.Size = UDim2.fromScale(1, SEAT_HEIGHT) -- the constraint squares it off the row
	end

	-- The bar behind them is the last thing to follow. Once the height cap bites, the seats no longer
	-- fill the row and a full-width bar leaves a long empty tail, so it is sized to what is actually on
	-- it — the authored margins kept, its RIGHT edge pinned where the art put it.
	local bar = entry.bar
	if not bar then
		return
	end
	local content = laps + gap * (seats + 1) + height * SEAT_HEIGHT * pictureShare * seats
	local rowWidth = entry.row.AbsoluteSize.X
	local wide = math.min(content / rowWidth + entry.barMargin, entry.barMax)
	bar.Size = UDim2.new(wide, 0, bar.Size.Y.Scale, bar.Size.Y.Offset)
	bar.Position = UDim2.new(entry.barRight - wide * (1 - bar.AnchorPoint.X), 0, bar.Position.Y.Scale, bar.Position.Y.Offset)
end

local function paintRow(entry: Row, side: Side?, place: number, highlightId: number, shareHeight: number)
	local row = entry.row
	if not side then
		row.Visible = false
		entry.place = nil
		return
	end
	local appearing = not row.Visible
	row.Visible = true
	row.LayoutOrder = place
	if entry.laps then
		entry.laps.Text = tostring(side.laps)
	end
	table.sort(side.members, function(a, b)
		return (a.rank or math.huge) < (b.rank or math.huge)
	end)
	fitRow(entry, math.min(#side.members, #entry.seats), shareHeight)
	for i, seat in entry.seats do
		paintSeat(seat, side.members[i], highlightId)
	end
	if not appearing and entry.place and entry.place ~= place then
		local climbed = place < entry.place
		UIAnim.punch(row, if climbed then SWAP_SCALE else 1 / SWAP_SCALE, ROW_PRESET)
		UIAnim.reseat(row, "Rotation")
		row.Rotation = if climbed then -ROW_TILT else ROW_TILT
		UIAnim.springTo(row, { Rotation = 0 }, ROW_PRESET)
	end
	entry.place = place
end

-- The bar's authored geometry, stamped on the instance the first time it is read: a re-bind happens
-- after a render has already resized it, and re-measuring then would take the shrunken bar for the art.
local function barBase(bar: Frame?, key: string, measured: number): number
	if not bar then
		return 0
	end
	local stored = bar:GetAttribute(key)
	if type(stored) == "number" then
		return stored
	end
	bar:SetAttribute(key, measured)
	return measured
end

--- The rows are clones of one another, name included, so they are taken in child order and their
--- standing is written back as LayoutOrder. Same for the seats inside a row.
function TeamBoard.bind(root: Instance?)
	table.clear(rows)
	boardList = if root then root:FindFirstChildOfClass("UIListLayout") else nil
	if not root then
		return
	end
	for _, row in root:GetChildren() do
		local pictures = row:FindFirstChild("PlayerPictures")
		if not (row:IsA("Frame") and pictures) then
			continue
		end
		local seats: { Seat } = {}
		for _, holder in pictures:GetChildren() do
			if holder:IsA("Frame") and holder.Name == "PlayerHolder" then
				holder.LayoutOrder = #seats + 1 -- authored 0 across the board; Laps sits at -99 and stays first
				local square = holder:FindFirstChildOfClass("UIAspectRatioConstraint")
				if not square then
					square = Instance.new("UIAspectRatioConstraint")
					square.Parent = holder
				end
				square.AspectRatio = 1
				square.DominantAxis = Enum.DominantAxis.Height -- fitRow writes the height; the width follows
				square.AspectType = Enum.AspectType.FitWithinMaxSize
				local strokes = holder:FindFirstChild("Strokes")
				local stroke = strokes and strokes:FindFirstChildOfClass("UIStroke") :: UIStroke?
				local badge = holder:FindFirstChild("Placement") :: TextLabel?
				table.insert(seats, {
					holder = holder,
					avatar = holder:FindFirstChild("Avatar") :: ImageLabel?,
					badge = badge,
					stroke = stroke,
					badgeBase = if badge then badge.TextColor3 else WHITE,
					strokeBase = if stroke then stroke.Color else WHITE,
				})
			end
		end
		row.Visible = false
		local bar = row:FindFirstChild("Background") :: Frame?
		table.insert(rows, {
			row = row,
			pictures = pictures :: Frame,
			list = pictures:FindFirstChildOfClass("UIListLayout"),
			laps = pictures:FindFirstChild("Laps") :: TextLabel?,
			seats = seats,
			bar = bar,
			barRight = barBase(bar, "BarRight", if bar then bar.Position.X.Scale + bar.Size.X.Scale * (1 - bar.AnchorPoint.X) else 0),
			barMargin = barBase(bar, "BarMargin", if bar then math.max(bar.Size.X.Scale - (pictures :: Frame).Size.X.Scale, 0) else 0),
			barMax = barBase(bar, "BarWidth", if bar then bar.Size.X.Scale else 0),
		})
	end
end

--- A side's line-up is this race's; last race's leavers must not arrive already marked missing.
function TeamBoard.reset()
	roster = {}
end

function TeamBoard.wanted(order: { any }): boolean
	if #rows == 0 then
		return false
	end
	for _, entry in order do
		if sideOf(entry) then
			return true
		end
	end
	return false
end

function TeamBoard.render(order: { any }, highlightId: number)
	local list = sides(order)
	local board = if rows[1] then rows[1].row.Parent :: GuiObject else nil
	local padding = if boardList then boardList.Padding else UDim.new()
	local height = if board then board.AbsoluteSize.Y else 0
	local gap = padding.Scale * height + padding.Offset
	local share = if #list > 0 then (height - gap * (#list - 1)) / #list else 0
	for i, entry in rows do
		paintRow(entry, list[i], i, highlightId, share)
	end
end

return TeamBoard
