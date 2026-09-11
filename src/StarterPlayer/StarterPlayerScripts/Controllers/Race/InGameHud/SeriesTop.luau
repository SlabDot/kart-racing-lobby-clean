--@title: InGameHud.SeriesTop
--[[@description:
	The series plate (MatchTop.Inset.Top): the rule line, both sides' POINTS, the round clock and a row
	of one seat per SIDE (its place and its laps). Only a best-of-N match has one -- an ordinary race
	never shows it, and keeps the RaceInfoHud readouts this replaces. Painted by RaceInfo off the same
	RoundPhase packets; a pure helper, no lifecycle.

	A SPECTATOR is served the same plate from the scene folder instead: mid-match phase packets are
	participant-only, so a watcher would otherwise have no series at all to draw.

	The row is ONE ICON PER RACER, dealt from the authored prefabs Team1/Team2/Team3 -- the prefab is
	the SIDE'S COLOUR, so three racers on side 1 are three Team1 icons. Colour is the side and not the
	viewer: team 1 is blue, team 2 red, team 3 yellow, on every screen in the match. The two score
	labels are named for the first two of those and carry them.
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

-- One dealt icon: whose it is, which prefab it came from (so a racer who changes side is re-dealt
-- rather than re-tinted), and the labels to write.
type Icon = {
	node: GuiObject,
	sideId: number,
	place: TextLabel?,
	laps: TextLabel?,
	avatar: ImageLabel?,
}

local root: GuiObject? = nil
local ruleLabel: TextLabel? = nil
local clockLabel: TextLabel? = nil
local blueLabel: TextLabel? = nil
local redLabel: TextLabel? = nil
-- The authored prefab per side, and the icons dealt from them keyed by racer. A prefab is never shown
-- itself -- it is the template the row is cut from.
local templates: { [number]: GuiObject } = {}
local row: GuiObject? = nil
local icons: { [number]: Icon } = {}

-- The live series, as the last phase packet described it. nil = this match is not one.
local series: any = nil
local lapGoal: number? = nil
local phase: string? = nil
-- The round just decided, from THIS client's side: "won", "lost" or "draw". Held on the clock label
-- through the break and cleared by the next phase, which is the countdown to the round after it.
local verdict: string? = nil
local clockBase: Color3? = nil
-- What each score label READ last, so a point that lands can be told from a repaint of the same
-- number. -1 rather than 0: the first paint of a 0-0 plate is not a point being scored.
local shown = { -1, -1 }

-- Blue and red are sides 1 and 2 (yellow is 3, and has no score label of its own): the colour lives in
-- the authored prefab, so nothing here tints anything -- this is only which side each label counts.
local BLUE_SIDE, RED_SIDE = 1, 2

local VERDICT_WORD = { won = "ROUND WON", lost = "ROUND LOST", draw = "ROUND DRAW" }
local VERDICT_COLOR = {
	won = Color3.fromRGB(120, 235, 140),
	lost = Color3.fromRGB(255, 96, 96),
	draw = Color3.fromRGB(235, 235, 235),
}
local VERDICT_PUNCH = 1.35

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
local function paintClock()
	-- THE VERDICT OUTRANKS THE CLOCK. Between rounds there is nothing left to count -- the karts are
	-- parked and the next countdown has not started -- so the label carries the one thing worth saying.
	if verdict then
		setText(clockLabel, VERDICT_WORD[verdict] or "")
		return
	end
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
	local endsAt = scene:GetAttribute("RaceEndsAt")
	if type(endsAt) == "number" then
		local left = math.max(0, math.ceil(endsAt - workspace:GetServerTimeNow()))
		setText(clockLabel, string.format("%02d:%02d", left // 60, left % 60))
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
	if lapGoal then
		setText(ruleLabel, `First to {lapGoal} {LapDisplay.word(lapGoal)} gets 1 point!`)
	else
		setText(ruleLabel, "Most laps when time is up gets 1 point!")
	end
end

local function paintPoints()
	local blue, red = winsFor(BLUE_SIDE), winsFor(RED_SIDE)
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

-- Deal one racer their icon, cut from THEIR SIDE's prefab. Pooled on the owner id: the row repaints
-- four times a second, and rebuilding it each time would churn a dozen instances a second.
local function iconFor(ownerId: number, sideId: number): Icon?
	local have = icons[ownerId]
	if have and have.sideId == sideId and have.node.Parent then
		return have
	end
	if have then
		have.node:Destroy() -- their side changed: a re-tint would be a lie, so re-deal from the right one
		icons[ownerId] = nil
	end
	local template = templates[sideId]
	if not (template and row) then
		return nil
	end
	local node = template:Clone()
	node.Name = "Racer_" .. tostring(ownerId)
	node.Visible = true
	node.Parent = row
	local icon: Icon = {
		node = node,
		sideId = sideId,
		place = node:FindFirstChild("Place") :: TextLabel?,
		laps = node:FindFirstChild("Laps") :: TextLabel?,
		-- Recursive: the headshot sits inside the authored `Face` holder, which carries its ring and mask.
		avatar = node:FindFirstChild("Avatar", true) :: ImageLabel?,
	}
	icons[ownerId] = icon
	return icon
end

-- THE FIELD, ONE ICON PER RACER. Read off the karts rather than off a broadcast: LapTracker stamps
-- Place and Lap on every kart in the match (the same source the spectate board reads), so one code
-- path serves a racer and a watcher, and an icon is right the moment an attribute replicates.
local function paintSeats()
	if next(templates) == nil or not row then
		return
	end
	local seen: { [number]: boolean } = {}
	local karts = MatchScene.kartsFolder(MatchLayer.viewLayer(player))
	for _, kart in (if karts then karts:GetChildren() else {}) do
		if not kart:IsA("Model") then
			continue
		end
		-- SideId, not TeamId: the tag is collapsed to "FFA" for any all-singleton roster (a 1v1 is one),
		-- so it cannot tell side 1 from side 2 in exactly the mode this row is drawn for.
		local sideId = tonumber(kart:GetAttribute("SideId"))
		local ownerId = tonumber(kart:GetAttribute("OwnerUserId"))
		if not (sideId and ownerId) then
			continue -- an FFA grid has no sides, and a kart with no owner has nobody to deal to
		end
		local icon = iconFor(ownerId, sideId)
		if not icon then
			continue
		end
		seen[ownerId] = true
		local place = tonumber(kart:GetAttribute("Place"))
		icon.node.LayoutOrder = place or 99 -- the row reads in the standings' order
		setText(icon.place, if place then "#" .. tostring(place) else "")
		-- "1 Lap" / "2 Laps", never a bare number: the icon carries a place badge right beside it, and two
		-- unlabelled numbers on one card read as a score.
		local laps = LapDisplay.count(kart:GetAttribute("Lap"))
		setText(icon.laps, `{laps} {LapDisplay.word(laps)}`)
		if icon.avatar then
			-- avatarIdFor, not the owner id: an AI racer owns a negative one and wears the face of the
			-- account its persona was built from (docs/bots).
			local avatarId = DisplayName.avatarIdFor(kart)
			icon.avatar.Image = if avatarId > 0
				then "rbxthumb://type=AvatarHeadShot&id=" .. tostring(avatarId) .. "&w=150&h=150"
				else ""
		end
	end
	-- Whoever is no longer on the grid loses their icon. A kart is destroyed on every death and every
	-- round, so this is also what stops a rebuilt grid dealing the field twice.
	for ownerId, icon in icons do
		if not seen[ownerId] then
			icon.node:Destroy()
			icons[ownerId] = nil
		end
	end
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
	end
	local holder = frame:FindFirstChild("Players")
	row = if holder and holder:IsA("GuiObject") then holder else nil
	for _, art in (if holder then holder:GetChildren() else {}) do
		local sideId = tonumber(art.Name:match("^Team(%d+)$"))
		if sideId and art:IsA("GuiObject") then
			templates[sideId] = art
			-- Authored lit, with placeholder text in it. A prefab is never shown itself: every icon on
			-- screen is a clone of one.
			art.Visible = false
		end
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

-- Every icon this plate dealt, handed back. Called when the match stops being a series -- otherwise a
-- racer who never returns leaves their clone parented under the row for the session.
local function clearIcons()
	for ownerId, icon in icons do
		icon.node:Destroy()
		icons[ownerId] = nil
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
			clearIcons()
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
	-- The verdict belongs to the break between two rounds, and this packet ends it -- the next round's
	-- countdown is about to take the label back.
	if verdict then
		verdict = nil
		if clockLabel and clockBase then
			UIAnim.reseat(clockLabel, "TextColor3")
			clockLabel.TextColor3 = clockBase
		end
	end
	series = if type(data) == "table" then data.series else nil
	lapGoal = tonumber(if type(data) == "table" then data.lapGoal else nil) or lapGoal
	if not series then
		lapGoal = nil
		shown[1], shown[2] = -1, -1
		clearIcons() -- the match is over, or was never a series: nothing of ours stays parented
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

	-- Whose round it was, said from this client's side. A round nobody took is a draw rather than a
	-- loss: it costs neither of them a point.
	local mine = mySideId()
	local winner = tonumber(payload.roundWinner)
	verdict = if winner == nil then "draw" elseif mine ~= nil and winner == mine then "won" else "lost"
	if clockLabel then
		if clockBase == nil then
			clockBase = clockLabel.TextColor3 -- the authored colour, to hand back at the next countdown
		end
		clockLabel.TextColor3 = VERDICT_COLOR[verdict] or clockLabel.TextColor3
		UIAnim.punch(clockLabel, VERDICT_PUNCH)
	end
	paintClock()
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

function SeriesTop.tick()
	syncFromScene()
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
