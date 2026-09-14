--@title: VotingController
--@author: wharkk
--@date: 06/19/26
--[[@description: Client map-voting UI. Drives the authored MapVoting screen
	(StarterGui.Shared.ModalUI.MapVoting — a flat grid of map tiles plus a Random one) from the OpenVote payload: fills each tile's
	image/name, lays a click button over it to fire CastVote, live-updates per-tile vote tallies as
	badges, and highlights your pick. Registered {show=vote} in the central UI, so it shows only
	while a vote is open. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local Log = require(Shared.Log)

local UI = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("UI"))
local BootGate = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("BootGate"))
local MatchBackdrop = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("MatchBackdrop"))
local Transitions = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("Transitions"))
local UIAnim = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("UIAnim"))
local Loop = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("Loop"))
local TutorialConfig = require(game:GetService("ReplicatedStorage"):WaitForChild("Config"):WaitForChild("TutorialConfig"))
local RoundConfig = require(game:GetService("ReplicatedStorage"):WaitForChild("Config"):WaitForChild("RoundConfig"))
local UiSound = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("UiSound"))
local GamepadNav = require(script.Parent.Parent:WaitForChild("System"):WaitForChild("GamepadNavController"))
local InputGather = require(script.Parent.Parent:WaitForChild("KartController"):WaitForChild("Input"):WaitForChild("InputGather"))

local VotingController = {}

local player = Players.LocalPlayer

local OWNER = "Voting"

type Tile = {
	frame: GuiObject,
	image: ImageLabel?,
	title: TextLabel?,
	shadow: TextLabel?,
	badge: TextLabel,
	candidateId: string?,
	displayName: string?, -- the map's own name, kept so the count can be appended to it
	hovered: boolean?,
	voterScatter: Frame?, -- holder that owns this map's scattered voter avatars
	shownVoters: { [number]: boolean }?, -- uids already on the tile, so only ARRIVALS animate
	picTemplate: GuiObject?, -- the authored PlayerPic, cloned per voter
	scatterYMax: number?, -- lowest avatar CENTRE that still clears the MapName strip
	isShuffle: boolean?, -- the authored Random tile; takes the ballot's Random candidate, never a map
	-- The hard variant's look, authored whole (MapName.Hard + WashState) rather than assembled here:
	-- the name moves above the strip and the strip turns into the HARD MODE tag.
	hardState: GuiObject?,
	hardTitle: TextLabel?,
	wash: GuiObject?,
	winner: GuiObject?, -- authored WINNER! overlay, ships Visible in Studio and is hidden on adopt
	winnerTitle: TextLabel?,
}

local mainFrame: GuiObject? = nil -- MapVoting.Main; animated out at the end of the winner hold
-- Header.Container holds the headline TWICE (Title over Shadow), the usual dual-label convention.
-- The old lookup asked Header for a direct "Title" child, which does not exist -- so titleLabel was
-- always nil and the countdown loop's `and titleLabel` guard silently skipped: the timer has never
-- been on screen. titleHolder is the frame both labels sit in, so a punch moves them together.
local titleHolder: GuiObject? = nil
local titleLabel: TextLabel? = nil
local titleShadow: TextLabel? = nil
local lastShownSecond: number? = nil
local tiles: { Tile } = {}
-- Defined near bind(), which is where the tile builders it needs live — declared up here because
-- onOpenVote calls it, and a local declared below is a global read (nil) from above.
local growTiles: (needed: number) -> ()
local sizeCanvas: (shown: number) -> ()
-- Attention pulse on ONE map tile (the tutorial's). Same rule as the ability picker: point at the
-- authored tile the player is about to click rather than drawing anything over it. Gentle, because
-- the headline countdown beside it is already applying pressure.
local HIGHLIGHT_SCALE = 1.05
local HIGHLIGHT_PERIOD = 0.95
local highlightStop: (() -> ())? = nil

-- True only when the authored MapVoting screen bound; guards Start.
local enabled = false

local handoff -- forward decl: onVoteResolved's fallback fires it before it is defined below
local candidateIds: { string } = {}
local currentVote: string? = nil
local voteEndsAt: number? = nil
local isOpen = false

local GRID_MISSING_GRACE = 6
local missingGridToken: any = nil

-- HANDOFF STATE. Declared up here with the rest of the module state, not down beside onVoteResolved:
-- onOpenVote touches resolvedToken and runs EARLIER in the file, so a local declared below it is a nil
-- global at that point and `nil + 1` throws.
-- The winner is held until Selection is ready, with a floor so a fast map load can't flash it past
-- unread, and a fallback so a match dying between the phases can't strand the grid on screen.
local HANDOFF_FALLBACK = 8
-- The server holds Selection back for VoteRevealTime; match it so the grid is still up for the
-- whole of that beat and comes down as the next screen arrives, not before it.
local MIN_WINNER_HOLD = RoundConfig.VoteRevealTime or 3
local resolvedAt: number? = nil
local resolvedToken = 0

local VOTE_STROKE = Color3.fromRGB(255, 214, 110)
local CLOCK_CALM = Color3.fromRGB(255, 255, 255)
local CLOCK_URGENT = Color3.fromRGB(255, 92, 92)
local URGENT_AT = 5 -- seconds left when the headline reddens and starts ticking

-- One tick per second of the ballot clock, pitched up and louder once it turns urgent.
local TICK_SOUND = "Timer Tick"
local TICK_VOLUME = 0.55
local TICK_URGENT_VOLUME = 0.85
local TICK_URGENT_PITCH = 1.12

-- The authored headline is "CHOOSE MAP!" and it is kept -- the countdown is appended rather than
-- replacing the design's copy. Shadow gets the same string so the two never disagree.
local function setHeadline(seconds: number?)
	local text = if seconds then string.format("CHOOSE MAP!  %ds", seconds) else "CHOOSE MAP!"
	if titleLabel then titleLabel.Text = text end
	if titleShadow then titleShadow.Text = text end
	local urgent = seconds ~= nil and seconds <= URGENT_AT
	if titleLabel then
		titleLabel.TextColor3 = if urgent then CLOCK_URGENT else CLOCK_CALM
	end
	-- Tick on the DISPLAYED second, not elapsed time: the loop below polls 4x a second and would
	-- otherwise punch continuously instead of once a beat.
	local ticked = seconds ~= nil and seconds ~= lastShownSecond
	if urgent and ticked and titleHolder then
		UIAnim.punch(titleHolder, 1.16)
	end
	if ticked then
		UiSound.play(TICK_SOUND, if urgent then TICK_URGENT_VOLUME else TICK_VOLUME, if urgent then TICK_URGENT_PITCH else 1)
	end
	lastShownSecond = seconds
end

-- Hover LIGHTS the map instead of scaling it. The tiles are big picture cards sitting side by side;
-- growing one reads as the layout wobbling, and the art already ships at full brightness so there was
-- nowhere to brighten TO. Resting them dimmed gives hover somewhere to go, and doubles as the
-- selection tell: your pick is the lit one.
local MAP_DIM = Color3.fromRGB(150, 150, 158)
local MAP_LIT = Color3.fromRGB(255, 255, 255)

-- The map's name IS the tally now: "Studs (40%)". The separate "2 votes" badge is gone -- it was a
-- second place to read the same number, on a card that already has a name on it.
local function setTileTitle(t: Tile, suffix: string?)
	local text = (t.displayName or "") .. (suffix or "")
	if t.title then t.title.Text = text end
	if t.shadow then t.shadow.Text = text end
	if t.hardTitle then t.hardTitle.Text = text end
end

local function setTileHard(t: Tile, hard: boolean)
	if t.hardState then t.hardState.Visible = hard end
	if t.wash then t.wash.Visible = hard end
	if t.title then t.title.Visible = not hard end
end

-- The authored overlay says "Winner!" on its own, so the tile's name keeps the tally suffix it had
-- all ballot instead of gaining a second one.
local function setTileWinner(t: Tile, on: boolean)
	if not t.winner then
		return
	end
	t.winner.Visible = on
	if on and t.winnerTitle then
		UIAnim.punch(t.winnerTitle, 1.3)
	end
end

local function paintTileLight(t: Tile, immediate: boolean?)
	if not t.image then
		return
	end
	local lit = t.hovered == true or (currentVote ~= nil and t.candidateId == currentVote)
	local target = if lit then MAP_LIT else MAP_DIM
	if immediate then
		t.image.ImageColor3 = target
	else
		UIAnim.springTo(t.image, { ImageColor3 = target }, { 1, 12 })
	end
end

-- Forward declared: setSelected calls it and is defined first, and without this the name inside
-- setSelected resolves to a GLOBAL rather than to the local declared further down — nil, at the exact
-- moment a player picks a map.
local highlightTile: (candidateId: string?) -> ()

local function setSelected(id: string?)
	if id then
		highlightTile(nil) -- took the hint (or picked another); stop pointing either way
	end
	currentVote = id
	for _, t in tiles do
		paintTileLight(t)
	end
end

local MAX_AVATARS = 10

-- Scatter box (tile-relative) the avatar CENTRES stay inside, so no clone spills off the card.
local SCATTER_X_MIN, SCATTER_X_MAX = 0.16, 0.84
local SCATTER_Y_MIN = 0.18
local SCATTER_Y_MAX = 0.66 -- fallback; per-tile it comes off the authored MapName's top edge
local SCATTER_GAP = 0.02 -- breathing room between the lowest avatar and the name strip
local SCATTER_TILT = 14 -- deg, ± sticker tilt

-- Deterministic spot for a voter: seed only off the userId so a player keeps the SAME spot across
-- tally rebuilds — a voter joining or switching maps never reshuffles everyone already placed.
local function scatterFor(uid: number, yMax: number): (number, number, number)
	local rng = Random.new(uid * 97 + 13)
	local fx, fy, ft = rng:NextNumber(), rng:NextNumber(), rng:NextNumber()
	local yMin = math.min(SCATTER_Y_MIN, yMax)
	return SCATTER_X_MIN + fx * (SCATTER_X_MAX - SCATTER_X_MIN),
		yMin + fy * (yMax - yMin),
		(ft - 0.5) * 2 * SCATTER_TILT
end

-- Avatars draw above the map name (ZIndex 30 vs 5), so the band has to STOP short of it or the
-- stickers bury the name and its vote count. Measured off the authored strip rather than hardcoded,
-- so moving MapName in Studio moves the band with it.
local function scatterFloor(frame: GuiObject, pic: GuiObject): number
	local name = frame:FindFirstChild("MapName")
	if not (name and name:IsA("GuiObject")) then
		return SCATTER_Y_MAX
	end
	local top = name.Position.Y.Scale - name.Size.Y.Scale * name.AnchorPoint.Y
	return math.clamp(top - pic.Size.Y.Scale * 0.5 - SCATTER_GAP, 0.1, SCATTER_Y_MAX)
end

-- Each tile carries an authored PlayerPic (Outer/Inner) — the voter-avatar style. Hide that one and
-- reuse it as a template, scattering clones across the map so a vote reads as players piling onto
-- their pick. A transparent holder fills the tile and owns the scattered clones (easy clear/rebuild).
local function setupVoterScatter(frame: GuiObject): (Frame?, GuiObject?, number?)
	local pic = frame:FindFirstChild("PlayerPic")
	if not (pic and pic:IsA("GuiObject")) then
		return nil, nil, nil
	end
	local template = pic:Clone()
	pic.Visible = false
	local holder = Instance.new("Frame")
	holder.Name = "VoterScatter"
	holder.BackgroundTransparency = 1
	holder.AnchorPoint = Vector2.new(0.5, 0.5)
	holder.Position = UDim2.fromScale(0.5, 0.5)
	holder.Size = UDim2.fromScale(1, 1)
	holder.ZIndex = 30 -- above the map art/name, below the ClickCapture (50) so votes still register
	holder.Parent = frame
	return holder, template, scatterFloor(frame, pic)
end

-- Show one avatar per voter, scattered across this tile's map (rebuilt each tally update; cleared with {}).
local function setVoters(tile: Tile, userIds: { number })
	local holder = tile.voterScatter
	local template = tile.picTemplate
	if not (holder and template) then
		return
	end
	for _, c in holder:GetChildren() do
		c:Destroy()
	end
	-- The whole scatter is rebuilt on every tally, so "new" has to be remembered rather than inferred
	-- from what exists. Without this each update would re-pop every avatar on the tile at once.
	local seen = tile.shownVoters or {}
	local fresh: { [number]: boolean } = {}
	for i, uid in userIds do
		if i > MAX_AVATARS then
			break
		end
		local pic = template:Clone()
		pic.Visible = true
		pic.AnchorPoint = Vector2.new(0.5, 0.5)
		local xs, ys, tilt = scatterFor(uid, tile.scatterYMax or SCATTER_Y_MAX)
		pic.Position = UDim2.fromScale(xs, ys)
		pic.Rotation = tilt
		pic.LayoutOrder = i
		pic.ZIndex = holder.ZIndex + 1
		local target = pic:FindFirstChild("Inner") or pic
		local img = target:FindFirstChild("Avatar") :: ImageLabel?
		if not img then
			img = Instance.new("ImageLabel")
			img.Name = "Avatar"
			img.BackgroundTransparency = 1
			img.Size = UDim2.fromScale(1, 1)
			img.ZIndex = pic.ZIndex + 1
			local corner = Instance.new("UICorner")
			corner.CornerRadius = UDim.new(1, 0)
			corner.Parent = img
			img.Parent = target
		end
		img.Image = "rbxthumb://type=AvatarHeadShot&id=" .. tostring(uid) .. "&w=150&h=150"
		pic.Parent = holder
		fresh[uid] = true
		if not seen[uid] then
			UIAnim.punch(pic, 1.9) -- a voter landing on a map: the moment this screen exists for
		end
	end
	tile.shownVoters = fresh
end

-- nil clears. Safe before the tiles exist and safe to call twice; the previous pulse is always
-- stopped first, or a re-open would leave two tweens fighting over one frame's size.
function highlightTile(candidateId: string?)
	if highlightStop then
		highlightStop()
		highlightStop = nil
	end
	if not candidateId then
		return
	end
	for _, t in tiles do
		if t.candidateId == candidateId then
			highlightStop = UIAnim.pulse(t.frame, HIGHLIGHT_SCALE, HIGHLIGHT_PERIOD)
			return
		end
	end
end

-- After the tiles are populated: point at the tutorial's recommended map. Not on a ballot that
-- doesn't contain it, and never for a normal match.
local function applyTutorialHint()
	if Players.LocalPlayer:GetAttribute("InTutorial") ~= true then
		highlightTile(nil)
		return
	end
	highlightTile(TutorialConfig.MapName)
end

local function onOpenVote(payload: any)
	-- Don't pop the vote grid under the join loading screen; BootGate.onRelease re-syncs so a vote
	-- in progress opens then, with the server's remaining time (Match.resync -> VoteSession.syncTo).
	if BootGate.isActive() then
		Log.print("[Voting] OpenVote arrived while STILL BOOTING — deferred to the BootGate resync")
		return
	end
	Log.printf("[Voting] grid OPENING: %d candidate(s), %.0fs left",
		#(payload.candidates or {}), tonumber(payload.duration) or 0)

	candidateIds = {}
	growTiles(#(payload.candidates or {}))
	-- Paired by KIND, not by index: Random is always last in the ballot but its authored tile sits mid
	-- grid, so a positional pairing would draw "Random" on a map card and hide the real one.
	local maps, shuffle = {}, nil
	for _, cand in payload.candidates do
		if cand.shuffle then
			shuffle = cand
		else
			table.insert(maps, cand)
		end
	end
	local nextMap = 0
	for _, t in tiles do
		local cand
		if t.isShuffle then
			cand = shuffle
		else
			nextMap += 1
			cand = maps[nextMap]
		end
		if cand then
			t.candidateId = cand.name
			t.frame.Visible = true
			-- The Random tile keeps its authored art; it stands for no one map, and the payload carries no
			-- image for it.
			if t.image and not t.isShuffle then
				t.image.Image = cand.imageId or ""
			end
			t.displayName = cand.displayName
			setTileHard(t, cand.hard == true)
			setTileTitle(t)
			t.badge.Text = ""
			t.badge.Visible = false -- superseded by the count in the title
			t.shownVoters = nil -- a fresh ballot: every voter is an arrival again
			setTileWinner(t, false)
			UIAnim.fadeTree(t.frame, 0, 0) -- undo the losers' dim from the previous resolve
			t.hovered = false
			paintTileLight(t, true)
			setVoters(t, {}) -- clear any avatars from a previous vote
			table.insert(candidateIds, cand.name)
		else
			t.candidateId = nil
			t.frame.Visible = false
		end
	end
	if #payload.candidates > #tiles then
		warn(string.format("[VotingController] %d candidates but only %d tiles — extras not shown", #payload.candidates, #tiles))
	end

	lastShownSecond = nil
	-- Invalidate any handoff still serving out the previous winner's hold, so it can't tear down the
	-- ballot we are opening right now.
	resolvedToken += 1
	resolvedAt = nil
	setHeadline(math.ceil(payload.duration or 0))
	if mainFrame then
		UIAnim.riseIn(mainFrame, 28) -- sinkOut hid it on the last resolve
	end
	currentVote = nil
	voteEndsAt = os.clock() + (payload.duration or 0)
	-- One ref per OPEN, never per PACKET: OpenVote is replayed to this client by every
	-- RoundPhaseSyncRequest, and releaseVote drops exactly one -- so each replay pinned the scrim over
	-- the whole selection screen until the countdown reset it.
	if not isOpen then
		isOpen = true
		MatchBackdrop.show()
	end
	UI.setContext("vote", true, OWNER)

	-- Deal the ballot in. Safe to SCALE these: the tiles sit inside Row1/Row2 with no layout, so a
	-- growing tile cannot shove its neighbour (unlike every list in this project).
	local shown: { GuiObject } = {}
	for _, t in tiles do
		if t.frame.Visible then
			table.insert(shown, t.frame)
		end
	end
	sizeCanvas(#shown)
	UIAnim.staggerIn(shown, 0.06)
	UiSound.play(UiSound.OPEN, 0.5)

	-- Same deal as the ability picker: a grid of map cards on a timer, and NOT a MenuManager panel (it
	-- drives its own `vote` context), so the gamepad pointer has to be asked for by name. And the player
	-- is sat in a kart on the grid the whole time this is up — without the lock you can drive off and
	-- cast while the lobby is still choosing where to race.
	GamepadNav.claimPointer()
	InputGather.uiLocked = true
	applyTutorialHint() -- tiles exist now; point at the tutorial's map
end

-- Everyone has voted, so the server cut the ballot short. The countdown loop reads voteEndsAt, so
-- moving it is the whole change — the number drops to the new remainder on the next tick.
local function onVoteHurry(payload: any)
	local seconds = if type(payload) == "table" then tonumber(payload.duration) else nil
	if not (isOpen and seconds) then
		return
	end
	local ends = os.clock() + seconds
	if voteEndsAt and ends >= voteEndsAt then
		return -- a hurry can only ever bring the clock in
	end
	voteEndsAt = ends
	setHeadline(math.max(0, math.floor(seconds + 0.5)))
end

-- payload per map is either a voter list { userId, ... } (VoteSession — drives avatars) or a bare count
-- number (legacy VotingService). Handle both: count from the list length or the number; avatars only
-- when we have the list.
local function voteCountOf(v: any): number
	if typeof(v) == "table" then
		return #v
	elseif typeof(v) == "number" then
		return v
	end
	return 0
end

local function onVoteUpdated(payload: any)
	local total = 0
	for _, t in tiles do
		if t.candidateId then
			total += voteCountOf(payload[t.candidateId])
		end
	end
	for _, t in tiles do
		if t.candidateId then
			local v = payload[t.candidateId]
			local list: { number } = {}
			if typeof(v) == "table" then
				list = v
			end
			local count = voteCountOf(v)
			local suffix = if count > 0 and total > 0
				then string.format(" (%d%%)", math.floor(count / total * 100 + 0.5))
				else nil
			local before = t.title and t.title.Text
			setTileTitle(t, suffix)
			-- Punch the NAME when its number moves. The title sits inside MapName, which is absolutely
			-- placed on the card, so scaling it cannot disturb the tile or its neighbours.
			if t.title and before ~= t.title.Text and count > 0 then
				UIAnim.punch(t.title.Parent :: GuiObject, 1.18)
			end
			setVoters(t, list)
		end
	end
end

-- Guarded on isOpen so the zone backstop and a resolve can't both release: MatchBackdrop is
-- refcounted, and a second hide() would steal the selection screen's scrim.
local function releaseVote()
	highlightTile(nil)
	-- Cleared BEFORE the isOpen guard, like the training picker's close: these two are GLOBAL state, not
	-- this screen's, so a release arriving when the vote is already down (the zone backstop, a second
	-- resolve) is exactly when a leaked pointer or a stuck input lock needs clearing. The Selection
	-- screen re-claims both a moment later, and both calls are idempotent.
	GamepadNav.releasePointer()
	InputGather.uiLocked = false
	if not isOpen then
		return
	end
	isOpen = false
	voteEndsAt = nil
	MatchBackdrop.hide()
	UI.setContext("vote", false, OWNER)
	candidateIds = {}
end

-- The winner is held until the NEXT screen is ready, not for a fixed beat. The server does a
-- variable-length map load between VoteResolved and the Selection phase, so a fixed hold either got
-- guillotined by ScreenManager's cover (fast load) or tore the vote screen down and left the player
-- staring at an empty backdrop until Selection arrived (slow load). Holding the winner IS the loading
-- state -- it fills exactly the gap it used to fall into.

local function onVoteResolved(winner: string)
	highlightTile(nil) -- the winner animation owns the tiles now; a pulse under it reads as a glitch
	setSelected(winner)
	-- The old code called releaseVote() on the very next line, so the "flash the winner" it claimed to
	-- do was torn down in the same frame and no player ever saw which map won. Hold it, celebrate it,
	-- and only then release. Re-checked on the delay: a new vote (or a zone exit) may have opened
	-- meanwhile, and that newer screen must not be closed by this one.
	for _, t in tiles do
		if t.candidateId == winner then
			-- Rim flash + staying lit while the losers dim, deliberately no scale: the cards never
			-- resize, not on hover and not here.
			UIAnim.flash(t.frame, VOTE_STROKE)
			setTileWinner(t, true)
			if not t.winner then
				setTileTitle(t, "  WINNER!")
				if t.title then
					UIAnim.punch(t.title.Parent :: GuiObject, 1.35)
				end
			end
			paintTileLight(t)
		elseif t.frame.Visible then
			UIAnim.fadeTree(t.frame, 0.55, 0.25) -- losers recede so the winner reads
		end
	end
	local wonName = winner
	for _, t in tiles do
		if t.candidateId == winner and t.displayName then
			wonName = t.displayName
			break
		end
	end
	local locked = string.upper(wonName) .. " WINS!"
	if titleLabel then titleLabel.Text = locked end
	if titleShadow then titleShadow.Text = locked end
	if titleLabel then titleLabel.TextColor3 = CLOCK_CALM end
	if titleHolder then UIAnim.punch(titleHolder, 1.22) end
	-- Stop the ballot clock HERE, not down in releaseVote. The 4Hz countdown loop only guards on
	-- voteEndsAt, so it used to repaint "CHOOSE MAP!  0s" (red, ticking, punching) over the lock-in a
	-- quarter-second after it landed -- the winner never got to be the last thing on screen.
	voteEndsAt = nil
	lastShownSecond = nil
	-- No cue on the lock-in: UiSound.REWARD is the Coin sample, and winning a map vote is not a payout.
	-- No teardown here: handoff() runs when Selection actually opens (see onRoundPhase).
	resolvedAt = os.clock()
	resolvedToken += 1
	local token = resolvedToken
	task.delay(HANDOFF_FALLBACK, function()
		if isOpen and resolvedToken == token then
			warn("[VotingController] Selection never arrived; releasing the vote grid on the fallback")
			-- ASK before letting go. The grid coming down is the last thing on this screen -- behind it
			-- is MatchView's blurred sky, which has no exit of its own -- so a Selection that was simply
			-- lost must get one more chance to arrive rather than leaving the player looking at nothing.
			pcall(function() Network:FireServer("RoundPhaseSyncRequest") end)
			handoff()
		end
	end)
end

-- Hand the screen over. Deferred by a frame on purpose: MatchBackdrop is REFCOUNTED and the incoming
-- selection screen takes its own ref when it shows, so releasing ours first would drop the count to
-- zero and flicker the scrim off between the two screens. Letting the incoming screen register first
-- keeps the backdrop continuous across the whole handoff.
function handoff()
	if not isOpen then
		return
	end
	resolvedToken += 1 -- cancels the fallback
	local token = resolvedToken
	-- Serve out the remainder of the minimum hold before leaving. Selection has already opened behind
	-- us at this point, so this costs the player nothing except the beat needed to read the result.
	local left = if resolvedAt then MIN_WINNER_HOLD - (os.clock() - resolvedAt) else 0
	if left > 0 then
		task.wait(left)
		-- This yields, so a whole new ballot can have opened underneath us. Without the token check a
		-- stale handoff would sink out the FRESH vote screen the moment it appeared.
		if not isOpen or resolvedToken ~= token then
			return
		end
	end
	task.defer(function()
		if resolvedToken ~= token then
			return
		end
		if mainFrame then
			-- ScreenManager drops an opaque cover the instant Selection shows, so this sink happens
			-- underneath it -- the swap is masked rather than seen as a second cut.
			UIAnim.sinkOut(mainFrame, 34, releaseVote)
		else
			releaseVote()
		end
	end)
end

-- The authored map tiles are display Frames, not buttons — lay a transparent TextButton over each.
local function overlayButton(frame: Instance, onClick: () -> ())
	local b = Instance.new("TextButton")
	b.Name = "ClickCapture"
	b.BackgroundTransparency = 1
	b.Text = ""
	b.AutoButtonColor = false
	b.Size = UDim2.fromScale(1, 1)
	b.ZIndex = 50
	b.Active = true
	b.Selectable = true
	b.Parent = frame
	b.Activated:Connect(onClick)
end

local function makeBadge(frame: Instance): TextLabel
	local badge = Instance.new("TextLabel")
	badge.Name = "VoteBadge"
	badge.AnchorPoint = Vector2.new(1, 0)
	badge.Position = UDim2.fromScale(0.97, 0.04)
	badge.Size = UDim2.fromScale(0.4, 0.13)
	badge.BackgroundColor3 = Color3.fromRGB(14, 18, 30)
	badge.BackgroundTransparency = 0.15
	badge.Text = ""
	badge.Visible = false
	badge.TextColor3 = Color3.fromRGB(235, 242, 255)
	badge.TextScaled = true
	badge.Font = Enum.Font.GothamBold
	badge.ZIndex = 60
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 6)
	corner.Parent = badge
	badge.Parent = frame
	return badge
end

-- The authored grid is a flat UIGridLayout of look-alike tiles (they ship as clones of one another, so
-- most are named "Map1"), plus one named Shuffle — the Random option. Collected by SHAPE rather than by
-- name for that reason, in the order the grid lays them out.
local SHUFFLE_TILE = "Shuffle"
local function ballotTiles(maps: Instance): { GuiObject }
	local out: { GuiObject } = {}
	local at: { [Instance]: number } = {}
	for _, child in maps:GetChildren() do
		-- Hidden in Studio means parked: spare/unfinished tiles live in the grid to keep their sizing.
		if child:IsA("GuiObject") and child.Visible and child:FindFirstChild("MapImage") then
			table.insert(out, child)
			at[child] = #out -- child order is the tiebreak; every authored tile ships LayoutOrder 0
		end
	end
	table.sort(out, function(a, b)
		if a.LayoutOrder ~= b.LayoutOrder then
			return a.LayoutOrder < b.LayoutOrder
		end
		return at[a] < at[b]
	end)
	return out
end

-- The grid the tiles live in, and a pristine copy of a map tile taken before any of them is wired up.
-- What lets the ballot decide how many tiles there are; see growTiles.
local mapsHolder: Instance? = nil
local tileTemplate: GuiObject? = nil

local function adoptTile(frame: GuiObject)
	local mapName = frame:FindFirstChild("MapName")
	local hardState = (mapName and mapName:FindFirstChild("Hard")) :: GuiObject?
	local voterScatter, picTemplate, scatterYMax = setupVoterScatter(frame)
	local tile: Tile = {
		frame = frame,
		image = frame:FindFirstChild("MapImage") :: ImageLabel?,
		title = (mapName and mapName:FindFirstChild("Title")) :: TextLabel?,
		shadow = (mapName and mapName:FindFirstChild("Shadow")) :: TextLabel?,
		badge = makeBadge(frame),
		candidateId = nil,
		voterScatter = voterScatter,
		picTemplate = picTemplate,
		scatterYMax = scatterYMax,
		isShuffle = frame.Name == SHUFFLE_TILE,
		hardState = hardState,
		hardTitle = (hardState and hardState:FindFirstChild("Title")) :: TextLabel?,
		wash = frame:FindFirstChild("WashState") :: GuiObject?,
		winner = frame:FindFirstChild("Winner") :: GuiObject?,
	}
	tile.winnerTitle = (tile.winner and tile.winner:FindFirstChild("Title")) :: TextLabel?
	if tile.winner then tile.winner.Visible = false end
	frame.Visible = false
	overlayButton(frame, function()
		if isOpen and tile.candidateId and tile.candidateId ~= currentVote then
			Network:FireServer("CastVote", tile.candidateId)
			UiSound.play(UiSound.TICK, 0.35, 1.3)
			setSelected(tile.candidateId) -- optimistic; VoteUpdated re-asserts from the server
		end
	end)
	-- Light on hover; deliberately NOT UIAnim.bindButton, which scales.
	local hit = frame:FindFirstChild("ClickCapture") :: GuiButton?
	if hit then
		hit.MouseEnter:Connect(function()
			tile.hovered = true
			paintTileLight(tile)
		end)
		hit.MouseLeave:Connect(function()
			tile.hovered = false
			paintTileLight(tile)
		end)
	end
	table.insert(tiles, tile)
end

-- ONE TILE PER CANDIDATE, decided by the ballot rather than by the place file. The grid is authored
-- as ONE map tile plus Shuffle and grown from there: a five-candidate ballot used to draw two of its
-- five, with nothing on screen saying so. The UIGridLayout places whatever this adds.
growTiles = function(needed: number)
	local template, holder = tileTemplate, mapsHolder
	if not template or not holder or #tiles >= needed then
		return
	end
	local had = #tiles
	while #tiles < needed do
		local clone = template:Clone()
		clone.Name = "Map" .. tostring(#tiles + 1)
		clone.Parent = holder
		adoptTile(clone)
	end
	Log.printf("[Voting] grid grown from %d authored tile(s) to %d for this ballot", had, #tiles)
end

-- The grid as AUTHORED, in fractions of the visible frame. Kept because sizeCanvas rewrites the live
-- cell size every ballot and would otherwise compound its own last answer.
local grid: UIGridLayout? = nil
local cellRatio, padRatio = Vector2.zero, Vector2.zero

-- A ScrollingFrame resolves its children's SCALE against the canvas, not the frame -- so a taller
-- canvas shrinks every tile unless the cell is divided by the same factor. Keeping both in scale is
-- what stops the canvas running away (offsets here would fight the responsive sizing instead).
sizeCanvas = function(shown: number)
	local holder = mapsHolder
	if not grid or not (holder and holder:IsA("ScrollingFrame")) then
		return
	end
	local perRow = if grid.FillDirectionMaxCells > 0
		then grid.FillDirectionMaxCells
		else math.max(1, math.floor(1 / math.max(cellRatio.X + padRatio.X, 0.01)))
	local rows = math.max(1, math.ceil(shown / perRow))
	local canvas = math.max(1, rows * (cellRatio.Y + padRatio.Y))
	holder.CanvasSize = UDim2.fromScale(0, canvas)
	holder.ScrollingEnabled = canvas > 1
	holder.CanvasPosition = Vector2.zero -- a ballot always opens on its first row
	grid.CellSize = UDim2.fromScale(cellRatio.X, cellRatio.Y / canvas)
	grid.CellPadding = UDim2.fromScale(padRatio.X, padRatio.Y / canvas)
end

local function bind(): boolean
	local screen = UI.wait("MapVoting", 10)
	local main = screen and screen:FindFirstChild("Main")
	local maps = main and main:FindFirstChild("Maps")
	if not maps then
		return false
	end

	-- The tiles read on the shared MatchBackdrop (shown in onOpenVote). Clearing that scrim is the
	-- ModalUI container's job now: it sits at DisplayOrder 41, above MatchBackdrop's 39.
	mainFrame = main :: GuiObject
	local header = main:FindFirstChild("Header")
	titleHolder = (header and header:FindFirstChild("Container")) :: GuiObject?
	titleLabel = (titleHolder and titleHolder:FindFirstChild("Title")) :: TextLabel?
	titleShadow = (titleHolder and titleHolder:FindFirstChild("Shadow")) :: TextLabel?

	mapsHolder = maps
	grid = maps:FindFirstChildOfClass("UIGridLayout")
	if grid then
		cellRatio = Vector2.new(grid.CellSize.X.Scale, grid.CellSize.Y.Scale)
		padRatio = Vector2.new(grid.CellPadding.X.Scale, grid.CellPadding.Y.Scale)
	end
	local authored = ballotTiles(maps)
	for _, frame in authored do
		-- The template is taken BEFORE anything is wired onto a tile: cloning an adopted one would ship
		-- a second badge with every copy.
		if not tileTemplate and frame.Name ~= SHUFFLE_TILE then
			tileTemplate = frame:Clone()
		end
		adoptTile(frame)
	end
	return #tiles > 0
end

function VotingController:Init()
	if not bind() then
		warn("[VotingController] MapVoting screen failed to bind; voting UI disabled")
		enabled = false
		return
	end
	enabled = true
end

function VotingController:Start()
	if not enabled then
		return
	end

	-- Selection opening is what closes the vote now, so the winner stays up for the whole map load.
	Network.onClient("RoundPhase", function(payload)
		if type(payload) ~= "table" then
			return
		end
		if payload.phase ~= Enums.Phase.Voting and isOpen then
			handoff()
			return
		end
		-- The phase does NOT open the grid (OpenVote does), and the two packets land in either order,
		-- so the pairing only means something once it has STAYED broken: the match is in its ballot and
		-- this client still has no grid. Either OpenVote never came or it landed under the boot screen
		-- and no resync followed.
		if payload.phase == Enums.Phase.Voting and not isOpen then
			local token = {}
			missingGridToken = token
			task.delay(GRID_MISSING_GRACE, function()
				-- Not under the boot screen: the post-boot phase replay is what opens the grid there.
				if missingGridToken == token and not isOpen and not BootGate.isActive() then
					warn(string.format("[Voting] phase is Voting but no grid opened in %.0fs — OpenVote never landed",
						GRID_MISSING_GRACE))
				end
			end)
		else
			missingGridToken = nil
		end
	end)

	-- VoteResolved is the normal release; this backstops a match torn down mid-vote, which never
	-- sends one and would otherwise leave the grid and its scrim pinned over the lobby.
	Transitions.register(OWNER, {
		zones = { Transitions.Zone.Match, Transitions.Zone.Spectate },
		exit = releaseVote,
		audit = function()
			return if isOpen then "vote grid + backdrop still up outside a match" else nil
		end,
	})

	Network.onClient("VoteResolved", function(winner)
		Log.printf("[Voting] resolved -> %s", tostring(winner))
	end)
	Network.onClient("OpenVote", onOpenVote)
	Network.onClient("VoteUpdated", onVoteUpdated)
	Network.onClient("VoteHurry", onVoteHurry)
	Network.onClient("VoteResolved", onVoteResolved)

	-- Loading screen gone: ask the server to replay the current phase, so a vote opened while we
	-- were loading shows now.
	BootGate.onRelease(function()
		-- EVERY client asks, on every join: someone can land inside a live match (a reserved server, or
		-- a rejoin mid-race) and would otherwise sit out the phase that is already running. On a hub
		-- there is nothing to replay and the answer is silence — which is why this is not a warn.
		Log.print("[Voting] boot screen gone — asking the server to replay the phase")
		pcall(function()
			Network:FireServer("RoundPhaseSyncRequest")
		end)
	end)

	Loop.every(0.25, function()
		setHeadline(math.max(0, math.floor((voteEndsAt :: number) - os.clock() + 0.5)))
	end, {
		active = function()
			return isOpen and voteEndsAt ~= nil
		end,
	})
end

return VotingController
