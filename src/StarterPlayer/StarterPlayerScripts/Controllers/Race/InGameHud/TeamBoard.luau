--@title: InGameHud.TeamBoard
--[[@description:
	The Mini Leaderboard's `Team` board: one row per side — its name, the members' faces and the side's
	lap total. Painted by RaceInfo from the same standings the FFA board reads; a pure helper, no
	lifecycle.

	A ROW IS TWO AUTHORED THINGS CROSSED AT RUNTIME, both children of the `Team` frame:

	  *_<N>Players  the PREFAB for a side of N — N seats, the plate sized to them, the lap label. A 3v3
	                takes the _3Players row whole; nothing here resizes a seat or a bar.
	  Top1/2/3      the PALETTE for 1st / 2nd / 3rd place, taken off Background.Main's gradient.

	So what you see is a clone of the prefab for the field size wearing the palette for the place it
	stands in — the colour is the standing, never the team. Neither authored row is ever shown itself.
	IT NEVER WRITES GEOMETRY: size, position and shape stay in Studio, where they can be seen
	(docs/responsive-ui). This file writes text, colour, Visible, LayoutOrder and the overtake beat.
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
local SWAP_HOLD = 1.2 -- seconds a side keeps its overtake beat to itself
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
	laps: TextLabel?,
	lapsWord: string, -- the authored wording around the number ("5 Laps" -> "Laps"), "" for a bare count
	teamName: TextLabel?,
	seats: { Seat },
}

type Member = { userId: number, rank: number?, laps: number? }

type Side = {
	id: string,
	laps: number,
	best: number, -- best member rank, the tiebreak the server scores a team win on
	members: { Member },
}

local board: Instance? = nil -- the `Team` frame the prefabs and the live rows live in
local prefabs: { [number]: Frame } = {} -- side size -> authored row
-- place -> the whole look of Top<place>'s ramp. Rotation rides along with the colour: the podium
-- gradients are not all wound the same way (gold runs 90, silver 270), so copying the stops alone
-- lands the right colour upside down.
type Palette = { color: ColorSequence, rotation: number }
local palettes: { [number]: Palette } = {}
local rows: { Row } = {} -- what is on screen, one per place, rebuilt when the field size changes
local rowsFor = 0 -- the size `rows` were cloned for
-- Where each side stood on the last render, by side id rather than by row: the rows are place slots, so
-- this is the only record of a team actually moving. See the overtake beat in paintRow.
local placeOf: { [string]: number } = {}
local beatAt: { [string]: number } = {} -- when each side last played its overtake beat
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
		-- `score`, not `lap`: an outnumbered side banks each lap at a multiplier (Match.teamMultiplier),
		-- and the win goes to the most CREDIT. Summing raw laps had a solo racer's row read 4 against a
		-- pair's 6 in a race the server had them leading 8-6. Falls back to the raw count for an even
		-- field and for FFA, where the two are the same number anyway.
		local laps = LapDisplay.count(if entry.score ~= nil then entry.score else entry.lap)
		side.laps += laps
		side.best = math.min(side.best, rank)
		table.insert(side.members, { userId = userId, rank = rank, laps = laps })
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
local function paintSeat(seat: Seat, member: Member?, highlightId: number)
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
	-- The badge is that racer's LAP COUNT, not their position. Inside a side the standing is noise — what
	-- the side is scored on is laps, and the row's total is the sum of exactly these numbers.
	if seat.badge then
		seat.badge.Text = if missing then MISSING else tostring(member.laps or 0)
		seat.badge.TextColor3 = if missing then DIM else seat.badgeBase
	end
	if seat.stroke then
		-- The only marker of which face is yours: this board has no "You" row to fall back on.
		seat.stroke.Color = if member.userId == highlightId then GOLD
			elseif missing then DIM
			else seat.strokeBase
	end
end

-- The number is ours, the wording is the art's: one row may be drawn as a bare "5" and the next as
-- "5 Laps", and writing tostring(laps) over the second one silently deletes the word.
local function lapsText(entry: Row, laps: number): string
	if entry.lapsWord == "" then
		return tostring(laps)
	end
	local word = if laps == 1 then (entry.lapsWord:gsub("s$", "")) else entry.lapsWord
	return `{laps} {word}`
end

-- "Team 2", and "(You)" on the one the watched racer is in — this board has no You row, so without it
-- the only mark of which side is yours is the gold stroke on a single face.
local function teamTitle(side: Side, mine: boolean): string
	local n = side.id:match("^T(%d+)$")
	local name = if n then `Team {n}` else side.id
	return if mine then `{name} (You)` else name
end

local function paintRow(entry: Row, side: Side?, place: number, highlightId: number)
	local row = entry.row
	if not side then
		row.Visible = false
		return
	end
	local appearing = not row.Visible
	row.Visible = true
	row.LayoutOrder = place
	if entry.laps then
		entry.laps.Text = lapsText(entry, side.laps)
	end
	if entry.teamName then
		local mine = false
		for _, m in side.members do
			mine = mine or m.userId == highlightId
		end
		entry.teamName.Text = teamTitle(side, mine)
	end
	table.sort(side.members, function(a, b)
		return (a.rank or math.huge) < (b.rank or math.huge)
	end)
	for i, seat in entry.seats do
		paintSeat(seat, side.members[i], highlightId)
	end
	-- THE OVERTAKE, and it is asked of the SIDE, never of the row. The rows are place SLOTS — rows[1] is
	-- always first place — so a row's own place never changes and the beat this used to compare could
	-- not fire once. What moves is the team: it is passing when the side now in this slot was standing
	-- lower a moment ago.
	-- Held down between beats: two sides level on laps are ordered by their best member's position, which
	-- trades every time those two karts do — without this a tie reads as a row kicking on every poll.
	local was = placeOf[side.id]
	local now = os.clock()
	if not appearing and was and was ~= place and now - (beatAt[side.id] or 0) > SWAP_HOLD then
		beatAt[side.id] = now
		local climbed = place < was
		UIAnim.punch(row, if climbed then SWAP_SCALE else 1 / SWAP_SCALE, ROW_PRESET)
		UIAnim.reseat(row, "Rotation")
		row.Rotation = if climbed then -ROW_TILT else ROW_TILT
		UIAnim.springTo(row, { Rotation = 0 }, ROW_PRESET)
	end
	placeOf[side.id] = place
end

local function bindRow(row: Frame): Row?
	local pictures = row:FindFirstChild("PlayerPictures")
	if not pictures then
		return nil
	end
	local seats: { Seat } = {}
	for _, holder in pictures:GetChildren() do
		if holder:IsA("Frame") and holder.Name == "PlayerHolder" then
			holder.LayoutOrder = #seats + 1 -- authored 0 across the board; Laps sits at -99 and stays first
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
	local laps = pictures:FindFirstChild("Laps") :: TextLabel?
	return {
		row = row,
		laps = laps,
		-- Read once, off the placeholder the designer left in: idempotent, since every write past this
		-- puts the number back in front of the same word.
		lapsWord = if laps then (laps.Text:match("^%s*%d+%s*(.-)%s*$") or "") else "",
		-- Recursive, so where the designer puts the label is their business: above the row, or inside
		-- PlayerPictures as a list item on the row's own line.
		teamName = row:FindFirstChild("TeamName", true) :: TextLabel?,
		seats = seats,
	}
end

local function gradientOf(row: Frame): UIGradient?
	local bg = row:FindFirstChild("Background")
	local main = bg and bg:FindFirstChild("Main")
	return if main then main:FindFirstChildOfClass("UIGradient") else nil
end

--- Sorts the `Team` frame's children into prefabs (by side size) and palettes (by place), and hides
--- every one of them: both are art to be COPIED FROM, never shown. A name carrying both — Top2_3Players
--- — is read for its size; its own colour is the designer's preview and is overwritten per place.
function TeamBoard.bind(root: Instance?)
	table.clear(rows)
	table.clear(prefabs)
	table.clear(palettes)
	rowsFor = 0
	board = root
	if not root then
		return
	end
	for _, row in root:GetChildren() do
		if not row:IsA("Frame") then
			continue
		end
		row.Visible = false
		local size = tonumber(row.Name:match("_(%d+)[Pp]layers$"))
		if size then
			if not prefabs[size] then
				prefabs[size] = row
			end
			continue
		end
		local place = tonumber(row.Name:match("^Top(%d+)$"))
		local gradient = if place then gradientOf(row) else nil
		if place and gradient and not palettes[place] then
			palettes[place] = { color = gradient.Color, rotation = gradient.Rotation }
		end
	end
end

--- A side's line-up is this race's; last race's leavers must not arrive already marked missing.
function TeamBoard.reset()
	roster = {}
	placeOf = {} -- or the first render of the next race reads as an overtake
	beatAt = {}
end

function TeamBoard.wanted(order: { any }): boolean
	if not next(prefabs) then
		return false
	end
	for _, entry in order do
		if sideOf(entry) then
			return true
		end
	end
	return false
end

-- The prefab for a side of `size`, or the nearest one authored: the biggest that still fits it, else
-- the smallest that is bigger. A 4v4 in a place that only drew 2 and 5 is better served by the 5 (four
-- faces in it, one seat hidden) than by nothing at all.
local function prefabFor(size: number): Frame?
	local fit, fitN, over, overN = nil, nil, nil, nil
	for n, row in prefabs do
		if n <= size then
			if not fitN or n > fitN then
				fit, fitN = row, n
			end
		elseif not overN or n < overN then
			over, overN = row, n
		end
	end
	return fit or over
end

-- Rebuilt only when the shape of the field changes, so a race spends its life repainting the same
-- instances rather than cloning per snapshot.
local function buildRows(size: number, count: number)
	if rowsFor == size and #rows == count then
		return
	end
	for _, entry in rows do
		entry.row:Destroy()
	end
	table.clear(rows)
	rowsFor = 0
	local prefab = prefabFor(size)
	if not (prefab and board) then
		return
	end
	for place = 1, count do
		local clone = prefab:Clone()
		clone.Name = `Place{place}`
		clone.LayoutOrder = place
		clone.Visible = false
		-- Place 1 wears Top1, place 2 Top2, place 3 Top3. The prefab's own ramp is the designer's
		-- preview and is overwritten here; a place with no Top<n> authored keeps it and warns.
		local gradient = gradientOf(clone)
		local palette = palettes[place]
		if gradient and palette then
			gradient.Color = palette.color
			gradient.Rotation = palette.rotation
		elseif gradient then
			warn(`[TeamBoard] no Top{place} row in the Team frame; place {place} keeps the prefab's colour`)
		end
		clone.Parent = board
		local entry = bindRow(clone)
		if entry then
			table.insert(rows, entry)
		end
	end
	rowsFor = size
end

function TeamBoard.render(order: { any }, highlightId: number)
	local list = sides(order)
	local size = 0
	for _, side in list do
		size = math.max(size, #side.members)
	end
	buildRows(size, #list)
	for i, entry in rows do
		paintRow(entry, list[i], i, highlightId)
	end
end

return TeamBoard
