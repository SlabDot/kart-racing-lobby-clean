--@title: InGameHud.RaceInfo
--[[@description:
	The status-readout sections of the InGameHUD: the top "Tier and Lap" block (lap counter + race
	clock) and the right-side "Mini Leaderboard", which is two boards — the per-racer `FFA` podium
	(Top1/Top2/Top3 plus a "You" row) and a `Team` board of one row per side, picked by the karts' own
	TeamId. Fed by RoundPhase / LapUpdated / RacePositions, scoped to the local player's match; live
	speed comes off each kart rather than off a broadcast.
]]

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Network = require(ReplicatedStorage.Scripts.Network)
local Enums = require(ReplicatedStorage.Scripts.Enums)
local RoundConfig = require(ReplicatedStorage.Config.RoundConfig)
local MatchScene = Import("Scripts/MatchScene")
local RankConfig = Import("Config/RankConfig")
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local UIAnim = Import("UIAnim")
local HudScale = Import("HudScale")
local LapDisplay = Import("LapDisplay")
local DisplayName = Import("Scripts/DisplayName")
local TeamBoard = require(script.Parent.TeamBoard)
local SeriesTop = require(script.Parent.SeriesTop)
local TrackProgress = require(script.Parent.TrackProgress)
local Loop = Import("Loop")
local PlayerState = Import("PlayerState")

local RaceInfo = {}

-- The board's own scale binding (see bind()). Its size for EVERY device is authored — the frame is
-- Width-dominant, so its footprint is already the same fraction of a phone and a 4K monitor; making it
-- bigger there is a Studio edit, not a number here, and it is the only one that shows in Edit mode.
-- This is the touch layout's share on top of it, where the screen is smallest and held furthest away.
local BOARD_SCALE = 1
local BOARD_TOUCH = 1.1

local GOLD = Color3.fromRGB(240, 200, 80)
local WHITE = Color3.fromRGB(255, 255, 255)
-- THE CLOCK'S HEAT RAMP, and it has three stops rather than two on purpose. A straight lerp from the
-- resting colour to red passes through pink (from white) or through grey (from the old cyan), and both
-- read as a UI fault rather than as time running out. Amber in the middle is what makes it read as
-- HEAT -- and it lands the ramp so the back half of the warning window is the part that goes red.
--
-- Rest is WHITE, the same white the lap counter carries, so the two halves of this block read as one
-- readout instead of a blue number next to a white one.
local CLOCK_REST = Color3.fromRGB(255, 255, 255)
local CLOCK_WARM = Color3.fromRGB(255, 176, 32)
local CLOCK_HOT = Color3.fromRGB(255, 58, 48)
-- The authored label ships a blue UIGradient. A gradient MULTIPLIES the fill, so leaving it up means
-- the ramp above never actually shows -- white comes out blue and the red comes out muddy. Flattened
-- to white at rest and only handed back to the OVERTIME gradient, which is meant to be seen.
local TIMER_FLAT = ColorSequence.new(Color3.new(1, 1, 1))

local player = Players.LocalPlayer

local ctx: any
-- One label each, not a block with a Shadow twin: the art carries its own `UIShadow`.
local lapLabel: TextLabel? = nil
local timerLabel: TextLabel? = nil
-- Authored over the lap counter, same slot: sudden death shows it INSTEAD of the lap.
local overtimeLabel: TextLabel? = nil
local adminWarnLabel: TextLabel? = nil
local lapStroke: UIStroke? = nil
local timerStroke: UIStroke? = nil
local timerGradient: UIGradient? = nil
local overtimeGradient: UIGradient? = nil
local lapStrokeBase, timerStrokeBase = WHITE, WHITE
local sweepLap: () -> () = function() end
local sweepTimer: () -> () = function() end

local phase: string? = nil
local racingStartedAt: number? = nil
-- BEFORE THE FLAG. The lap counter is hidden and the clock shows the PHASE's own countdown instead of
-- the race length: "LAP 0" is a readout of nothing, and the only number that matters on the grid is
-- how long is left to change your abilities. `preRace` is the whole gate, so the two halves can never
-- disagree about which race this is.
local preRace = false
local phaseEndsAt: number? = nil
local raceDuration = RoundConfig.RaceDuration
local overtime = false
local lastOrder: { any } = {}

local myLap = 0 -- kept so the panel can repaint itself without waiting for the next LapUpdated
-- The goal this race ends at (a series round), so the counter reads "1/2 Laps". nil in a plain
-- time race, where there is no goal to count towards.
local lapGoal: number? = nil
local lastShownSecond: number? = nil
local urgentArmed = false -- so ENTERING the warning window gets its own beat, not just another tick
local lastRankOf: { [number]: number } = {} -- userId -> rank at the previous broadcast
-- Whose row is gilded and whose overtakes flash: ours while racing, the watched racer's while spectating.
local highlightId = player.UserId
local lastBoardKey = "" -- rebuild the rows only when the standings actually moved (spectate polls at 10Hz)

local function setText(label: TextLabel?, text: string)
	if label then label.Text = text end
end

-- HOW FAR INTO THE TOPBAR THE LAP BLOCK SITS. Its container (MatchTop) is ScreenInsets.None, so the
-- block MAY overlap the Roblox topbar — the strip's middle is empty, which is why it was moved there —
-- but sitting flush against the very top reads as falling off the screen. Half the topbar is the gap.
--
-- Read from the ENGINE, every time, never baked in: the topbar is a pixel height that varies with the
-- device and its pixel density (measured 58px here; it is not the 36 an older client had), so a
-- constant would be "half" on exactly one machine. A Scale would be worse — 29px on a desktop and 5px
-- on a phone is not half of anything.
--
-- It is applied to a full-bleed WRAPPER's UIPadding rather than to the block's own Position, which is
-- the difference between padding a container and repositioning an authored widget (docs/responsive-ui
-- forbids the latter, and UIAnim would fight it anyway — the section entrance captures a home Position
-- on first use and springs back to it, so a later write here would be undone by the next race).
local TOP_PAD_FRACTION = 0.5
local topPad: UIPadding? = nil

local function topbarHeight(): number
	-- TopbarInset is the topbar's own rect; GetGuiInset is the whole reserved strip (topbar plus the
	-- device safe area). Take the larger: on a notched phone the safe area is the part that would
	-- actually clip the block, and in Studio Edit both read 0, which correctly yields no padding.
	local ok, rect = pcall(function()
		return GuiService.TopbarInset
	end)
	local bar = if ok and typeof(rect) == "Rect" then rect.Height else 0
	local gui = GuiService:GetGuiInset().Y
	return math.max(bar, gui, 0)
end

local function applyTopPad()
	if topPad then
		topPad.PaddingTop = UDim.new(0, math.round(topbarHeight() * TOP_PAD_FRACTION))
	end
end

-- Rotation is the one property nothing else here writes and no layout fights, so it carries every
-- "react" beat: kick to `degrees`, spring square.
local function swing(node: GuiObject, degrees: number, preset: { number })
	UIAnim.reseat(node, "Rotation")
	node.Rotation = degrees
	UIAnim.springTo(node, { Rotation = 0 }, preset)
end

local function strokeFlash(stroke: UIStroke?, base: Color3, color: Color3)
	if not stroke then
		return
	end
	UIAnim.reseat(stroke, "Color")
	stroke.Color = color
	UIAnim.springTo(stroke, { Color = base }, { 1, 3.2 })
end

local function fmtClock(seconds: number): string
	if seconds >= 60 then
		return string.format("%d:%02d Left!", seconds // 60, seconds % 60)
	end
	return string.format("%ds Left!", seconds)
end

-- SPECTATE — a watcher receives none of this match's remotes (they drive participant-only UI), so the
-- same three readouts are rebuilt from what replicates instead: the racer's kart attributes (Lap,
-- Place, stamped by LapTracker) and the scene folder's race clock (stamped by Match.phase).
local function watchedKart(): (Model?, string?)
	local uid = MatchLayer.spectatedOwner(player)
	if not uid then
		return nil, nil
	end
	local matchId = MatchLayer.viewLayer(player)
	return MatchScene.findByOwner(uid), (if matchId ~= "" then matchId else nil)
end

local CLOCK_PRESET = { 0.7, 4.4 }
local CLOCK_TILT = 3

local overtimeShown: boolean? = nil
local adminWarnShown: boolean? = nil

-- The lap counter and the OVERTIME word share one slot in the art, so exactly one is ever enabled.
-- ONE OWNER for the lap counter's visibility, because two things hide it and they overlap: sudden
-- death shows OVERTIME in the same slot, and every phase before Racing has no lap to show yet.
-- Writing Visible from either alone is how one of them turns it back on over the other.
local function applyReadoutVisible()
	-- Neither readout shows under the series plate: it carries both sides' laps and its own clock.
	local plate = SeriesTop.active()
	if lapLabel then
		local on = not overtimeShown and not preRace and not plate
		if lapLabel.Visible ~= on then
			lapLabel.Visible = on
		end
	end
	if timerLabel and timerLabel.Visible == plate then
		timerLabel.Visible = not plate
	end
	-- Under the plate, overtime is the plate's to say (SeriesTop.paintClock).
	if overtimeLabel then
		local on = overtimeShown == true and not plate
		if overtimeLabel.Visible ~= on then
			overtimeLabel.Visible = on
		end
	end
end

-- A START-LINE beat, not a HUD element: it rides the 3-2-1 and the GO flash, then leaves. Held up all
-- race it just sits over the lap counter repeating what the player already chose.
local GO_HOLD = 1.6
local adminWarnUntil: number? = nil

local function adminWarnWindow(): boolean
	if phase == Enums.Phase.Countdown then
		return true
	end
	return adminWarnUntil ~= nil and os.clock() < adminWarnUntil
end

-- Authored Visible = true, so it must be turned OFF here: left to the art it reads "Ranked Race" over
-- every casual race too.
local function showAdminWarning(on: boolean)
	if adminWarnShown == on then
		return
	end
	adminWarnShown = on
	if adminWarnLabel then
		adminWarnLabel.Visible = on
	end
end

-- Idempotent: the spectate path re-asserts this at 10Hz and must not re-punch on every poll.
local function showOvertime(on: boolean)
	if overtimeShown == on then
		return
	end
	overtimeShown = on
	applyReadoutVisible()
	-- The clock borrows the OVERTIME word's own gradient for the duration, so the pair reads as one
	-- readout instead of a red word above a grey timer.
	local gradient = if on and overtimeGradient then overtimeGradient.Color else TIMER_FLAT
	if timerGradient then
		timerGradient.Color = gradient
	end
	if overtimeLabel and overtimeLabel.Visible then
		UIAnim.punch(overtimeLabel, 1.4)
		swing(overtimeLabel, -CLOCK_TILT * 1.6, CLOCK_PRESET)
	end
end

-- 0 = rest, 1 = out of time. Amber owns the first half of the ramp and red the second, so the number
-- warms up long before it starts shouting.
local function heatColor(heat: number): Color3
	if heat <= 0.5 then
		return CLOCK_REST:Lerp(CLOCK_WARM, heat * 2)
	end
	return CLOCK_WARM:Lerp(CLOCK_HOT, (heat - 0.5) * 2)
end

-- Sudden death has no visible clock (its cap is hidden); the slot states the rule instead.
local NEXT_LAP_TEXT = "NEXT LAP WINS"

local function paintClock(seconds: number)
	if overtime then
		setText(timerLabel, NEXT_LAP_TEXT)
		return
	end
	setText(timerLabel, fmtClock(seconds))
	local warnAt = RoundConfig.WarningEffectStartingTime
	local urgent = seconds <= warnAt
	-- Overtime is pinned at full heat: every second of it is the last one.
	local heat = if overtime then 1 elseif urgent then 1 - math.clamp(seconds / math.max(warnAt, 1), 0, 1) else 0
	if timerLabel then
		-- Ramps toward the warning colour as the window closes, instead of flipping between two
		-- colours on even seconds -- that read as a glitch rather than as time running out.
		-- In overtime the borrowed red gradient IS the warning, and tinting it warning-red on top
		-- multiplies into mud, so the fill goes back to white and lets the gradient carry it.
		timerLabel.TextColor3 = if overtime then WHITE else heatColor(heat)
	end
	-- The outline rides the same ramp, a little behind the fill, so the word thickens into the warning
	-- rather than only changing hue. Written every tick, which is why the beat below tilts the label
	-- instead of flashing this stroke -- a spring here would be overwritten on the next poll.
	if timerStroke then
		timerStroke.Color = if overtime then timerStrokeBase else timerStrokeBase:Lerp(CLOCK_HOT, heat * 0.75)
	end
	if not urgent then
		urgentArmed = false
	end
	-- A heartbeat on each whole second of the warning window: renderClock runs at 10Hz, so gate the
	-- punch on the DISPLAYED second changing rather than on elapsed time.
	if urgent and seconds ~= lastShownSecond and timerLabel then
		local arriving = not urgentArmed -- crossing INTO the window, worth more than another tick
		urgentArmed = true
		if arriving then
			sweepTimer()
		end
		-- The beat gets harder as the clock runs down: barely there at the top of the window,
		-- unmissable on the last few seconds.
		UIAnim.punch(timerLabel, if arriving then 1.45 else 1.10 + heat * 0.22)
		-- Alternating direction, so consecutive beats read as a tick-tock rather than blurring into
		-- one continuous throb.
		swing(timerLabel, (if seconds % 2 == 0 then 1 else -1) * CLOCK_TILT * (0.35 + heat), CLOCK_PRESET)
	end
	lastShownSecond = seconds
end

-- Spectating asks about the WATCHED match, racing about our own. Not via watchedKart(): that resolves
-- the kart model too, and this runs at 10Hz whether or not anyone is spectating.
local function rankedNow(): boolean
	local viewed = MatchLayer.viewLayer(player)
	local id = if viewed ~= "" then viewed else player:GetAttribute("MatchId")
	local scene = MatchScene.scene(if typeof(id) == "string" then id else nil)
	local mode = scene and scene:GetAttribute("Mode")
	return RankConfig.isRanked(if typeof(mode) == "string" then mode else nil)
end

local function renderClock()
	showAdminWarning(adminWarnWindow() and rankedNow())
	applyReadoutVisible()
	-- Plainly, with none of paintClock's urgency beats: a selection timer running out is not the race
	-- ending, and a HUD that flashes red at someone reading ability cards is telling them the wrong
	-- thing. Ahead of the spectate branch because there is no RaceEndsAt to read yet either.
	if preRace then
		local left = if phaseEndsAt then math.max(0, math.ceil(phaseEndsAt - os.clock())) else nil
		setText(timerLabel, if left then fmtClock(left) else fmtClock(raceDuration))
		return
	end
	local _, watchedMatch = watchedKart()
	if watchedMatch then
		local scene = MatchScene.scene(watchedMatch)
		local endsAt = scene and scene:GetAttribute("RaceEndsAt")
		overtime = scene ~= nil and scene:GetAttribute("Overtime") == true
		showOvertime(overtime)
		if overtime or type(endsAt) == "number" then
			paintClock(if overtime then 0 else math.max(0, math.ceil(endsAt - workspace:GetServerTimeNow())))
		end
		return
	end
	if phase == Enums.Phase.Racing and racingStartedAt then
		paintClock(math.ceil(math.max(0, raceDuration - (os.clock() - racingStartedAt))))
	end
end

-- LEADERBOARD ---------------------------------------------------------------

-- A racer is always in this server, so the display name comes from the Player object; anything that
-- isn't (a debug bot) keeps the authored placeholder art and shows the one name its kart carries.
-- The avatar id is NOT the row's userId: an AI racer owns a negative one, and the account its name and
-- face come from is stamped on its kart. nil = draw no avatar at all (see paintSlot — a slot is
-- reused, so "no avatar" has to be said explicitly).
local function selfName(display: string): string
	return `{display} (You)`
end

local function identityFor(entry: any): (number?, string)
	local userId = tonumber(entry.userId)
	local p = if userId then Players:GetPlayerByUserId(userId) else nil
	if p then
		return userId, p.DisplayName
	end
	local kart = if userId then MatchScene.findByOwner(userId) else nil
	local display = DisplayName.forKart(kart)
	local avatarId = if kart then DisplayName.avatarIdFor(kart) else 0
	return (if avatarId > 0 then avatarId else nil), display or tostring(entry.name or "?")
end

-- The art ships TWO boards under MiniLeaderboard and the match picks one: `FFA` is the per-racer board
-- below, `Team` is one row per side (see the team section). Nothing here creates or destroys a row.
--
-- The FFA board is four AUTHORED slots, not a generated list: the podium (Top1..Top3), plus a "You" row
-- that always carries the racer being watched — on the podium or not, and pinned last by its LayoutOrder.
type Slot = {
	row: Frame,
	background: ImageLabel?,
	holder: GuiObject?,
	avatar: ImageLabel?,
	placement: TextLabel?,
	name: TextLabel?,
	laps: TextLabel?,
	speed: TextLabel?,
	tint: Color3, -- the Background's authored ImageColor3, so a wash can spring back to the art
	shown: boolean, -- tracked rather than read off row.Visible, which stays true through the exit fade
	userId: number?,
	kart: Model?,
	rank: number?,
}

local podium: { Slot } = {}
local youSlot: Slot? = nil
local ffaRoot: GuiObject? = nil
local teamRoot: GuiObject? = nil

local GAIN = Color3.fromRGB(120, 255, 160)
local LOSS = Color3.fromRGB(255, 120, 120)

-- Speed is read off the kart, never off a broadcast: Own/RemoteKartView publish it as a LOCAL `Speed`
-- attribute on every kart this client renders (the server stopped replicating it — it was the recv
-- hog). 1 stud/s reads as 1 km/h here, the same convention the speedometer uses. Text only — the
-- readout keeps its authored colour.
local function renderSpeed(slot: Slot)
	local label = slot.speed
	if not label then
		return
	end
	if not (slot.kart and slot.kart.Parent) then
		slot.kart = if slot.userId then MatchScene.findByOwner(slot.userId) else nil
	end
	local attr = slot.kart and slot.kart:GetAttribute("Speed")
	local speed = if typeof(attr) == "number" then math.abs(attr) else 0
	label.Text = `{math.round(speed)}kmh`
end

-- A slot changing hands is the board's one real beat, so the ROW reacts, not just the text in it: it
-- kicks and swings square from the direction the new occupant came FROM (from above if they climbed into
-- the slot, from below if they fell into it) while its contents cascade in behind it a beat later, over
-- a colour wash and a rim flash in the same gain/loss colour.
-- The rows sit under Content's UIListLayout, which OWNS their Position — so nothing here writes one.
-- Direction is carried by the contents (absolutely positioned inside their row, so still free to travel)
-- and by the row's tilt; the row itself deals only in scale, rotation and fade, none of which the layout
-- fights. Scale does reflow the list, which is why the kick is small and the settle quick.
local SWAP_TRAVEL = 17 -- how far the CONTENTS fly on a handover; the row itself never moves
local CONTENT_TRAVEL = 18
local SWAP_STAGGER = 0.05
local ROW_PRESET = { 0.68, 3.9 }
local CONTENT_PRESET = { 0.75, 4.6 }
local ROW_TILT = 2.5 -- degrees; rotation never changes AbsoluteSize, so it cannot reflow the list
local SWAP_SCALE = 1.07
local APPEAR_SCALE = 0.88
local APPEAR_FADE = 0.28
local EXIT_FADE = 0.16
local WASH_HOLD = 0.12

local function contentOf(slot: Slot): { GuiObject }
	local nodes: { GuiObject } = {}
	for _, node in { slot.holder, slot.name, slot.laps, slot.speed } do
		if node then
			table.insert(nodes, node)
		end
	end
	return nodes
end

-- skipFade throughout: the section entrance fades this whole subtree, and two writers on one
-- transparency leave whichever loses parked at the other's value. The travel carries these on its own.
local function cascade(slot: Slot, dy: number, lead: number)
	for i, node in contentOf(slot) do
		UIAnim.slideIn(node, Vector2.new(0, dy), {
			delay = lead + (i - 1) * SWAP_STAGGER,
			preset = CONTENT_PRESET,
			skipFade = true,
		})
	end
end

local function tiltIn(row: GuiObject, degrees: number)
	swing(row, degrees, ROW_PRESET)
end

local function playSwap(slot: Slot, climbed: boolean)
	local color = if climbed then GAIN else LOSS
	UIAnim.punch(slot.row, SWAP_SCALE, ROW_PRESET)
	tiltIn(slot.row, if climbed then -ROW_TILT else ROW_TILT)
	cascade(slot, if climbed then SWAP_TRAVEL else -SWAP_TRAVEL, SWAP_STAGGER)

	local bg = slot.background
	if bg then
		bg.ImageColor3 = slot.tint:Lerp(color, 0.65)
		task.delay(WASH_HOLD, function()
			if bg.Parent then
				UIAnim.springTo(bg, { ImageColor3 = slot.tint }, { 1, 2.6 })
			end
		end)
	end
end

-- A slot filling from empty — race start, or the You row arriving once you drop off the podium. The row
-- swings up out of nothing rather than deals in off an edge (the layout owns where it lands); `delay`
-- staggers the podium so the board assembles top-down.
local function playAppear(slot: Slot, delay: number)
	local row = slot.row
	row.Visible = true
	local function arrive()
		if not row.Parent or not row.Visible then
			return
		end
		UIAnim.fadeTree(row, 0, APPEAR_FADE)
		UIAnim.punch(row, APPEAR_SCALE, ROW_PRESET)
		tiltIn(row, ROW_TILT)
	end
	if delay > 0 then
		UIAnim.fadeTree(row, 1, 0) -- hidden from this frame, so it doesn't sit lit waiting its turn
		task.delay(delay, arrive)
	else
		arrive()
	end
	cascade(slot, CONTENT_TRAVEL, delay + SWAP_STAGGER)
end

-- Same occupant, new rank: nothing changed hands, so the panel stays put and only reacts — a kick and
-- a colour wash. Kept to the watched racer's row; every row reacting to every shuffle is just noise.
local function reactToRank(slot: Slot, climbed: boolean)
	local color = if climbed then GAIN else LOSS
	UIAnim.punch(slot.row, 1.06)
	if slot.holder then
		UIAnim.punch(slot.holder, 1.22)
	end
	local bg = slot.background
	if bg then
		bg.ImageColor3 = slot.tint:Lerp(color, 0.5)
		task.delay(WASH_HOLD, function()
			if bg.Parent then
				UIAnim.springTo(bg, { ImageColor3 = slot.tint }, { 1, 2.6 })
			end
		end)
	end
	local badge = slot.placement
	if badge then
		badge.TextColor3 = if climbed then GAIN else LOSS
		UIAnim.springTo(badge, { TextColor3 = WHITE }, { 1, 3.2 })
	end
end

-- The row fades out where it stands and only then leaves the layout — hiding it first would snap the
-- rows below up while it was still on screen. A playAppear landing mid-exit bumps the animation
-- generation, so the pending hide is abandoned rather than blanking a slot that just refilled.
local function clearSlot(slot: Slot)
	slot.userId, slot.kart, slot.rank = nil, nil, nil
	if not slot.shown then
		return
	end
	slot.shown = false
	local row = slot.row
	UIAnim.fadeTree(row, 1, EXIT_FADE, function()
		row.Visible = false
		UIAnim.clearFade(row)
	end)
end

local function paintSlot(slot: Slot, entry: any?, rank: number, appearDelay: number?)
	if not entry then
		clearSlot(slot)
		return
	end
	local appearing = not slot.shown
	slot.shown = true

	local userId = tonumber(entry.userId)
	local avatarId, display = identityFor(entry)
	local prevRank = if userId then lastRankOf[userId] else nil
	local changedHands = slot.userId ~= nil and slot.userId ~= userId

	if slot.name then
		slot.name.Text = if userId == player.UserId then selfName(display) else display
	end
	if slot.laps then
		local n = LapDisplay.count(entry.lap)
		slot.laps.Text = `{n} {LapDisplay.word(n)}`
	end
	if slot.placement then
		slot.placement.Text = `#{rank}`
	end
	if slot.avatar then
		-- A headshot is square; the authored slot is not, so Fit rather than the art's Stretch.
		-- Written on EVERY paint, blank included: a slot changes hands, and skipping the write left the
		-- previous occupant's face behind — which is what an AI racer with no account inherited.
		slot.avatar.ScaleType = Enum.ScaleType.Fit
		slot.avatar.Image = if avatarId then `rbxthumb://type=AvatarHeadShot&id={avatarId}&w=150&h=150` else ""
	end

	slot.userId = userId
	slot.kart = if userId then MatchScene.findByOwner(userId) else nil
	renderSpeed(slot)

	if appearing then
		playAppear(slot, appearDelay or 0)
	elseif changedHands then
		playSwap(slot, prevRank == nil or prevRank > rank)
	elseif slot.rank and slot.rank ~= rank and userId == highlightId then
		reactToRank(slot, rank < slot.rank)
	end
	slot.rank = rank
end

local PODIUM_STAGGER = 0.07

local function renderFFA(order: { any })
	local you: any, youRank = nil, 0
	for i, entry in order do
		if tonumber(entry.userId) == highlightId then
			you, youRank = entry, i
			break
		end
	end

	for i, slot in podium do
		paintSlot(slot, order[i], i, (i - 1) * PODIUM_STAGGER)
	end
	if youSlot then
		-- The You row is the answer to "where am I", so it only exists while that isn't already on the
		-- board: on the podium you ARE one of the top three, and a second copy of your own row is noise.
		paintSlot(youSlot, if youRank > #podium then you else nil, youRank, #podium * PODIUM_STAGGER)
	end
end

local function renderLeaderboard()
	local order = lastOrder
	local useTeams = TeamBoard.wanted(order)
	if ffaRoot then
		ffaRoot.Visible = not useTeams
	end
	if teamRoot then
		teamRoot.Visible = useTeams
	end

	if useTeams then
		TeamBoard.render(order, highlightId)
	else
		renderFFA(order)
	end

	-- Ranks are remembered for the WHOLE field, not just the four on show: a racer climbing from 7th to
	-- 3rd has to arrive on the podium as a climb, and their last rank was never on a slot.
	for i, entry in order do
		local userId = tonumber(entry.userId)
		if userId then
			lastRankOf[userId] = i
		end
	end
end

-- Standings for a match we're only watching: LapTracker stamps Place/Lap on each kart for exactly this
-- (the Tab board reads the same), so the rows come off the scene rather than off a broadcast.
local function spectateOrder(matchId: string): { any }
	local out: { any } = {}
	local kf = MatchScene.kartsFolder(matchId)
	if not kf then
		return out
	end
	for _, k in kf:GetChildren() do
		local uid = if k:IsA("Model") then k:GetAttribute("OwnerUserId") else nil
		if typeof(uid) == "number" then
			table.insert(out, {
				userId = uid,
				name = DisplayName.forKart(k) or "Racer",
				lap = k:GetAttribute("Lap"),
				-- What the side is actually SCORED on: raw laps for an even field, multiplied for an
				-- outnumbered one (Match banks it, TeamBoard sums it).
				score = k:GetAttribute("LapScore"),
				team = k:GetAttribute("TeamId"),
				place = tonumber(k:GetAttribute("Place")),
			})
		end
	end
	table.sort(out, function(a, b)
		local pa = a.place or math.huge
		local pb = b.place or math.huge
		if pa ~= pb then
			return pa < pb
		end
		return a.userId < b.userId -- a stable tiebreak, so ungraded rows don't shuffle every poll
	end)
	return out
end

-- Polled (10Hz) rather than event-driven: nothing tells a spectator that a lap landed. Cheap because
-- the repaint is gated on the standings actually moving.
local function spectateRepaint()
	local kart, matchId = watchedKart()
	if not matchId then
		if highlightId ~= player.UserId then
			highlightId = player.UserId
			lastBoardKey = ""
		end
		return
	end
	highlightId = MatchLayer.spectatedOwner(player) or player.UserId
	setText(lapLabel, LapDisplay.counter(LapDisplay.goalCount(kart, kart and kart:GetAttribute("Lap")),
		tonumber(kart and kart:GetAttribute("SideLapGoal"))))

	local order = spectateOrder(matchId)
	local parts: { string } = { tostring(highlightId) } -- cycling targets inside one match moves the You row
	for _, e in order do
		table.insert(parts, `{e.userId}:{e.place or 0}:{e.lap or 0}`)
	end
	local key = table.concat(parts, "|")
	if key ~= lastBoardKey then
		lastBoardKey = key
		lastOrder = order
		renderLeaderboard()
	end
end

-- EVENTS --------------------------------------------------------------------

-- Repaint every readout from what is known right now, colours included. These panels are hidden
-- between races, never unloaded, so this is what stops a new one opening on the last one's lap count
-- and a clock still red from its final seconds. Safe mid-race: it renders live state rather than
-- blanking, so a section that comes back (the garage closing over training) is correct immediately.
-- The green-light beat: the two readouts deal in from above, clock behind lap, when the race actually
-- starts. The section's own entrance runs when the kart is picked up, which is a different (and much
-- earlier) moment than GO.
local START_DROP = 26
local START_STAGGER = 0.08

local function dealIn()
	for i, label in { lapLabel, timerLabel } do
		local delay = (i - 1) * START_STAGGER
		-- skipFade: the section entrance owns this subtree's transparency, and two writers on one
		-- fade leave whichever loses parked at the other's value.
		UIAnim.slideIn(label, Vector2.new(0, START_DROP), { delay = delay, preset = CLOCK_PRESET, skipFade = true })
		task.delay(delay, function()
			if label.Parent then
				UIAnim.punch(label, 1.14)
			end
		end)
	end
end

-- Both asked by the HUD when it decides its sections: `wanted` deals the series plate (an ordinary race
-- has no points to show), `active` stands the mini leaderboard down for the whole of a series, plate on
-- screen or not -- a board that came back between rounds would be a second, disagreeing one.
function RaceInfo.seriesWanted(): boolean
	return SeriesTop.wanted()
end

function RaceInfo.seriesActive(): boolean
	return SeriesTop.active()
end

function RaceInfo.onSeriesWantedChanged(fn: () -> ())
	SeriesTop.onWantedChanged(fn)
end

function RaceInfo.reset()
	showOvertime(overtime)
	SeriesTop.repaint() -- the plate is one of the sections this resets, points and faces included
	showAdminWarning(false)
	setText(lapLabel, LapDisplay.counter(LapDisplay.goalCount(MatchScene.findByOwner(player.UserId), myLap), lapGoal))
	if lapLabel then
		lapLabel.TextColor3 = WHITE
		swing(lapLabel, 0, CLOCK_PRESET) -- an interrupted beat can leave a label parked off-square
	end
	if timerLabel then
		timerLabel.TextColor3 = CLOCK_REST
		swing(timerLabel, 0, CLOCK_PRESET)
	end
	if timerStroke then
		timerStroke.Color = timerStrokeBase
	end
	lastShownSecond = nil
	urgentArmed = false
	applyReadoutVisible()
	if (phase == Enums.Phase.Racing and racingStartedAt) or preRace then
		renderClock()
	else
		setText(timerLabel, fmtClock(raceDuration))
	end
	renderLeaderboard()
end

local function onRoundPhase(payload: any)
	if type(payload) ~= "table" then return end
	local wasCountdown = phase == Enums.Phase.Countdown
	phase = payload.phase
	lapGoal = tonumber(payload.data and payload.data.lapGoal)
	-- Before anything below reads SeriesTop.active(): this packet is what raises and lowers the plate.
	SeriesTop.onPhase(payload)
	TrackProgress.onPhase(phase)
	-- Any phase edge clears the reaction memory, so a fresh race can't flash an "overtake" off ranks
	-- carried over from the last one.
	lastRankOf = {}
	TeamBoard.reset()
	overtime = false
	-- EVERY phase before Racing, not just Selection: Loading and Countdown have no lap to show either,
	-- and their own clocks are what is actually happening. Selection is the one that matters -- it is
	-- the time left to change abilities -- but the rule is the same for all of them, so there is no
	-- phase that can fall between the two behaviours.
	preRace = phase == Enums.Phase.Voting or phase == Enums.Phase.Selection
		or phase == Enums.Phase.Loading or phase == Enums.Phase.Countdown
	local phaseTime = tonumber(payload.duration)
	-- A resync mid-phase sends what is LEFT rather than the full length (Match's RoundPhaseSyncRequest),
	-- so this is right for a player who joined the picker late as well.
	phaseEndsAt = if preRace and phaseTime and phaseTime > 0 then os.clock() + phaseTime else nil
	if phase == Enums.Phase.Racing then
		raceDuration = tonumber(payload.duration) or RoundConfig.RaceDuration
		racingStartedAt = os.clock()
		-- Only off the countdown edge: sudden death restarts racingStartedAt, and the banner must not
		-- come back for it.
		adminWarnUntil = if wasCountdown then os.clock() + GO_HOLD else nil
	else
		-- Every other phase is a clean slate — Loading especially, which is the beat the panel flies in
		-- on, and which used to leave the lap and the clock exactly as the previous race left them.
		racingStartedAt = nil
		adminWarnUntil = nil
		myLap = 0
	end
	lastOrder = {}
	RaceInfo.reset()
	if phase == Enums.Phase.Racing then
		dealIn()
	end
end

-- Also called off RacePositions: in a team race a team-mate's lap moves the counter too.
local function paintLap()
	local text = LapDisplay.counter(LapDisplay.goalCount(MatchScene.findByOwner(player.UserId), myLap), lapGoal)
	local changed = lapLabel ~= nil and lapLabel.Text ~= text
	setText(lapLabel, text)
	if changed and lapLabel then
		-- Completing a lap is the single biggest beat in a race and it used to be a text swap. Punch
		-- the counter, ramp fill and outline through gold, swing it square and pass a light over the
		-- new number so the change is unmissable even in peripheral vision.
		UIAnim.punch(lapLabel, 1.3)
		lapLabel.TextColor3 = GOLD
		UIAnim.springTo(lapLabel, { TextColor3 = WHITE }, { 1, 3.2 })
		strokeFlash(lapStroke, lapStrokeBase, GOLD)
		swing(lapLabel, -CLOCK_TILT, CLOCK_PRESET)
		sweepLap()
	end
end

local function onLapUpdated(payload: any)
	if type(payload) ~= "table" or payload.userId ~= player.UserId then return end
	myLap = payload.lap
	paintLap()
end

local function onOvertime()
	overtime = true
	showOvertime(true)
	renderClock()
	if timerLabel then
		UIAnim.punch(timerLabel, 1.5)
		swing(timerLabel, CLOCK_TILT * 1.6, CLOCK_PRESET)
	end
end

local function onRacePositions(payload: any)
	if type(payload) ~= "table" or type(payload.order) ~= "table" then return end
	-- The broadcast is the ORDER only. Name and lap come off the kart, exactly as spectateOrder builds
	-- them, so the racing and spectating boards read one source.
	local out: { any } = {}
	for _, userId in payload.order do
		local kart = MatchScene.findByOwner(userId)
		table.insert(out, {
			userId = userId,
			name = DisplayName.forKart(kart),
			lap = kart and kart:GetAttribute("Lap"),
			score = kart and kart:GetAttribute("LapScore"),
			team = kart and kart:GetAttribute("TeamId"),
		})
	end
	lastOrder = out
	renderLeaderboard()
	if lapGoal and phase == Enums.Phase.Racing then
		paintLap()
	end
end

function RaceInfo.mount(context: any)
	ctx = context
	SeriesTop.mount(ctx.find)

	local tierLap = ctx.find("RaceInfoHud")
	if tierLap then
		lapLabel = tierLap:FindFirstChild("Lap") :: TextLabel?
		timerLabel = tierLap:FindFirstChild("Timer") :: TextLabel?
		overtimeLabel = tierLap:FindFirstChild("Overtime") :: TextLabel?
		adminWarnLabel = tierLap:FindFirstChild("AdminWarning") :: TextLabel?
		timerGradient = timerLabel and timerLabel:FindFirstChildOfClass("UIGradient")
		overtimeGradient = overtimeLabel and overtimeLabel:FindFirstChildOfClass("UIGradient")
		showOvertime(false)
		showAdminWarning(false)
		lapStroke = lapLabel and lapLabel:FindFirstChildOfClass("UIStroke")
		timerStroke = timerLabel and timerLabel:FindFirstChildOfClass("UIStroke")
		lapStrokeBase = if lapStroke then lapStroke.Color else WHITE
		timerStrokeBase = if timerStroke then timerStroke.Color else WHITE
		-- gleam rather than shine: both labels carry their OWN authored gradient, and sliding that
		-- would read as the readout changing colour. ON_DEMAND parks the looping sweep out of reach —
		-- these fire only on the beats that earn one (a lap landing, the clock going critical).
		local ON_DEMAND = 1e6
		local _, lapNow = UIAnim.gleam(lapLabel, { gap = ON_DEMAND, delay = ON_DEMAND, sweep = 0.5 })
		local _, timerNow = UIAnim.gleam(timerLabel, { gap = ON_DEMAND, delay = ON_DEMAND, sweep = 0.55 })
		sweepLap, sweepTimer = lapNow, timerNow
		-- The full-bleed wrapper whose padding is the topbar gap. Absent is fine: the block sits flush,
		-- which is what it did before the gap existed.
		local wrapper = tierLap.Parent
		if wrapper and wrapper:IsA("GuiObject") then
			wrapper.Visible = true -- nothing else owns it, so a Studio toggle here hides the block for good
		end
		topPad = if wrapper then wrapper:FindFirstChildOfClass("UIPadding") else nil
		applyTopPad()
	end
	TrackProgress.bind(tierLap)

	local mini = ctx.find("MiniLeaderboard")
	if mini and mini:IsA("GuiObject") then
		-- Both boards live under this frame, so one binding covers the FFA podium and the team rows.
		-- min == max, so this is a FLAT multiplier, never the viewport fit the section comment in
		-- init.luau rules out: the authored size is the size on every device, and this only adds the
		-- touch layout's boost.
		HudScale.attach(mini, { min = BOARD_SCALE, max = BOARD_SCALE, group = "hud", touch = BOARD_TOUCH })
	end
	ffaRoot = mini and mini:FindFirstChild("FFA") :: GuiObject?
	teamRoot = mini and mini:FindFirstChild("Team") :: GuiObject?
	local ffa = ffaRoot
	if ffa then
		local function bind(name: string): Slot?
			local row = ffa:FindFirstChild(name)
			if not (row and row:IsA("Frame")) then
				return nil
			end
			local holder = row:FindFirstChild("PlayerHolder")
			local background = row:FindFirstChild("Background") :: ImageLabel?
			row.Visible = false -- authored lit, with placeholder art in it; every row deals in on real standings
			return {
				row = row,
				background = background,
				holder = holder :: GuiObject?,
				avatar = holder and holder:FindFirstChild("Avatar") :: ImageLabel?,
				placement = holder and holder:FindFirstChild("Placement") :: TextLabel?,
				name = row:FindFirstChild("PlayerName") :: TextLabel?,
				laps = row:FindFirstChild("Laps") :: TextLabel?,
				speed = row:FindFirstChild("Speed") :: TextLabel?, -- podium only; the You row shows none
				tint = if background then background.ImageColor3 else WHITE,
				shown = false,
			}
		end
		table.clear(podium)
		for _, name in { "Top1", "Top2", "Top3" } do
			local slot = bind(name)
			if slot then
				table.insert(podium, slot)
			end
		end
		youSlot = bind("You")
	end

	TeamBoard.bind(teamRoot)

	RaceInfo.reset()
end

function RaceInfo.start()
	-- The topbar is not a constant: it resizes with the device and its pixel density, and Roblox
	-- re-reports it (a phone rotating, a window resized, the client changing it under us). Re-read
	-- rather than cache, so the gap stays half of whatever it is now.
	GuiService:GetPropertyChangedSignal("TopbarInset"):Connect(applyTopPad)
	-- GetGuiInset moves with the viewport too and has no signal of its own to listen to.
	local cam = workspace.CurrentCamera
	if cam then
		cam:GetPropertyChangedSignal("ViewportSize"):Connect(applyTopPad)
	end
	-- Off the loader Start barrier: the match remotes are server-created and may land after boot.
	task.spawn(function()
		Network.onClient("RoundPhase", onRoundPhase)
		Network.onClient("LapUpdated", onLapUpdated)
		Network.onClient("RacePositions", onRacePositions)
		Network.onClient("RaceOvertime", onOvertime)
		Network.onClient("SeriesScore", SeriesTop.onScore)
	end)
	TrackProgress.start()
	-- Parked outside a race: this repaints a HUD that is not on screen, and it used to do so at 10Hz
	-- for the whole session, lobby and training included.
	Loop.every(1 / 10, function()
		renderClock()
		SeriesTop.tick()
		spectateRepaint()
		-- Speed is the one readout no broadcast carries, so it ticks here rather than on a repaint.
		for _, slot in podium do
			if slot.shown then
				renderSpeed(slot)
			end
		end
	end, {
		active = function()
			return PlayerState.isMatch() or PlayerState.get() == PlayerState.Zone.Spectate
		end,
	})
end

return RaceInfo
