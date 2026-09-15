--@title: InGameHud.SeriesTop
--[[@description:
	The series plate (MatchTop.Inset.Top): the rule line, both sides' POINTS, the round clock and a row
	of one seat per SIDE (its place and its laps). Only a best-of-N match has one -- an ordinary race
	never shows it, and keeps the RaceInfoHud readouts this replaces. Painted by RaceInfo off the same
	RoundPhase packets; a pure helper, no lifecycle.

	A SPECTATOR is served the same plate from the scene folder instead: mid-match phase packets are
	participant-only, so a watcher would otherwise have no series at all to draw.

	Main carries two authored columns, PlayersBlue / PlayersRed, of PlayerHolder slots filled in standings
	order; the viewer's side is always the blue one. A third side has no column and is not drawn.
	IT NEVER WRITES GEOMETRY: size, position and shape stay in Studio (docs/responsive-ui).
]]

local Players = game:GetService("Players")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Enums = Import("Scripts/Enums")
local UIAnim = Import("UIAnim")
local MatchScene = Import("Scripts/MatchScene")
local MatchLayer = Import("Scripts/MatchLayer")
local LapDisplay = Import("LapDisplay")
local DisplayName = Import("Scripts/DisplayName")

local SeriesTop = {}

local player = Players.LocalPlayer

-- One authored PlayerHolder, bound once at mount.
type Seat = {
	node: GuiObject,
	place: TextLabel?,
	avatar: ImageLabel?,
	disconnected: GuiObject?,
}

local root: GuiObject? = nil
local ruleLabel: TextLabel? = nil
local clockLabel: TextLabel? = nil
local blueLabel: TextLabel? = nil
local redLabel: TextLabel? = nil
local blueLaps: TextLabel? = nil
local redLaps: TextLabel? = nil
-- Display side (1 = blue column, 2 = red column) -> its slots, top to bottom.
local seats: { [number]: { Seat } } = {}

-- The live series, as the last phase packet described it. nil = this match is not one.
local series: any = nil
local lapGoal: number? = nil
local phase: string? = nil
-- The viewer's own side, re-read once per paint (see displaySide).
local mineSide: number? = nil
-- What each score label READ last, so a point that lands can be told from a repaint of the same
-- number. -1 rather than 0: the first paint of a 0-0 plate is not a point being scored.
local shown = { -1, -1 }

-- Blue and red are sides 1 and 2 (yellow is 3, and has no score label of its own): the colour lives in
-- the authored prefab, so nothing here tints anything -- this is only which side each label counts.
local BLUE_SIDE, RED_SIDE = 1, 2

local GOLD = Color3.fromRGB(255, 214, 92)
local SCORE_PUNCH = 1.55
local FLOAT_RISE = 0.11 -- scale units the +1 climbs before it goes
local FLOAT_TIME = 0.75
local FLOAT_SPRING = { 0.55, 3.1 }

local function setText(label: TextLabel?, text: string)
	if label and label.Text ~= text then
		label.Text = text
	end
end

-- THE POINT LANDING. The number punches and flashes gold, and a ghost of it climbs off the plate --
-- the score changing on its own is a repaint, and a round is worth more than a repaint.
--
-- The ghost is a CLONE of the label that scored, so it inherits the font, the stroke and the size the
-- designer drew rather than a second copy of them living here.
local function scoreCue(label: TextLabel?)
	if not label then
		return
	end
	UIAnim.punch(label, SCORE_PUNCH)
	UIAnim.reseat(label, "TextColor3")
	local base = label.TextColor3
	label.TextColor3 = GOLD
	UIAnim.springTo(label, { TextColor3 = base }, { 1, 2.6 })

	local ghost = label:Clone()
	ghost.Name = "ScorePlus"
	ghost.Text = "+1"
	ghost.TextColor3 = GOLD
	ghost.ZIndex = label.ZIndex + 1
	ghost.Parent = label.Parent
	-- Moved first, faded second: a fade started on the same frame as the motion is dropped when the
	-- spring reseats the node (docs/ui-motion).
	UIAnim.springTo(ghost, { Position = ghost.Position - UDim2.fromScale(0, FLOAT_RISE) }, FLOAT_SPRING)
	UIAnim.springTo(ghost, { TextTransparency = 1 }, { 1, 2.2 })
	local stroke = ghost:FindFirstChildOfClass("UIStroke")
	if stroke then
		UIAnim.springTo(stroke, { Transparency = 1 }, { 1, 2.2 })
	end
	task.delay(FLOAT_TIME, function()
		ghost:Destroy()
	end)
end

-- Which side this client is on: its own kart's, or the kart it is watching. SideId and not TeamId --
-- the tag is collapsed to "FFA" for any all-singleton roster, a 1v1 included.
local function mySideId(): number?
	local uid = MatchLayer.spectatedOwner(player) or player.UserId
	local kart = MatchScene.findByOwner(uid)
	return if kart then tonumber(kart:GetAttribute("SideId")) else nil
end

-- Re-read once per paint rather than per racer: the row repaints four times a second and this walks
-- the karts folder to find one kart.
local function refreshMine()
	mineSide = mySideId()
end

-- YOU ARE ALWAYS BLUE: side ids are absolute on the wire, so a player dealt side 2 -- by queue order, a
-- pad, or a rematch renumbering -- wore the enemy's colour on their own plate. A swap with side 1, which
-- is its own inverse, so one function maps a prefab to a side and a score label back to one.
local function displaySide(side: number?): number?
	if side == nil or mineSide == nil or mineSide == 1 then
		return side
	end
	if side == mineSide then
		return 1
	end
	return if side == 1 then mineSide else side
end

local function winsFor(sideId: number): number
	for _, row in (if series then series.wins else nil) or {} do
		if row.teamId == sideId then
			return tonumber(row.wins) or 0
		end
	end
	return 0
end

-- THE ONE CLOCK ON THE PLATE, counting two different things: the 3-2-1 while the lights are on, the
-- round clock once they go out. Read off the SCENE -- the instants Match stamps there -- rather than
-- off a remote, so it is a clock you JOIN (a watcher tuning in on "2" sees 2, not 3) and one code path
-- serves a racer and a spectator alike.
-- One side a single point from taking the match (Rivals' match point).
local function racePoint(): boolean
	if not series or series.over then
		return false
	end
	local needed = tonumber(series.needed) or 0
	for _, row in series.wins or {} do
		if needed > 1 and (tonumber(row.wins) or 0) >= needed - 1 then
			return true
		end
	end
	return false
end

local RACE_POINT_TEXT = "RACE POINT!"
local OVERTIME_TEXT = "OVERTIME!"
local inOvertime = false

-- The 3-2-1, then the round clock; between rounds it says RACE POINT when a side is one round away.
local function paintClock()
	local scene = MatchScene.scene(MatchLayer.viewLayer(player))
	if not scene then
		return
	end
	if phase == Enums.Phase.Countdown then
		local endsAt = scene:GetAttribute("CountdownEndsAt")
		if type(endsAt) == "number" then
			local n = math.ceil(endsAt - workspace:GetServerTimeNow())
			setText(clockLabel, if n > 0 then tostring(n) else "GO!")
			return
		end
	end
	if phase ~= Enums.Phase.Racing and racePoint() then
		setText(clockLabel, RACE_POINT_TEXT)
		return
	end
	local ot = phase == Enums.Phase.Racing and scene:GetAttribute("Overtime") == true
	if ot ~= inOvertime then
		inOvertime = ot
		if ot and clockLabel then
			UIAnim.punch(clockLabel, 1.5)
		end
	end
	local endsAt = scene:GetAttribute("RaceEndsAt")
	if type(endsAt) == "number" then
		local left = math.max(0, math.ceil(endsAt - workspace:GetServerTimeNow()))
		-- Alternates instead of sharing the line: the label is TextScaled and narrow, so both at once is unreadable.
		setText(clockLabel, if ot and left > 0 and left % 4 >= 2 then OVERTIME_TEXT else string.format("%02d:%02d", left // 60, left % 60))
	end
end

-- The rule as it actually stands, which is not always the one the art was drawn saying: a round with
-- a lap goal is a race to it, and a round without one is a race against the clock.
--
-- IT COMES DOWN AT GO. The line is briefing, and a briefing nobody can act on any more is just the
-- plate's widest label sitting over a race.
local function paintRule()
	if ruleLabel then
		ruleLabel.Visible = phase ~= Enums.Phase.Racing and phase ~= Enums.Phase.PostRace
	end
	if racePoint() then
		setText(ruleLabel, RACE_POINT_TEXT)
	elseif lapGoal then
		setText(ruleLabel, `First to {lapGoal} {LapDisplay.word(lapGoal)} gets 1 point!`)
	else
		setText(ruleLabel, "Most laps when time is up gets 1 point!")
	end
end

local function paintPoints()
	refreshMine()
	-- The two labels are fixed art, so BLUE counts whichever absolute side the viewer's own is.
	local blue, red = winsFor(displaySide(BLUE_SIDE) or BLUE_SIDE), winsFor(displaySide(RED_SIDE) or RED_SIDE)
	setText(blueLabel, tostring(blue))
	setText(redLabel, tostring(red))
	-- A RISE only, never a fall: the plate is repainted from scratch on every deal-in, and a side's
	-- number arriving for the first time must not read as a point it just won.
	if blue > shown[1] and shown[1] >= 0 then
		scoreCue(blueLabel)
	end
	if red > shown[2] and shown[2] >= 0 then
		scoreCue(redLabel)
	end
	shown[1], shown[2] = blue, red
end

local function setVisible(node: GuiObject?, on: boolean)
	if node and node.Visible ~= on then
		node.Visible = on
	end
end

local function headshot(kart: Instance): string
	-- avatarIdFor, not the owner id: an AI racer owns a negative one and wears its persona's face (docs/bots).
	local avatarId = DisplayName.avatarIdFor(kart)
	return if avatarId > 0 then `rbxthumb://type=AvatarHeadShot&id={avatarId}&w=150&h=150` else ""
end

-- THE FIELD, off the karts: LapTracker stamps Place on every kart, so a racer and a watcher read one source.
local function paintSeats()
	if not (seats[1] or seats[2]) then
		return
	end
	local bySide: { [number]: { { place: number, kart: Instance, ownerId: number } } } = { {}, {} }
	local karts = MatchScene.kartsFolder(MatchLayer.viewLayer(player))
	for _, kart in (if karts then karts:GetChildren() else {}) do
		if not kart:IsA("Model") then
			continue
		end
		-- SideId, not TeamId: TeamId is collapsed to "FFA" for any all-singleton roster, a 1v1 included.
		local sideId = displaySide(tonumber(kart:GetAttribute("SideId")))
		local ownerId = tonumber(kart:GetAttribute("OwnerUserId"))
		local list = sideId and bySide[sideId]
		if list and ownerId then
			table.insert(list, { place = tonumber(kart:GetAttribute("Place")) or 99, kart = kart, ownerId = ownerId })
		end
	end
	-- Each side's laps THIS round: what the round is won on when the clock runs out.
	for sideId = 1, 2 do
		local label = if sideId == 1 then blueLaps else redLaps
		local laps = 0
		for _, entry in bySide[sideId] do
			laps += LapDisplay.count(entry.kart:GetAttribute("Lap"))
		end
		setText(label, `{laps} {LapDisplay.word(laps)}`)
	end
	for sideId, slots in seats do
		local list = bySide[sideId] or {}
		table.sort(list, function(a, b)
			return a.place < b.place
		end)
		for i, seat in slots do
			local entry = list[i]
			setVisible(seat.node, entry ~= nil)
			if entry then
				setText(seat.place, if entry.place < 99 then `#{entry.place}` else "")
				local image = headshot(entry.kart)
				if seat.avatar and seat.avatar.Image ~= image then
					seat.avatar.Image = image
				end
				-- A kart outlives its driver leaving; bots own negative ids and never read as gone.
				local gone = entry.ownerId > 0 and Players:GetPlayerByUserId(entry.ownerId) == nil
				setVisible(seat.disconnected, gone)
				setVisible(seat.place, not gone)
			end
		end
	end
end

local function bindColumn(column: Instance?): { Seat }
	local slots: { Seat } = {}
	local children: { Instance } = if column then column:GetChildren() else {}
	for _, node in children do
		if node.Name == "PlayerHolder" and node:IsA("GuiObject") then
			table.insert(slots, {
				node = node,
				place = node:FindFirstChild("Placement") :: TextLabel?,
				avatar = node:FindFirstChild("Avatar") :: ImageLabel?,
				disconnected = node:FindFirstChild("Disconnected") :: GuiObject?,
			})
		end
	end
	-- Every slot shares one name, so the list layout would order them arbitrarily without this.
	for i, seat in slots do
		seat.node.LayoutOrder = i
		seat.node.Visible = false
	end
	return slots
end

function SeriesTop.mount(find: (string) -> Instance?)
	local frame = find("SeriesTop")
	if not (frame and frame:IsA("GuiObject")) then
		return
	end
	root = frame
	local main = frame:FindFirstChild("Main")
	if main then
		ruleLabel = main:FindFirstChild("FirstWins") :: TextLabel?
		clockLabel = main:FindFirstChild("Countdown") :: TextLabel?
		blueLabel = main:FindFirstChild("PointsBlue") :: TextLabel?
		redLabel = main:FindFirstChild("PointsRed") :: TextLabel?
		blueLaps = main:FindFirstChild("LapsBlue") :: TextLabel?
		redLaps = main:FindFirstChild("LapsRed") :: TextLabel?
		seats[1] = bindColumn(main:FindFirstChild("PlayersBlue"))
		seats[2] = bindColumn(main:FindFirstChild("PlayersRed"))
	end
	-- The retired one-icon-per-racer row, still in the art.
	local oldRow = frame:FindFirstChild("Players")
	if oldRow and oldRow:IsA("GuiObject") then
		oldRow.Visible = false
	end
end

-- IS THIS MATCH A SERIES -- the flag, never the plate's own Visible. The InGameHud section machinery
-- owns that (it animates the plate in and out with the rest of the HUD), and reading back what it
-- wrote would make this answer "no" for the whole entrance. Read by the HUD, deciding whether to deal
-- the plate at all, and by RaceInfo, standing its own lap + clock down while it is up.
function SeriesTop.active(): boolean
	return series ~= nil and root ~= nil
end

-- SHOULD THE PLATE BE ON SCREEN. The race phases -- which is the round BREAK too, because that break
-- is not a phase: the server holds the field in Racing with the karts parked and pushes the new score
-- over SeriesScore, so the plate (and the rest of the HUD) stays exactly where it is and the +1 has
-- something to land on. The last round ends in a real PostRace, and the plate retracts with everything.
local ON_SCREEN_PHASES = {
	[Enums.Phase.Loading] = true,
	[Enums.Phase.Countdown] = true,
	[Enums.Phase.Racing] = true,
}

function SeriesTop.wanted(): boolean
	return SeriesTop.active() and ON_SCREEN_PHASES[phase] == true
end

local function clearSeats()
	for _, slots in seats do
		for _, seat in slots do
			setVisible(seat.node, false)
		end
	end
end

-- A WATCHER'S SERIES, rebuilt from the scene. They receive no RoundPhase, so `series` and `phase` are
-- both nil for them and every gate below would answer no. The attributes are stamped by Match.phase
-- and by the round break, which is the same pair of moments a participant's packets are sent at.
local MAX_SIDES = 3

local function syncFromScene()
	if MatchLayer.spectatedOwner(player) == nil then
		return -- our own packets are better: they arrive on the beat rather than on the next poll
	end
	local scene = MatchScene.scene(MatchLayer.viewLayer(player))
	local rounds = if scene then tonumber(scene:GetAttribute("SeriesRounds")) else nil
	if not (scene and rounds and rounds > 1) then
		if series then
			series = nil
			clearSeats()
		end
		return
	end
	local wins: { { teamId: number, wins: number } } = {}
	for sideId = 1, MAX_SIDES do
		local n = tonumber(scene:GetAttribute("SeriesWins" .. tostring(sideId)))
		if n then
			table.insert(wins, { teamId = sideId, wins = n })
		end
	end
	phase = scene:GetAttribute("Phase")
	lapGoal = tonumber(scene:GetAttribute("SeriesLapGoal")) or lapGoal
	series = {
		round = tonumber(scene:GetAttribute("SeriesRound")) or 1,
		rounds = rounds,
		needed = tonumber(scene:GetAttribute("SeriesNeeded")) or 2,
		wins = wins,
		over = scene:GetAttribute("SeriesOver") == true,
	}
	paintRule()
end

function SeriesTop.onPhase(payload: any)
	local data = if type(payload) == "table" then payload.data else nil
	phase = if type(payload) == "table" then payload.phase else nil
	series = if type(data) == "table" then data.series else nil
	lapGoal = tonumber(if type(data) == "table" then data.lapGoal else nil) or lapGoal
	if not series then
		lapGoal = nil
		shown[1], shown[2] = -1, -1
		clearSeats()
		return
	end
	paintRule()
	SeriesTop.repaint()
end

-- The round break's own packet: the score moved without the phase moving, which is the whole point of
-- it -- a phase change here would tear the HUD down over the beat the +1 plays in.
function SeriesTop.onScore(payload: any)
	if type(payload) ~= "table" or not series then
		return
	end
	series = payload
	SeriesTop.repaint()
end

function SeriesTop.repaint()
	if not series then
		return
	end
	paintRule()
	paintPoints()
	paintSeats()
end

-- The seats are the part that has to be POLLED: they read kart attributes, which replicate on their
-- own clock, and the grid behind them is rebuilt every round. Four times a second, not on the 10Hz
-- tick that calls this -- it walks the karts folder, which is what per-frame code may not do.
local SEAT_PERIOD = 0.25
local lastSeatWalk = 0
local onWantedChanged: (() -> ())? = nil

function SeriesTop.onWantedChanged(fn: () -> ())
	onWantedChanged = fn
end

function SeriesTop.tick()
	local wasWanted, wasActive = SeriesTop.wanted(), SeriesTop.active()
	syncFromScene()
	if onWantedChanged and (SeriesTop.wanted() ~= wasWanted or SeriesTop.active() ~= wasActive) then
		onWantedChanged()
	end
	if not series then
		return
	end
	paintPoints()
	paintClock()
	if os.clock() - lastSeatWalk >= SEAT_PERIOD then
		lastSeatWalk = os.clock()
		paintSeats()
	end
end

return SeriesTop
