--!strict
--@title: LoadingScreen
--[[@description:
	Boot loading screen (ReplicatedFirst). Removes the Roblox default and shows the authored animated
	"Loading" GUI — moved into PlayerGui so its Background.LocalScript can render the logo intro (it
	reads PlayerGui.Loading.AbsoluteSize; a ScreenGui left in ReplicatedFirst never renders).

	Holds until four things are true: the world has replicated (game.Loaded), the profile has landed
	(the DataReady attribute, which DataService sets on load), the logo intro has finished its run, and
	the client is dressed (the ClientBootReady attribute ClientInit stamps once every controller has
	Started and the authored StarterGui screens have landed and taken their policy visibility).
	Waiting on the intro as well as on readiness is the point — a fast load used to cut the animation
	off mid-flight, which is what made the screen look broken rather than quick. Waiting on the client
	is the other half: the overlay used to lift on the loader's clock, a moment before the authored
	screens arrived, so the player caught them in whatever state Studio saved them.

	The intro no longer starts with the screen. The backdrop, the tips and the percentage are up from
	the first frame, and the logo sequence waits for a client that can actually render it — see the cue
	in Background/LocalScript. So IntroDone lands later than it used to, and the give-up below carries a
	grace for a sequence still in flight.

	Two workspace attributes exist for looking at a long boot: set Kart_LoadingHold (seconds) to pad
	the hold on purpose, and read Kart_LoadingSeconds afterwards for how long this join actually took.

	On the way out it stamps Players.LocalPlayer:SetAttribute("BootScreenDone"). That is the signal
	anything which must not start under the loading screen waits on — MusicController is the first
	such reader. A failsafe guarantees the overlay never traps the player, and stamps the attribute on
	the way past so a stuck screen can't leave the game permanently silent either.
]]

local ContentProvider = game:GetService("ContentProvider")
local ContextActionService = game:GetService("ContextActionService")
local ReplicatedFirst = game:GetService("ReplicatedFirst")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

ReplicatedFirst:RemoveDefaultLoadingScreen()

-- ReplicatedFirst runs before ReplicatedStorage has replicated, so Log is resolved on first use
-- rather than at load: waiting for it up here would hold the screen back. Every call site is late.
local Log: any
local logResolved = false
local function logPrint(...: any)
	if not logResolved then
		logResolved = true
		-- NEVER YIELDS. A bare WaitForChild here parked the caller forever if Scripts never replicated,
		-- and every caller below is on a path that takes the screen down — a diagnostic line is not
		-- worth the boot thread. Every call site is past game:IsLoaded(), so the module is either here
		-- now or not coming; falls through to `print` rather than dropping the line.
		local scripts = ReplicatedStorage:FindFirstChild("Scripts")
		local node = scripts and scripts:FindFirstChild("Log")
		if node then
			local ok, res = pcall(require, node)
			Log = if ok then res else nil
		end
	end
	if Log then
		Log.print(...)
	else
		print(...)
	end
end

local FAILSAFE_SECONDS = 30
-- Don't flash past the intro on an already-cached load.
local MIN_SHOW = 2
-- Set by Background.LocalScript when the logo sequence has played out.
local INTRO_ATTR = "IntroDone"
-- Up while that sequence is actually running. It no longer starts on script load — it waits for art
-- that has landed and for frames that arrive (see the cue in Background/LocalScript) — so it can still
-- be mid-flight this late, and a give-up that cuts it kills the one animation this screen is for.
local PLAYING_ATTR = "IntroPlaying"
local INTRO_GRACE = 8
-- Stamped by ClientInit once every controller has Started AND the authored StarterGui screens have
-- landed and taken their policy visibility.
local BOOT_ATTR = "ClientBootReady"
-- How much longer we'll hold for the client boot after everything else is ready. Shorter than the
-- failsafe on purpose: a controller that hangs shouldn't cost the player the full 30s.
local BOOT_GRACE = 12
-- Read by anything that must stay quiet until the overlay is gone.
local DONE_ATTR = "BootScreenDone"
-- ...and the same news half a second earlier, for the menus. The overlay is opaque for the whole of
-- its fade, so a panel that opens on this one is up and dressed by the time it is revealed -- which is
-- what makes an arrival on a match server open ONTO the map vote instead of onto the lobby with the
-- vote arriving after it (BootGate, then the RoundPhase resync each controller asks for).
local LIFTING_ATTR = "BootScreenLifting"

-- How long a wait has to run before the player is offered a way out of it. Skipping is held while the
-- logo sequence is actually playing -- that animation is what this screen exists for -- but never for
-- longer than SKIP_HARD, because "the intro says it is still playing" is one of the states that hangs.
local SKIP_AFTER = 6
local SKIP_HARD = 14
local SKIP_FADE = 0.35

-- Extended loading, for looking at it. `Kart_LoadingHold` (workspace, seconds) pads the hold so the
-- post-intro idle state can be inspected without needing a genuinely slow join; `Kart_LoadingSeconds`
-- is written back when the overlay leaves, so a join that felt long can be checked instead of guessed.
-- Client-side, so the readout is this player's own. Same Kart_* attribute convention as the sim flags.
local HOLD_ATTR = "Kart_LoadingHold"
local SECONDS_ATTR = "Kart_LoadingSeconds"

-- Read per poll, NOT once at load. This script runs from ReplicatedFirst, which is by definition
-- before the DataModel has replicated: workspace carries no attributes yet at that point, so a read
-- up here is always nil and the knob silently does nothing. Re-reading settles the moment Workspace
-- lands.
local function extraHold(): number
	local held = workspace:GetAttribute(HOLD_ATTR)
	return if typeof(held) == "number" then math.clamp(held, 0, 60) else 0
end

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

-- The authored GUI only renders once it's in PlayerGui, so move it in immediately (its
-- Background.LocalScript starts in ReplicatedFirst but doesn't read AbsoluteSize until a few
-- seconds in, by which point this move has landed).
local loading = ReplicatedFirst:WaitForChild("Loading") :: ScreenGui
loading.IgnoreGuiInset = true
-- Above every other screen this client raises (ScreenFade 6000, ScreenManager 5000, authored HUDs),
-- but below BootFailure — an overlay that renders under a HUD is a HUD the player can click.
loading.DisplayOrder = 100000
loading.ResetOnSpawn = false

-- A PRISTINE COPY, KEPT FOR THE TELEPORT.
--
-- This screen is the best thing the game has for covering a wait, and a teleport into a match is the
-- other wait the player has to sit through. But the live copy is destroyed on the way out (it has to
-- be — it renders over everything), so anything wanting it later needs its own, taken before the
-- intro starts moving parts around and before lockInput adds the blocker.
--
-- ReplicatedStorage and not ReplicatedFirst: LocalScripts run under ReplicatedFirst, so a spare
-- parked there would play the whole logo sequence, sting and all, into a screen nobody is looking at.
-- Nothing runs under ReplicatedStorage, so the spare sits inert until TeleportScreen parents a clone
-- of it into PlayerGui.
local spare = loading:Clone()
spare.Name = "LoadingSpare"
spare.Enabled = false
do
	-- Authored visible on both copies; the live one is hidden below. A re-raise is never skippable —
	-- there is nothing on the far side to skip TO.
	local node = spare:FindFirstChild("Skip", true)
	if node and node:IsA("GuiObject") then
		node.Visible = false
	end
end
spare.Parent = ReplicatedStorage

loading.Parent = playerGui

-- Nothing under the overlay may be clicked, walked or hotkeyed while it is up. Two locks, because
-- neither covers the other: an Active full-screen frame eats mouse/touch aimed at the world and at
-- the HUD beneath, and a max-priority ContextAction eats the keyboard — including WASD, since the
-- default control module binds movement through ContextActionService too. Sunk input also reaches
-- UserInputService with gameProcessed = true, so every controller's existing guard covers the rest.
local SINK = "BootInputSink"

-- The blocker is Active, and an Active full-bleed frame puts the click cursor under the pointer
-- wherever it goes. There is nothing on this screen to press, so the pointer goes away with it.
local mouseIconWas = true

local function lockInput()
	-- Our own blocker rather than Active on the authored children: those are sized for the art, so a
	-- button behind a gap in it is still clickable. This one covers the screen whatever the art does,
	-- and sits above it so no authored child can take a click either.
	local blocker = Instance.new("Frame")
	blocker.Name = "InputBlocker"
	blocker.Size = UDim2.fromScale(1, 1)
	blocker.BackgroundTransparency = 1
	blocker.BorderSizePixel = 0
	blocker.Active = true
	blocker.ZIndex = 1000
	blocker.Parent = loading

	mouseIconWas = UserInputService.MouseIconEnabled
	UserInputService.MouseIconEnabled = false

	local inputs: { any } = { Enum.UserInputType.MouseButton1, Enum.UserInputType.MouseButton2, Enum.UserInputType.MouseButton3 }
	for _, key in Enum.KeyCode:GetEnumItems() do
		table.insert(inputs, key)
	end
	ContextActionService:BindActionAtPriority(SINK, function()
		return Enum.ContextActionResult.Sink
	end, false, Enum.ContextActionPriority.High.Value + 1000, table.unpack(inputs))
end

-- The authored prompt ("Click anywhere to skip!") ships visible; it has to be taken down immediately or
-- every fast join advertises a skip nobody needed. Revealed by offerSkip once the wait earns it.
local skipLabel: any = nil
local skipRest = 0
do
	local node = loading:FindFirstChild("Skip", true)
	if node and (node:IsA("TextLabel") or node:IsA("TextButton")) then
		skipLabel = node
		skipRest = node.TextTransparency
		node.Visible = false
	end
end

local skipped = false
local skipArmed = false
-- Declared here, assigned with the race hold further down: the prompt is armed from the poll loop,
-- which knows about both, but the press is caught by a connection made up here.
local holdingForRace: () -> boolean

local function offerSkip()
	local label = skipLabel
	if skipArmed then
		-- Withdrawn for a race hold that has since given up. The connection below was never dropped, so
		-- the only thing owed is the prompt back -- an invisible skip is a worse state than either.
		if label and not label.Visible then
			label.TextTransparency = 1
			label.Visible = true
			TweenService:Create(label, TweenInfo.new(SKIP_FADE), { TextTransparency = skipRest }):Play()
		end
		return
	end
	skipArmed = true

	if label then
		label.TextTransparency = 1
		label.Visible = true
		TweenService:Create(label, TweenInfo.new(SKIP_FADE), { TextTransparency = skipRest }):Play()
	end

	-- Any press, anywhere — which is what the prompt promises, and what a touch device needs, since a
	-- TextLabel has no Activated to bind. gameProcessed is deliberately ignored: the ContextAction sink
	-- above is what marks these as processed, so honouring the flag would reject every real input.
	local conn: RBXScriptConnection
	conn = UserInputService.InputBegan:Connect(function(input: InputObject)
		local kind = input.UserInputType
		if kind == Enum.UserInputType.MouseButton1
			or kind == Enum.UserInputType.Touch
			or kind == Enum.UserInputType.Keyboard
			or kind == Enum.UserInputType.Gamepad1 then
			-- A race can be decided AFTER the prompt is up: TutorialService stamps MatchExpected once the
			-- profile lands, which is well past SKIP_AFTER. The press is dropped rather than deferred --
			-- there is nothing on the far side of it but a lobby the player is about to be taken out of.
			if holdingForRace() then
				return
			end
			skipped = true
			conn:Disconnect()
		end
	end)
end

-- The offer withdrawn. A prompt that is up and does nothing is worse than no prompt, and it can be
-- both: the tutorial decides a player gets a race after the profile lands, which is past SKIP_AFTER.
local function withdrawSkip()
	local label = skipLabel
	if not skipArmed or not label or not label.Visible then
		return
	end
	label.Visible = false
	label.TextTransparency = 1
end

-- THE TRACK, WARMED WHILE THE SCREEN IS STILL UP.
--
-- On a reserved server — the tutorial place, or a match server — the player lands seconds before a
-- race they never chose to load. The arena streams in behind the ability picker and the rest of it
-- arrives during the first corner, which is exactly where a first-timer is looking. This screen is
-- already covering that dead time, so it spends it on the track instead of on nothing.
--
-- The grid centre arrives as a player attribute (Match stamps `MatchGridPos` the moment the arena
-- loads, before any phase goes out). It cannot ride the RoundPhase remote: this script starts before
-- ReplicatedStorage has replicated, so a broadcast sent while it was still resolving the remote is one
-- it never hears — and on a tutorial server that broadcast lands seconds after the party arrives.
-- Attributes have no such window.
--
-- With StreamingEnabled none of the map is in this client's DataModel until it asks. Asking is
-- RequestStreamAroundAsync; what lands is then preloaded, so the meshes and textures are resident
-- rather than merely present.
--
-- Only on a race server: the public lobby's own geometry is the thing already being waited for, and an
-- in-lobby match belongs to whoever queued for it, not to someone still on the boot screen.
--
-- Asked of the SERVER, not worked out here. `game.PrivateServerId` is empty on a client, so the test
-- ServerInit uses (reserved instance, no owner) cannot be repeated on this side at all — it would
-- simply answer "ordinary lobby" on every match server. ServerInit stamps the answer on Workspace.
--
-- Read per call, never latched: this script starts before the DataModel has replicated, so an early
-- read is nil for reasons that have nothing to do with what kind of server this is. Same trap as
-- extraHold above. Every caller below asks at a point where Workspace has landed.
local RACE_ATTR = "RaceServer"

local function raceServer(): boolean
	return workspace:GetAttribute(RACE_ATTR) == true
end
-- Ceiling on the whole warm, measured from the boot otherwise being finished. A track that is still
-- arriving past this is one the round's own loading gate can wait for (Match.awaitMapLoaded) — this
-- screen has no business holding a player for it.
local MAP_HOLD = 15
-- How long the screen waits for a grid to be named at all. Much shorter than MAP_HOLD, and separate
-- from it on purpose: a warm that is under way has something to show for the wait, while an unstamped
-- grid means no match has reached its arena yet — an ordinary join to a match server between races,
-- where there is nothing to warm and no reason to keep anyone.
local GRID_WAIT = 6
-- Deliberately a tight ring around the grid rather than "the track". Roblox's own performance
-- guidance names preloading more than you need — "loading the entire Workspace" — as the mistake that
-- makes joins slow, and every asset asked for here is one the engine is not spending on the geometry
-- actually arriving. What a driver sees in the first seconds is the grid and the first corner; the
-- rest of the lap has a whole countdown to turn up in, and the round's own gate (Match.awaitMapLoaded)
-- is what guarantees it.
local MAP_RADIUS = 120
local MAP_MAX_PARTS = 300
local MAP_STREAM_WAIT = 10

-- THE RACE THIS PLAYER WAS TELEPORTED HERE FOR. A reserved match server has a lobby in it, but it is
-- scenery: nobody queues there, nothing arrives, and the party is only standing in it while the host
-- waits for the rest of the grid. Opening onto it meant loading screen, lobby, then the map vote a few
-- seconds later — one arrival shown as three. So the screen stays up until the race actually starts.
--
-- MatchService stamps EXPECT_ATTR off the plan the player arrived with, and Match stamps PHASE_ATTR on
-- every phase it broadcasts. Attributes, not the RoundPhase remote: this script runs before
-- ReplicatedStorage has replicated and would miss a broadcast sent while it was still resolving it.
--
-- The vote lands UNDER this screen and opens the moment it lifts — Voting/Selection decline to open
-- while BootGate is up and ask the server to replay the phase on release (Match.resync), which sends
-- the time actually left rather than the full ballot.
local EXPECT_ATTR = "MatchExpected"
local PHASE_ATTR = "MatchPhase"
-- Ceiling on the hold. MatchHost waits out MatchmakingConfig.ArrivalTimeout (25s) for the rest of the
-- roster before it starts anything, so anything shorter opens onto the lobby for the tail of a normal
-- arrival — which is the whole thing this exists to stop.
-- ...and it is bounded by SILENCE, not by that clock alone. A flat 30s was shorter than the arrival it
-- covers: MatchHost waits out ArrivalTimeout for the roster, then for every client to report in, and
-- only then does Match stamp a first phase. A ranked party watched the screen lift onto the reserved
-- server's lobby mid-wait, walked off it, and turned up in the training area. So the budget is
-- measured from the last thing the host SAID: one still posting arrival status keeps the screen; one
-- that has gone quiet loses it. RACE_HOLD_MAX is the backstop for a host that is talking but stuck.
local RACE_HOLD = 30
local RACE_HOLD_MAX = 90
-- What the host is doing while we hold, in its own words ("Waiting for players (2/4)"). MatchHost
-- writes it; the percentage readout stands aside for it, because a number counting to 100 in front of
-- a wait on other players is describing nothing.
local ARRIVAL_ATTR = "MatchArrivalStatus"
-- Settle.STATUS_ATTR, named again rather than required: that module lives under the screen this script
-- is about to move into PlayerGui, and nothing on this path may yield.
local STATUS_ATTR = "StatusText"
local raceWaitAt: number? = nil
local raceHeardAt: number? = nil
local raceHoldOver = false

local function raceStarting(): boolean
	if player:GetAttribute(EXPECT_ATTR) ~= true or player:GetAttribute(PHASE_ATTR) ~= nil then
		return false
	end
	local now = os.clock()
	raceWaitAt = raceWaitAt or now
	raceHeardAt = raceHeardAt or now
	if now - (raceWaitAt :: number) >= RACE_HOLD_MAX then
		raceHoldOver = true
		warn(`[LoadingScreen] the hosted match never reached a phase in {RACE_HOLD_MAX}s; opening onto the lobby`)
		return false
	end
	if now - (raceHeardAt :: number) < RACE_HOLD then
		return true
	end
	raceHoldOver = true
	warn(`[LoadingScreen] no phase and no word from the hosted match in {RACE_HOLD}s; opening onto the lobby`)
	return false
end

-- IS THERE STILL A RACE COMING? The skip is refused while there is: what a press would reveal is a
-- reserved server's lobby, which is not a place the player can do anything in and IS a place they can
-- walk out of -- into the training area, while the grid they are on is being built. Free of the side
-- effects raceStarting carries, because the skip asks earlier in the same poll.
--
-- Not `heldForRace`, which stays true for the whole boot on a match server: once the hold has given up
-- on a race that never came, the wait is an ordinary one and deserves its way out like any other.
holdingForRace = function(): boolean
	return not raceHoldOver
		and player:GetAttribute(EXPECT_ATTR) == true
		and player:GetAttribute(PHASE_ATTR) == nil
end

-- Mirrored onto the screen for the label, and taken as proof the host is still alive. Cleared with the
-- attribute, so the percentage comes back if the wait outlives whatever was narrating it.
local function showArrival()
	local text = player:GetAttribute(ARRIVAL_ATTR)
	if type(text) == "string" and text ~= "" then
		raceHeardAt = os.clock()
		loading:SetAttribute(STATUS_ATTR, text)
	else
		loading:SetAttribute(STATUS_ATTR, nil)
	end
end

-- Names the post-100% wait on the screen; the host's own arrival text outranks it.
local function showStage(text: string)
	local arrival = player:GetAttribute(ARRIVAL_ATTR)
	if type(arrival) == "string" and arrival ~= "" then
		return
	end
	if loading:GetAttribute(STATUS_ATTR) ~= text then
		loading:SetAttribute(STATUS_ATTR, text)
	end
end

player:GetAttributeChangedSignal(ARRIVAL_ATTR):Connect(showArrival)
showArrival()

-- A RACE IS COMING FOR THIS PLAYER, whichever server hosts it: a reserved one they were teleported to,
-- or the hub they joined into their own first race. Both want the track warmed and neither wants the
-- lobby floor waited for -- they are not going to stand on it.
local function heldForRace(): boolean
	return raceServer() or player:GetAttribute(EXPECT_ATTR) == true
end

local mapWarm = false
local warmStarted = false
local mapWaitAt: number? = nil -- when the hold started, so it times out rather than trapping anyone

-- Is our own bit of lobby here yet? A downward ray from the character is the cheapest honest test that
-- the floor has replicated — cheaper and more direct than counting parts, and it asks the only
-- question that matters to someone about to be dropped into the world. RequestStreamAroundAsync is not
-- the answer here: it errors on the client (see GarageStreaming), so a client-side wait on it is a
-- silent no-op. Bounded by GROUND_HOLD, because a player must never be trapped on this screen —
-- a lobby that is genuinely never coming is still better seen than not played.
local GROUND_HOLD = 8
local GROUND_RAY = 200
local groundAt: number? = nil

local function groundReady(): boolean
	local char = player.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	if not root or not root:IsA("BasePart") then
		return false
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { char :: Instance }
	return workspace:Raycast((root :: BasePart).Position, Vector3.new(0, -GROUND_RAY, 0), params) ~= nil
end

local function contentOf(parts: { BasePart }): { Instance }
	local items: { Instance } = {}
	for _, part in parts do
		table.insert(items, part) -- a MeshPart resolves its mesh AND its texture
		for _, d in part:GetChildren() do
			if d:IsA("Decal") or d:IsA("Texture") or d:IsA("ParticleEmitter") or d:IsA("Beam") or d:IsA("SpecialMesh") then
				table.insert(items, d)
			end
		end
	end
	return items
end

local function warmMap(gridPos: Vector3)
	warmStarted = true
	pcall(function()
		player:RequestStreamAroundAsync(gridPos, MAP_STREAM_WAIT)
	end)
	local params = OverlapParams.new()
	params.MaxParts = MAP_MAX_PARTS
	local parts = workspace:GetPartBoundsInRadius(gridPos, MAP_RADIUS, params)
	local items = contentOf(parts)
	
	if not skipped and #items > 0 then
		pcall(ContentProvider.PreloadAsync, ContentProvider, items)
	end
	logPrint(`[LoadingScreen] track warmed: {#parts} part(s), {#items} asset(s) around the grid`)
	mapWarm = true
end

-- Both an initial read and a listener: the stamp can land before this line runs (the arena loads while
-- the logo intro is still playing) or well after it, and only one of the two catches each case.
local GRID_ATTR = "MatchGridPos"

local function tryWarm()
	local gridPos = player:GetAttribute(GRID_ATTR)
	if typeof(gridPos) ~= "Vector3" or warmStarted or not heldForRace() then
		return
	end
	task.spawn(warmMap, gridPos)
end

player:GetAttributeChangedSignal(GRID_ATTR):Connect(tryWarm)
task.spawn(tryWarm)

-- ABOUT TO BE TELEPORTED OUT. Set by MatchLaunch on a player it is teleporting, and by
-- TutorialService the moment it decides this join gets a first race — before the launch, because the
-- launch itself is most of the wait. While it is up the screen does not lift: this player would
-- otherwise be shown the lobby for a few seconds, have it taken away mid-look, and be handed a second
-- loading screen on the far side. One screen, one wait, and the lobby they never enter is never drawn.
--
-- It is an ATTRIBUTE and not the status remote because this script runs before ReplicatedStorage has
-- replicated and has no remotes to listen on.
local PENDING_ATTR = "TeleportPending"
-- The hold's own ceiling, from when it was first seen. The launch clears the attribute on every
-- failure path, so this only catches a server that died mid-launch.
local PENDING_HOLD = 25
local pendingSince: number? = nil

local function teleportPending(): boolean
	if player:GetAttribute(PENDING_ATTR) ~= true then
		pendingSince = nil
		return false
	end
	pendingSince = pendingSince or os.clock()
	return os.clock() - (pendingSince :: number) < PENDING_HOLD
end

local coreReadyAt: number? = nil

-- The whole wait is measured from here rather than from inside the boot task: the teardown and the
-- watchdog both need it, and both live outside that task now.
local start = os.clock()

-- The sequence stamps IntroDone when it finishes. One that DIED stamps nothing at all, and waiting on
-- a report that is never coming is what turned a broken logo into a full-length give-up. So the gate
-- EXPIRES: past INTRO_LIMIT, an intro that is not currently playing is not one this screen waits for.
-- Comfortably longer than an honest run (a cue capped at 10s, then a ~4s sequence), so a slow-but-alive
-- intro is never cut; one that is genuinely mid-flight holds regardless, on IntroPlaying.
local INTRO_LIMIT = 18

local function introSettled(): boolean
	if loading:GetAttribute(INTRO_ATTR) == true then
		return true
	end
	return os.clock() - start >= INTRO_LIMIT and loading:GetAttribute(PLAYING_ATTR) ~= true
end

local function ready(): boolean
	local core = game:IsLoaded()
		and player:GetAttribute("DataReady") == true
		and introSettled()
	if not core then
		return false
	end
	coreReadyAt = coreReadyAt or os.clock()
	return player:GetAttribute(BOOT_ATTR) == true or os.clock() - (coreReadyAt :: number) >= BOOT_GRACE
end

local function fadeOut()
	local TIME = 0.5
	loading:SetAttribute("FadingOut", true) -- the tip rotator stops swapping rather than fading a line back in
	for _, d in loading:GetDescendants() do
		if d:IsA("ImageLabel") or d:IsA("ImageButton") then
			TweenService:Create(d, TweenInfo.new(TIME), { ImageTransparency = 1 }):Play()
		elseif d:IsA("TextLabel") or d:IsA("TextButton") then
			TweenService:Create(d, TweenInfo.new(TIME), { TextTransparency = 1, BackgroundTransparency = 1 }):Play()
		elseif d:IsA("Frame") or d:IsA("CanvasGroup") then
			TweenService:Create(d, TweenInfo.new(TIME), { BackgroundTransparency = 1 }):Play()
		end
	end
	task.wait(TIME + 0.05)
end

-- EVERYTHING THAT TAKES THE SCREEN DOWN, IN ONE PLACE AND SAFE TO CALL TWICE. The boot loop calls it
-- when the wait ends and the watchdog calls it if the loop stops ticking; whichever arrives first owns
-- the teardown. Every line here is load-bearing for a player who is not looking at a loading screen any
-- more: the input sink is still eating their keyboard until UnbindAction runs, and BootScreenDone is
-- what the music, and everything else holding for the overlay, is waiting on.
local finished = false

local function finish()
	if finished then
		return
	end
	finished = true
	-- Before the fade, so it measures what the player waited rather than what the tween took.
	workspace:SetAttribute(SECONDS_ATTR, math.floor((os.clock() - start) * 10) / 10)
	player:SetAttribute(LIFTING_ATTR, true)
	pcall(fadeOut)
	pcall(function()
		loading:Destroy()
	end)
	ContextActionService:UnbindAction(SINK)
	UserInputService.MouseIconEnabled = mouseIconWas
	-- Stamped AFTER the overlay is gone, never before: everything waiting on this is waiting to be
	-- seen or heard, and a signal that fires early is the same bug as no signal at all.
	player:SetAttribute(DONE_ATTR, true)
end

-- Liveness, watched from OUTSIDE the loop that owns the screen. The loop holds every input the player
-- has, so a stage that errors or yields forever inside it leaves them locked to an overlay for the rest
-- of the session — worse than any wait the screen exists to cover. A pcall would catch the error half
-- of that and nothing at all of the yield half, so the test is a heartbeat instead: no tick for
-- WATCHDOG_SILENCE means the loop is gone, whatever took it.
local WATCHDOG_SILENCE = 6
local lastTick = os.clock()

task.spawn(function()
	while not finished do
		task.wait(1)
		if not finished and os.clock() - lastTick >= WATCHDOG_SILENCE then
			warn(`[LoadingScreen] the boot loop stopped ticking {math.floor(os.clock() - lastTick)}s ago; `
				.. "taking the screen down from the watchdog")
			finish()
			return
		end
	end
end)

local function bootLoop()
	-- Latched at the highest value ever seen rather than read fresh each time: it is absent for the
	-- first frames (see extraHold), and a hold that fell back to 0 mid-wait would cut the screen short.
	-- The failsafe moves with it, or asking for a 40s look would just trip the give-up at 30.
	local extra = 0
	local timedOut = false
	local readyAt: number? = nil
	local liftedOn = "skip"
	while true do
		lastTick = os.clock()
		extra = math.max(extra, extraHold())
		if skipped then
			break
		end
		-- Offered once the wait has run past SKIP_AFTER. NOT gated on the client being dressed, and no
		-- longer on the intro reporting done either: a stage that never reports is exactly the wait the
		-- player needs a way out of, and gating on one is how the prompt never showed. A 68s join shipped
		-- with no skip at all because the sequence died before IntroDone (`intro=nil` in the give-up log),
		-- and the skip was waiting on the one thing that had broken.
		--
		-- A sequence that is genuinely mid-flight still holds the offer, so the animation is not cut out
		-- from under itself -- but only to SKIP_HARD, since a stuck IntroPlaying is the same class of bug.
		local waited = os.clock() - start
		if holdingForRace() then
			withdrawSkip()
		elseif waited >= SKIP_AFTER
			and (loading:GetAttribute(PLAYING_ATTR) ~= true or waited >= SKIP_HARD)
			-- Skipping before the controllers start drops the player into a lobby where nothing responds.
			and (player:GetAttribute(BOOT_ATTR) == true or waited >= SKIP_HARD) then
			offerSkip()
		end
		-- Asked every poll, not once: it goes up while the screen is already open (the tutorial decides
		-- after the profile lands) and comes down again if the launch fails.
		local holdingForTeleport = teleportPending()
		if holdingForTeleport then
			showStage("Joining your match…")
		end
		-- The failsafe moves with the hold, or a teleport that is genuinely in flight trips the give-up
		-- and drops the player into the lobby a moment before it takes them out of it.
		if os.clock() >= start + FAILSAFE_SECONDS + extra + (if pendingSince then PENDING_HOLD else 0)
			+ (if raceWaitAt then RACE_HOLD_MAX else 0)
			+ (if loading:GetAttribute(PLAYING_ATTR) == true then INTRO_GRACE else 0) then
			timedOut = true
			break
		end
		if not holdingForTeleport and ready() and os.clock() - start >= MIN_SHOW + extra then
			-- Everything else is done; the only thing left to wait for is the track, and only on a race
			-- server — a hub join has no race to warm for and leaves here. Timed from HERE rather than
			-- from the join, so a slow boot doesn't spend the warm's budget before the warm has anything
			-- to do. Workspace has replicated by now (ready() waits on game:IsLoaded), so this is the
			-- earliest point the answer can be trusted.
			-- THE RACE THIS PLAYER IS OWED, asked before anything about the world: the phase that ends
			-- the hold is the map vote, and the grid this screen warms for is chosen by that vote, so a
			-- wait on either above it would hold the ballot shut for its own first seconds. Not gated on
			-- raceServer(): a first race hosted in the hub (MatchPlaceId 0) is the same arrival, and was
			-- the one still shown as loading screen, lobby, then match.
			readyAt = readyAt or os.clock()
			if raceStarting() then
				showStage("Waiting for the race…")
				task.wait(0.1)
				continue
			end
			if not heldForRace() then
				-- THE FLOOR WE ARE ABOUT TO STAND ON. Nothing above this waits for the world: game
				-- :IsLoaded() means the initial DataModel arrived, which under StreamingEnabled says
				-- nothing about whether the lobby around the spawn has. Lifting on it alone is how a
				-- slow join lands in a grey void with a few props floating in it — the geometry does
				-- catch up, but the player has already been shown the hole.
				if groundReady() then
					liftedOn = if groundAt then "ground" else "ready"
					break
				end
				showStage("Loading the lobby…")
				groundAt = groundAt or os.clock()
				if os.clock() - (groundAt :: number) >= GROUND_HOLD then
					warn("[LoadingScreen] opening onto a lobby that has not finished streaming"
						.. ` (waited {GROUND_HOLD}s for ground under the character)`)
					liftedOn = "ground-timeout"
					break
				end
				task.wait(0.1)
				continue
			end
			-- The hold is over. Unless a warm is already under way (a pinned map names its grid before
			-- the phase — every tutorial), there is nothing left to wait for and the ballot is sitting
			-- under this screen.
			if raceWaitAt and not warmStarted then
				liftedOn = "race-phase"
				break
			end
			if mapWarm then
				liftedOn = "map-warm"
				break
			end
			-- Also asked here, not only on the attribute signal: the stamp and the RaceServer flag land
			-- in whichever order the network gives them, and a stamp that arrived while RaceServer was
			-- still nil would otherwise never be acted on.
			showStage("Loading the track…")
			tryWarm()
			mapWaitAt = mapWaitAt or os.clock()
			local waited = os.clock() - (mapWaitAt :: number)
			if waited >= MAP_HOLD or (not warmStarted and waited >= GRID_WAIT) then
				liftedOn = "map-timeout"
				break
			end
		end
		task.wait(0.1)
	end
	logPrint(string.format("[LoadingScreen] lifting on %s after %.1fs; %.1fs of that past the client being ready (teleportPending=%s)",
		if timedOut then "failsafe" else liftedOn, os.clock() - start,
		if readyAt then os.clock() - readyAt else 0, tostring(pendingSince ~= nil)))
	if skipped then
		logPrint(`[LoadingScreen] skipped by the player at {math.floor(os.clock() - start)}s `
			.. `(boot={player:GetAttribute(BOOT_ATTR)})`)
	elseif timedOut then
		warn(`[LoadingScreen] gave up after {FAILSAFE_SECONDS + extra}s (loaded={game:IsLoaded()} `
			.. `data={player:GetAttribute("DataReady")} intro={loading:GetAttribute(INTRO_ATTR)} `
			.. `boot={player:GetAttribute(BOOT_ATTR)}); opening anyway`)
	elseif heldForRace() and warmStarted and not mapWarm then
		warn("[LoadingScreen] opening without a warm track; the preload ran over. "
			.. "The round's own loading gate still waits for it")
	elseif heldForRace() and not mapWarm then
		-- No phase named a grid before GRID_WAIT. Ordinary on a server whose round hasn't reached
		-- Selection yet, so it is not a fault to report.
		logPrint("[LoadingScreen] no track to warm (no phase named the grid yet)")
	elseif player:GetAttribute(BOOT_ATTR) ~= true then
		warn(`[LoadingScreen] client boot didn't report ready within {BOOT_GRACE}s of load; opening anyway`)
	end
	if extra > 0 then
		logPrint(`[LoadingScreen] {HOLD_ATTR} held the screen an extra {extra}s`)
	end
end

task.spawn(function()
	lockInput()
	-- The loop decides WHEN to open; finish() is what opens. Guarded so a fault in the deciding half
	-- can't cost the player the opening half — the failure the pcall covers is exactly the one that
	-- used to strand someone on a locked screen.
	local ok, err = pcall(bootLoop)
	if not ok then
		warn("[LoadingScreen] the boot wait errored; opening anyway: " .. tostring(err))
	end
	finish()
end)
