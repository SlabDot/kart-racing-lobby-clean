--!strict
--@title: MatchSpectateController
--[[@description:
	Lobby / multi-match spectator. With no kart of your own, the Matches board starts a watch; the
	camera follows a racer and ◀/▶ cycle through them. Each pick tells the server (Spectate remote)
	to set our ViewMatchId to that kart's match layer, so we see/hear ONLY that match — visibility +
	server-side VFX scoping follow. Drives the authored SpectateUI (StarterGui.Match.SpectateUI),
	registered {show=spectate} in the central UI, so the bar is present ONLY while actively
	spectating. Loads in the lobby (NOT MatchOnly, unlike the legacy in-race SpectateController).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ContextActionService = game:GetService("ContextActionService")
local RunService = game:GetService("RunService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local DisplayName = Import("Scripts/DisplayName")
local Network = Import("Scripts/Network")
local MatchScene = Import("Scripts/MatchScene")
local UI = Import("UI")
local UIAnim = Import("UIAnim")
local KartController = Import("KartController")
local TransitionCover = Import("TransitionCoverController")
local PlayMenu = Import("PlayMenuController")
local Transitions = Import("Transitions")
local Zones = Import("Scripts/Zones")
local LightingController = Import("LightingController")
local CameraKit = Import("CameraKit")
local Notice = Import("Notice")
local IconConfig = Import("Config/IconConfig")
local NoticeConfig = Import("Config/NoticeConfig")

local MatchSpectateController = {}

local player = Players.LocalPlayer
local OWNER_ATTR = "OwnerUserId"
local CAM_OWNER = "MatchSpectate"

local spectating = false
local currentTargetId: number? = nil
local currentMatchId: string? = nil
local spectateGen = 0 -- bumped on each (re)entry so a stale "wait for karts" task can't hijack
-- When we last ASKED to be watching. The Zone attribute that drives the exit hook is a full round trip
-- behind that intent (Leave is acked by the server's cover before it clears ViewMatchId), so the exit
-- for a session we already left can land after the player has clicked back in -- see the exit hook.
local lastEnterAt = -math.huge
local STALE_EXIT_GRACE = 3
-- The racer a caller asked for BY NAME (the admin panel's roster rows). Consumed by the first
-- stream-in that finds them, because until their kart arrives there is nobody to point the camera at.
local pendingFocus: number? = nil

-- Authored SpectateUI label refs (bound once in Init). The display name is drawn twice — a Shadow
-- label behind the DisplayName label — so both must be set together or the shadow shows stale text.
local nameLabel: TextLabel? = nil
local nameShadow: TextLabel? = nil
local userLabel: TextLabel? = nil

local ACTION_PREV = "MatchSpectatePrev"
local ACTION_NEXT = "MatchSpectateNext"
local ACTION_LEAVE = "MatchSpectateLeave"

type Target = { userId: number, name: string, user: string? }

local function findKartByOwner(ownerId: number): Model?
	return MatchScene.findByOwner(ownerId)
end

-- In an actual match (vs free-roaming the lobby, where you still own a kart). Racers keep their
-- own view; lobby free-roamers may spectate.
local function inMatch(): boolean
	local mid = player:GetAttribute("MatchId")
	return typeof(mid) == "string" and mid ~= ""
end

-- A spectate Target from a kart (its owner's display + @username), or nil if it's ours / ownerless.
local function entryForKart(k: Instance): Target?
	local oid = k:GetAttribute(OWNER_ATTR)
	if typeof(oid) ~= "number" or oid == player.UserId then
		return nil
	end
	-- An AI racer is spectated under its rolled name + @handle, like anyone else on the grid.
	local display, handle = DisplayName.forKart(k)
	return { userId = oid :: number, name = display or "Racer", user = handle }
end

-- Spectatable racers in ONE match only — ◀/▶ and the target-gone fallback stay inside the match
-- we're watching (an empty result means the match is over → caller drops back to the lobby).
local function targetsInMatch(matchId: string): { Target }
	local list: { Target } = {}
	local kf = MatchScene.kartsFolder(matchId)
	if kf then
		for _, k in kf:GetChildren() do
			if k:IsA("Model") then
				local entry = entryForKart(k)
				if entry then
					table.insert(list, entry)
				end
			end
		end
	end
	-- PEOPLE FIRST, then bots, each by id. Bots own NEGATIVE user ids (docs/bots.md), so a plain
	-- ascending sort put every AI racer ahead of every human -- and since every entry path follows
	-- list[1], opening a tutorial always landed the camera on a bot. Cycling walks the same order, so
	-- the arrows now reach the people before the field.
	table.sort(list, function(a, b)
		local aHuman, bHuman = a.userId > 0, b.userId > 0
		if aHuman ~= bHuman then
			return aHuman
		end
		return a.userId < b.userId
	end)
	return list
end

-- A match's karts only stream in once the server pins us, so the client can't count racers up front —
-- but scene folders replicate to everyone, so their absence is a reliable "no match is running".
-- Enough to keep an empty lobby from flashing the spectate UI; the server has the real answer and
-- replies "none" when the match turns out to be empty.
local function anyMatchScene(): boolean
	local root = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	if not root then
		return false
	end
	for _, scene in root:GetChildren() do
		if MatchScene.isMatchScene(scene.Name) then
			return true
		end
	end
	return false
end

local function nothingToWatch()
	Notice.fail(NoticeConfig.Text.NoMatches, { icon = IconConfig.FLAG })
end

local function setName(display: string, user: string?)
	if nameLabel then
		nameLabel.Text = display
	end
	if nameShadow then
		nameShadow.Text = display -- keep the drop-shadow in sync with the name
	end
	if userLabel then
		userLabel.Text = if user then DisplayName.user(user) else ""
	end
end

-- Bind the camera to one racer. The match is already pinned by beginSpectate, so this just tells the
-- server to refocus replication on this racer and waits for its Body to stream in. Assumes we're
-- already in the spectate state (set up by beginSpectate); called there and by cycle().
local function follow(entry: Target)
	local kart = findKartByOwner(entry.userId)
	if not kart then
		return
	end
	local layerAttr = kart:GetAttribute("MatchId")
	if typeof(layerAttr) == "string" then
		currentMatchId = layerAttr -- the match we're watching; ◀/▶ + fallback stay inside it
	end
	currentTargetId = entry.userId
	setName(entry.name, entry.user)
	-- Refocus server replication on this racer (ViewMatchId + ReplicationFocus) so the area around them
	-- streams in. The whole match is already pinned, so this is just a focus move (no stream churn).
	Network:FireServer("Spectate", "watch", entry.userId)
	-- The Body may take a moment to stream in. Wait in a spawned task so follow() never yields its
	-- caller (Heartbeat / ContextAction); re-find the kart in case streaming swaps the Model, and bail
	-- if we cycled to another target meanwhile.
	task.spawn(function()
		local camera = workspace.CurrentCamera
		for _ = 1, 80 do
			if currentTargetId ~= entry.userId or not spectating then
				return
			end
			local k = findKartByOwner(entry.userId)
			local b = k and k:FindFirstChild("Body")
			if b and b:IsA("BasePart") and camera then
				camera.CameraType = Enum.CameraType.Custom
				camera.CameraSubject = b
				TransitionCover.hide() -- racer is on screen now; drop the handoff cover
				return
			end
			task.wait(0.1)
		end
	end)
end

-- How long stop() waits for a zone change to take the screen off its hands before doing it itself.
-- Comfortably past a normal transition (~200ms) and nowhere near long enough to be noticed as a hang.
local SELF_RELEASE = 2

local function stop()
	if not spectating then
		return
	end
	spectating = false
	currentTargetId = nil
	currentMatchId = nil
	LightingController.setSpectating(false) -- back to the lobby look
	UI.setContext("spectate", false, "MatchSpectate") -- bar hides, lobby chrome returns
	Network:FireServer("Spectate", "stop")
	ContextActionService:UnbindAction(ACTION_PREV)
	ContextActionService:UnbindAction(ACTION_NEXT)
	ContextActionService:UnbindAction(ACTION_LEAVE)

	CameraKit.unclaim(CAM_OWNER)
	-- Hand the camera back NOW, before rebinding the kart: resumeOwn yields (it waits on the kart's
	-- Body streaming in), and the view must not sit frozen on the racer we just left for however long
	-- that takes. Unconditional — if we do own a kart its KartCamera simply re-takes the view on its
	-- next step. Deliberately not restoring a saved CameraType either: the saved type is Scriptable
	-- whenever a kart camera was live when spectate began, and putting that back with nothing driving
	-- the camera is exactly what froze the view.
	-- Cover the cut (Leave runs stop() before the server has even been told), but NEVER gate the
	-- hand-back on it. show() does not yield; cover() does, and putting these behind it left
	-- ownSuspended set and the local kart unbound for the length of a fade.
	local token = TransitionCover.show()
	CameraKit.release()
	task.spawn(KartController.resumeOwn) -- its KartCamera claims and takes over once the kart binds

	-- WHOEVER RAISES IT RELEASES IT. The zone change usually does (releaseCover below), but stop() is
	-- reached from seven places and most are not transitions at all -- the watched kart vanishing, a
	-- retarget, a match ending under us. Leave spectate any of those ways and the zone never moves, so
	-- nothing released a manual hold and the screen sat there until the 45s failsafe. Carrying the token
	-- makes this safe to fire late: if a real transition has raised its own cover since, this is a no-op
	-- rather than a screen cleared out from under it.
	task.delay(SELF_RELEASE, function()
		if token then
			TransitionCover.settle(token)
		end
	end)
end

-- The zone-change release, which is the one that knows WHERE we landed and so can hand the screen to
-- the grounded gate at the right moment. stop()'s own delayed release above is the backstop for the
-- exits that never change zone at all; whichever runs first wins and the other is a no-op.
-- Lobby-side only: leaving FOR a match or training hands the screen to that flow's own release.
local function releaseCover(next: string)
	if Zones.isLobbySide(next) then
		TransitionCover.settle()
	end
end

local function cycle(delta: number)
	if not spectating or not currentMatchId then
		return
	end
	-- Stay within the watched match; if no one's left in it (match ended / everyone left), the
	-- spectator drops back to the lobby.
	local list = targetsInMatch(currentMatchId)
	if #list == 0 then
		stop()
		return
	end
	local idx = 1
	for i, e in list do
		if e.userId == currentTargetId then
			idx = i
			break
		end
	end
	idx = (idx - 1 + delta) % #list + 1
	follow(list[idx])
end

local function bindCycle()
	ContextActionService:BindAction(ACTION_PREV, function(_, state)
		if state == Enum.UserInputState.Begin then
			cycle(-1)
		end
		return Enum.ContextActionResult.Sink
	end, false, Enum.KeyCode.Left, Enum.KeyCode.ButtonL1)
	ContextActionService:BindAction(ACTION_NEXT, function(_, state)
		if state == Enum.UserInputState.Begin then
			cycle(1)
		end
		return Enum.ContextActionResult.Sink
	end, false, Enum.KeyCode.Right, Enum.KeyCode.ButtonR1)
	-- K leaves spectate back to the lobby (only bound while spectating, so it doesn't shadow K elsewhere).
	ContextActionService:BindAction(ACTION_LEAVE, function(_, state)
		if state == Enum.UserInputState.Begin then
			MatchSpectateController.Leave()
		end
		return Enum.ContextActionResult.Sink
	end, false, Enum.KeyCode.K)
end

-- Enter spectate for `matchId` (from the board) or any active match (nil, the V key). A lobby player
-- can't see an overlaid match's karts until the server pins them, so we ask the server to pin, then
-- wait for a racer to stream in and follow them — falling back to the lobby if nothing shows up.
local function beginSpectate(matchId: string?, action: string?)
	if inMatch() then
		return -- racing in our own match — keep our view
	end
	local prevMatchId = currentMatchId -- for "switch": wait until the server moves us off this one
	if not spectating then
		local live = if matchId then MatchScene.scene(matchId) ~= nil else anyMatchScene()
		if not live then
			nothingToWatch()
			return
		end
		-- Claim BEFORE suspending: suspendOwn stops the KartCamera, whose deferred hand-back checks
		-- whether anyone owns the camera. Claiming first makes it see us and leave the view alone.
		-- Match-scoped, like every other camera claim taken on a match side: a Global one is exempt from
		-- the MatchCameraScope retire below, which is the ONLY thing that catches a claim whose stop()
		-- never ran -- and a leaked Foreground claim outranks the chase cam for the rest of the session.
		CameraKit.claim(CAM_OWNER, CameraKit.Scope.Match)
		KartController.suspendOwn() -- release our own kart's KartCamera so it doesn't fight the spectate cam
		bindCycle()
	end
	spectating = true
	lastEnterAt = os.clock()
	currentMatchId = matchId
	LightingController.setSpectating(true) -- arena look while watching (we're in the lobby zone)
	UI.setContext("spectate", true, "MatchSpectate") -- show the spectate bar, hide lobby chrome
	spectateGen += 1
	local gen = spectateGen
	TransitionCover.show() -- cover the stream-in until the camera lands on a racer
	-- Pin the match server-side (streams its karts in for us alone), then follow the first racer.
	local serverAction = action or (if matchId then "watchMatch" else "watchAny")
	Network:FireServer("Spectate", serverAction, matchId)
	task.spawn(function()
		for i = 1, 80 do
			if not spectating or spectateGen ~= gen then
				return
			end
			-- A named racer is worth waiting for, but not the whole window: if their kart never streams
			-- (they left between the click and the pin) take whoever is there rather than nobody.
			if i > 40 then
				pendingFocus = nil
			end
			-- For watchAny/watchNext we don't know the match up front — trust the ViewMatchId the server
			-- stamps. For a "switch", wait until it actually moves off the match we were just watching.
			local mid = matchId
			if not mid then
				local v = player:GetAttribute("ViewMatchId")
				v = if typeof(v) == "string" and v ~= "" then v else nil
				if action == "watchNext" and v == prevMatchId then
					v = nil
				end
				mid = v
			end
			if mid then
				currentMatchId = mid
				local list = targetsInMatch(mid)
				local pick = list[1]
				if pendingFocus then
					-- Hold out for the racer we were told to watch rather than settling for the first
					-- kart to stream in, which on a tutorial grid is three bots against one person.
					pick = nil
					for _, entry in list do
						if entry.userId == pendingFocus then
							pick = entry
							break
						end
					end
				end
				if pick then
					pendingFocus = nil
					follow(pick)
					return
				end
			end
			task.wait(0.1)
		end
		if spectateGen == gen then
			if action == "watchNext" and prevMatchId then
				-- No other live match to switch to — stay on the one we were watching.
				currentMatchId = prevMatchId
				local list = targetsInMatch(prevMatchId)
				if #list > 0 then
					follow(list[1])
				else
					stop()
					nothingToWatch()
				end
			else
				stop()
				nothingToWatch()
			end
		end
	end)
end

-- Spectate bar buttons (also K for Leave). Leave → lobby; Play → lobby + open matchmaking; Switch →
-- hop to another live match.
function MatchSpectateController.Leave()
	stop()
end

function MatchSpectateController.Play()
	stop()
	PlayMenu.Open()
end

function MatchSpectateController.SwitchMatch()
	if not spectating then
		return
	end
	beginSpectate(nil, "watchNext")
end

-- Spectate whichever match is live — the world board's "anywhere but a row" click.
function MatchSpectateController.WatchAny()
	beginSpectate(nil)
end

-- Spectate a SPECIFIC match — the world Matches board's per-row button, and the admin panel, which
-- also names WHO in it to follow.
function MatchSpectateController.WatchMatch(matchId: string, focusOwner: number?)
	if typeof(matchId) ~= "string" or matchId == "" then
		return
	end
	pendingFocus = focusOwner
	beginSpectate(matchId)
end

local ARROW_MOTION = { hover = 1.14, press = 0.88, wobble = 6 }

-- The authored ◀/▶/exit controls are display Frames (Active=false), not GuiButtons, so we lay a
-- transparent TextButton over each to capture clicks without editing the authored layout.
local function overlayButton(frame: Instance, onClick: () -> (), motion: { hover: number?, press: number?, wobble: number? }?)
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
	-- The capture is invisible, so the authored art is what has to move.
	UIAnim.bindButton(b, {
		target = frame :: GuiObject,
		hover = motion and motion.hover,
		press = motion and motion.press,
		wobble = motion and motion.wobble,
	})
end

local function bindGui()
	local screen = UI.wait("SpectateUI", 10)
	if not screen then
		warn("[MatchSpectateController] authored SpectateUI not found; spectate UI disabled")
		return
	end
	local nameTab = screen:FindFirstChild("NameTab", true)
	if nameTab then
		local dn = nameTab:FindFirstChild("DisplayName")
		nameLabel = (dn and dn:FindFirstChild("DisplayName")) :: TextLabel?
		nameShadow = (dn and dn:FindFirstChild("Shadow")) :: TextLabel?
		DisplayName.fit(nameLabel)
		DisplayName.fit(nameShadow)
		local main = nameTab:FindFirstChild("Main")
		if main then
			userLabel = main:FindFirstChild("Username") :: TextLabel?
			DisplayName.fit(userLabel)
			local prev = main:FindFirstChild("PreviousPlayer")
			local nxt = main:FindFirstChild("NextPlayer")
			if prev then
				overlayButton(prev, function()
					cycle(-1)
				end, ARROW_MOTION)
			end
			if nxt then
				overlayButton(nxt, function()
					cycle(1)
				end, ARROW_MOTION)
			end
		end
	end
	-- Bottom-bar buttons (visible only while spectating). Switch (authored as the "Spectate" frame) hops
	-- to another live match; Play returns to the lobby and opens matchmaking; Leave returns to the lobby.
	local switchFrame = screen:FindFirstChild("Switch", true) or screen:FindFirstChild("Spectate", true)
	if switchFrame then
		overlayButton(switchFrame, function()
			MatchSpectateController.SwitchMatch()
		end)
	end
	local playFrame = screen:FindFirstChild("Play", true)
	if playFrame then
		overlayButton(playFrame, function()
			MatchSpectateController.Play()
		end)
	end
	local leaveFrame = screen:FindFirstChild("Leave", true)
	if leaveFrame then
		overlayButton(leaveFrame, function()
			MatchSpectateController.Leave()
		end)
	end
end

function MatchSpectateController:Init()
	bindGui()
end

function MatchSpectateController:Start()
	-- The server refuses a spectate request with nothing behind it (dead board row, match emptied out
	-- between the click and the request). Drop straight back to the lobby instead of sitting in an
	-- empty spectate view until the 8s stream-in wait gives up.
	Network.onClient("Spectate", function(reason, layer, focusOwner)
		-- The server started a watch for us (`/spectate`): it can pin the layer, but the camera, the bar
		-- and the cycle keys all live here, so it has to say so rather than just setting the attributes.
		if reason == "watch" then
			if typeof(layer) == "string" and layer ~= "" then
				task.spawn(MatchSpectateController.WatchMatch, layer, focusOwner)
			end
			return
		end
		if reason ~= "none" then
			return
		end
		stop()
		nothingToWatch()
	end)

	-- Spectate is now a zone of its own (ViewMatchId with no MatchId), so leaving it — because the
	-- match ended, because we got pulled into our own race, because we walked into training — runs
	-- stop() exactly once, through one path. This replaces the old "zone == Lobby" hook, which
	-- couldn't see a spectate->match handoff at all and left it to a 3Hz poll.
	Transitions.register("Spectate", {
		zones = { Transitions.Zone.Spectate },
		exit = function(_zone: string, next: string)
			-- STALE EXIT. This zone edge belongs to the spectate we already left: the server only writes
			-- the attribute behind it once its cover ack comes back, so it can arrive AFTER the player
			-- has clicked the panel again. Acting on it tore the fresh session down and told the server
			-- to unpin the match it had just pinned -- "I can't spectate again after leaving". A real
			-- exit inside the grace (the match ended under us) is still caught: the entry's own wait
			-- gives up with no targets, and the kart-gone backstop runs every frame.
			if spectating and os.clock() - lastEnterAt < STALE_EXIT_GRACE then
				return
			end
			stop()
			releaseCover(next)
		end,
		audit = function()
			return if spectating then "still welded to a spectate target" else nil
		end,
	})

	-- Separate owner: a match-scoped camera claim outlives its controller when a match ends without a
	-- clean handoff, and a leaked claim both pins the camera and silences CameraKit's watchdog. Retire
	-- the whole scope on the way out of any match-side zone.
	Transitions.register("MatchCameraScope", {
		zones = { Transitions.Zone.Match, Transitions.Zone.Spectate },
		exit = function()
			CameraKit.retireScope(CameraKit.Scope.Match)
			if not CameraKit.isOwned() then
				CameraKit.release()
			end
		end,
	})

	-- Backstop (~3Hz) for the one case no zone change covers: the kart we're watching vanishes while
	-- we're still legitimately spectating the same match.
	local acc = 0
	RunService.Heartbeat:Connect(function(dt)
		if not spectating then
			return
		end
		acc += dt
		if acc < 0.3 then
			return
		end
		acc = 0
		if currentTargetId and not findKartByOwner(currentTargetId) then
			cycle(1)
			return
		end
		-- Re-take the view if something else left it Scriptable and walked away. The podium showcase does
		-- exactly that: its stopOrbit only calls CameraKit.release() when nobody owns the camera, and we
		-- still hold our spectate claim -- so the shot would sit frozen for the rest of PostRace.
		if currentTargetId and CameraKit.isTop(CAM_OWNER) then
			local camera = workspace.CurrentCamera
			local kart = findKartByOwner(currentTargetId)
			local body = kart and kart:FindFirstChild("Body")
			if camera and body and body:IsA("BasePart") and camera.CameraType ~= Enum.CameraType.Custom then
				camera.CameraType = Enum.CameraType.Custom
				camera.CameraSubject = body
			end
		end
	end)
end

return MatchSpectateController
