--@title: PlayMenuController
--[[@description:
	Drives the Play menu — the authored mode picker at StarterGui.ModalUI.GamemodeHolder that the
	lobby PLAY button opens. One tile per MatchModes row (found by name: "1v1" -> 1v1Button, "ffa" ->
	FfaButton); tapping one fires MatchmakeRequest and hands the screen to the authored "Searching for
	players..." banner (LobbyUI.SearchingForPlayer), which tracks MatchmakeStatus. Registered with
	MenuManager as a grouped modal, so opening a lobby panel closes it and X dismisses it.
	Missing GUI disables it.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local MatchModes = require(Config.MatchModes)
local IconConfig = require(Config.IconConfig)
local Controllers = script:FindFirstAncestor("Controllers")
local SharedFolder = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedFolder:WaitForChild("UIAnim"))
local UI = require(SharedFolder:WaitForChild("UI"))
local MenuManager = require(SharedFolder:WaitForChild("MenuManager"))
local PadHint = require(SharedFolder:WaitForChild("PadHint"))
local Notice = require(SharedFolder:WaitForChild("Notice"))
local UiSound = require(SharedFolder:WaitForChild("UiSound"))
local Transitions = require(SharedFolder:WaitForChild("Transitions"))
local PartyController = require(script.Parent:WaitForChild("PartyController"))

local PlayMenuController = {}

local player = Players.LocalPlayer

local MENU_ID = "PlayMenu"

-- The authored picker offers no channel choice, so every tile queues "global". That is not a
-- restriction: MatchLaunch falls back to running the match right here whenever
-- MatchmakingConfig.MatchPlaceId is unset (and always in Studio), so this is the lobby path today and
-- becomes real cross-server matchmaking the moment a match place is configured — with no UI change.
local CHANNEL = "global"

-- SFX. Open/close/deny reuse the same cues as every other lobby panel so the menu doesn't sound like
-- a different game. The tile HOVER blip matters more here than elsewhere: the cards deliberately don't
-- move, so without it a pointed-at tile answers in glow alone — quiet and high, a tick rather than a
-- note, because six of them sit a cursor-width apart. UiSound throttles globally, so sweeping the row
-- can't stack into a buzz.
local HOVER_CUE, HOVER_VOL, HOVER_PITCH = UiSound.TICK, 0.2, 1.55
local COMMIT_CUE, COMMIT_VOL = "Ability Cast", 0.45 -- queue joined; the repo's generic "action fired"
local DENY_CUE, DENY_VOL, DENY_PITCH = "Ability Denied", 0.35, 0.9
local FOUND_CUE, FOUND_VOL = "Summon Rarity 3", 0.55 -- match found, right before the loading screen

local menu: Frame?
local exitButton: GuiButton?
local rankedButton: GuiButton?
local lobbyHud: Instance?

-- The authored "Searching for players..." banner (LobbyUI.SearchingForPlayer): Background + Main
-- (Title / Mode / Timer) + a corner Cancel. Re-authored 2026-08-10 — the labels outline with a UIStroke
-- now rather than carrying <Name>Shadow twins, and the X is `Cancel`, not `CancelButton`.
local SEARCH_TITLE = "Searching for players..." -- the authored wording; Mode carries the mode name alone
local bannerRoot: Frame?
local bannerTitle: TextLabel?
local bannerMode: TextLabel?
local bannerTimer: TextLabel?
local bannerCancel: GuiButton?
local searchActive = false
local searchStart = 0
local timerRunning = false

local function formatTime(t: number): string
	local s = math.max(0, math.floor(t))
	return string.format("%d:%02d", math.floor(s / 60), s % 60)
end

-- The redesigned banner outlines its text with a UIStroke instead of the <Name>Shadow twin the old art
-- carried, so there is no second copy to keep in step any more — writing the label is the whole job.
local function setBanner(label: TextLabel?, text: string)
	if label then
		label.Text = text
	end
end

-- MATCHMAKING FOCUS -- while you are picking a mode or waiting in the queue, that IS the screen: the
-- currency pill, task strip, hotbar, party dock and every other panel go away until you leave. The
-- blanking itself is UI's `matchmaking` exclusive context; the one thing it can't do is the lobby
-- HUD's own children, because they are Frames inside a whitelisted HUD rather than units of their own
-- — so the ones that were actually up are hidden here and put back on release.
-- QueueCard is deliberately NOT here: the queue card IS the thing the pad is for, and VsHudController
-- owns when it shows (and sizes itself to the station), so this list is everything it replaces.
local FOCUS_HIDES = { "BottomHotbar", "Play", "PartyStrip", "InvitePrompt" }
local hiddenSiblings: { GuiObject } = {}
local focused = false
-- Three things can hold the screen and they overlap: standing on a pad, having the picker open, and
-- waiting in the queue. Reference-counted by reason, or closing the picker while still stood on the
-- pad would hand the lobby chrome back underneath you.
local focusReasons: { [string]: true } = {}

-- Menus other than the picker that are up right now. The queue focus is a LOBBY state that outlives
-- the picker (you stay queued after it closes), so it is the one thing here that can still be holding
-- the screen while the player is looking at a panel — and "queueing" is not the answer to "what am I
-- looking at" once they have opened one. It stands down under any other menu and comes straight back
-- when that closes, because the reasons that raised it are still held.
local otherMenusOpen: { [string]: true } = {}

local function applyFocus()
	local want = next(focusReasons) ~= nil and next(otherMenusOpen) == nil
	if want == focused then
		return
	end
	focused = want
	UI.setContext("matchmaking", want, "PlayMenu")
	if want then
		if lobbyHud then
			for _, name in FOCUS_HIDES do
				local sib = lobbyHud:FindFirstChild(name, true) -- they sit under LobbyHUD.Main now
				if sib and sib:IsA("GuiObject") and sib.Visible then
					sib.Visible = false
					table.insert(hiddenSiblings, sib)
				end
			end
		end
	else
		for _, sib in hiddenSiblings do
			if sib.Parent then
				sib.Visible = true
			end
		end
		table.clear(hiddenSiblings)
		-- Re-resolve the whole registry after handing the siblings back. This restore is a REPLAY of a
		-- list captured when the focus went up, so anything that changed underneath it in between (a
		-- panel opening and closing, another context blanking the screen) leaves the two views of the
		-- lobby disagreeing — and the registry's answer is the correct one. Cheap, and it makes the
		-- release idempotent instead of order-dependent.
		UI.apply()
	end
end

local function setFocus(reason: string, on: boolean)
	focusReasons[reason] = if on then true else nil
	applyFocus()
end

local function hideBanner()
	searchActive = false
	if bannerRoot and bannerRoot.Visible then
		UIAnim.popOut(bannerRoot)
	end
	setFocus("search", false) -- search over; the pad still holds it if you are stood on one
end

-- Only the party leader can call the search off, so a member's X is a button that can only refuse.
-- Re-read on every party change while the banner is up: the crown can move mid-search.
local function refreshCancel()
	if bannerCancel then
		bannerCancel.Visible = PartyController.isLeader()
	end
end

-- Show the top banner and run the elapsed timer until the search ends.
local function startSearch(modeLabel: string)
	searchStart = os.clock()
	searchActive = true
	setFocus("search", true) -- re-queueing from the rematch bar never opens the picker, so raise it here too
	setBanner(bannerTitle, SEARCH_TITLE)
	setBanner(bannerMode, modeLabel)
	setBanner(bannerTimer, "0:00")
	refreshCancel()
	if bannerRoot and not bannerRoot.Visible then
		UIAnim.popIn(bannerRoot)
	end
	if not timerRunning then
		timerRunning = true
		task.spawn(function()
			while searchActive do
				setBanner(bannerTimer, formatTime(os.clock() - searchStart))
				task.wait(0.25)
			end
			timerRunning = false
		end)
	end
end

-- THE COMMIT. The card you picked IS the transition: a copy of it lifts out of the grid and swells
-- over the screen while the panel sinks away underneath, landing on the search banner. A COPY,
-- because the real tile is a UIListLayout child — swelling that one would shove its neighbours
-- across the row on its way out (see TILE_MOTION). The copy answers to no layout, so it can grow as
-- far as it likes.
-- ENTRANCE. Each card flies up into its slot, a beat after the one before, rather than the grid
-- appearing as one block. Wrapping the tiles (see wrapTile) is what makes this possible at all: a
-- card is no longer the layout child, so the layout owns neither its Position NOR its Visible, and
-- both are ours to animate. Position especially — a UIListLayout child ignores it outright, so
-- before the wrap the only entrance available was a scale pop in place.
local PANEL_DROP = 34 -- the panel's own rise; calmer than the cards, since it is the floor they land on
local PANEL_SPRING = { 0.85, 5 }
local TILE_STAGGER = 0.055 -- beat between cards; seven of them, so ~0.35s end to end
local TILE_DROP = 42 -- px below its slot a card starts, ~a quarter of its own height
local TILE_TILT = 6 -- sign ALTERNATES down the list, so the row reads as dealt by hand, not stamped
local TILE_POP = 0.84
local TILE_SPRING = { 0.52, 5 } -- lands with a small overshoot; the card settles, it doesn't stop dead
-- Where wrapTile parks every card inside its holder, and therefore what the entrance springs TO and
-- the exit leaves FROM. Ours by construction, so it doesn't have to be read back off the instance.
local TILE_HOME = UDim2.fromScale(0.5, 0.5)

-- CLOSE. The cards SCATTER — each winds up, then tumbles away — and the panel follows them out.
--
-- Ordered from the card you picked OUTWARD, so committing reads as one movement: the picked card
-- becomes the hero, and the rest fall away from it in a ripple. Closing with X has no origin, so it
-- runs the entrance in reverse instead (last card dealt is first to leave).
--
-- WIND-UP, then fall. The anticipation is not only for looks: it is what makes driving Scale in the
-- second phase safe. The card you close from is hovered, and bindButton's MouseLeave springs Scale
-- back to 1 on the snappy SNAP preset — mid-exit, it would half-undo the very card you are watching.
-- Shutting the panel to input at the top of the close makes that MouseLeave fire at the START, and
-- the wind-up then buys a clear ANTICIPATE_TIME before anything touches Scale, by which point
-- bindButton is done and no further mouse events can reach a non-interactable button. Phase one is
-- still Position + Rotation only, which nothing else drives (TILE_MOTION carries no `wobble`).
local CLOSE_STAGGER = 0.05
local ANTICIPATE = 12 -- px the card gathers UPWARD before it drops
local ANTICIPATE_TIME = 0.09
local ANTICIPATE_SPRING = { 0.9, 9 } -- tight and quick; this is a gather, not a move
local CLOSE_DROP = 70 -- and then it goes, properly
local CLOSE_TILT = 14 -- tumbling, not merely tilted
local CLOSE_SCALE = 0.86 -- receding as it falls, which also keeps it inside the panel it is leaving
local CLOSE_SPRING = { 0.85, 2.8 } -- heavy and slow: the fall is the part worth watching
-- The panel holds still while the cards go, then leaves under its own weight. Hand-rolled rather
-- than sinkOut, whose fade is a flat 0.15s tuned for every other panel in the game — that hard
-- dissolve was most of why this close read as instant no matter how the cards moved.
local CLOSE_LEAD = 0.34
local PANEL_EXIT_DROP = 40
local PANEL_EXIT_SCALE = 0.9
local PANEL_EXIT_SPRING = { 0.9, 3.2 }
local PANEL_FADE = 0.3
-- Set by joinQueue so the scatter knows which card was picked; consumed by the close that follows.
local closeOrigin: number? = nil
-- The panel's authored resting Position, captured before anything has moved it. The exit springs
-- FROM here; riseIn captures the same value independently and springs back TO it.
local menuHome = UDim2.new()
-- Tiles in reading order (top row, bottom row, then Ranked), collected as they bind.
local tileOrder: { GuiButton } = {}
-- Bumped per deal, so re-opening mid-cascade abandons the pending reveals instead of letting them
-- land on top of the new one (or flick a card visible behind a panel that is closing).
local dealGen = 0

local HERO_SCALE = 2.1
local HERO_SPRING = { 0.9, 3 } -- one long accelerating swell; no bounce, it is leaving
local HERO_FADE = 0.3
local HERO_LIFE = 0.45

-- The copy flies in a full-screen host frame, which exists ONLY for the length of the flourish and
-- is torn down with it. Nothing here may outlive the animation: an earlier version cached the host,
-- which parked a full-screen frame over ModalUI for the rest of the session — the flourish played
-- once and every panel under it was behind an invisible sheet from then on.
-- The host earns its keep by being something whose AbsolutePosition we can measure the tile against,
-- rather than hand-correcting the topbar inset and hoping. That measurement needs one frame of
-- layout, hence the Heartbeat wait — the tile's own rect is captured UP FRONT, before the panel
-- starts sinking, so the wait costs nothing.
local function heroLaunch(btn: GuiButton)
	if player:GetAttribute("Setting_ReducedMotion") == true then
		return
	end
	local screen = menu and menu:FindFirstAncestorWhichIsA("ScreenGui")
	local size, at = btn.AbsoluteSize, btn.AbsolutePosition
	if not screen or size.X <= 0 or size.Y <= 0 then
		return
	end

	local host = Instance.new("Frame")
	host.Name = "PlayMenuHero"
	host.BackgroundTransparency = 1
	host.Size = UDim2.fromScale(1, 1)
	host.ZIndex = 50
	host.Active = false
	host.Interactable = false
	host.Parent = screen

	task.spawn(function()
		RunService.Heartbeat:Wait()
		if not host.Parent then
			return
		end
		local copy = btn:Clone()
		-- A picture of a button, not a button: an ImageButton captures the pointer whatever `Active`
		-- says, and this one covers most of the screen while it swells.
		copy.Name = "Hero"
		copy.Active = false
		copy.AutoButtonColor = false
		copy.Interactable = false
		copy.AnchorPoint = Vector2.new(0.5, 0.5)
		copy.Size = UDim2.fromOffset(size.X, size.Y)
		local origin = host.AbsolutePosition
		copy.Position = UDim2.fromOffset(
			at.X + size.X / 2 - origin.X,
			at.Y + size.Y / 2 - origin.Y
		)
		copy.ZIndex = 51
		copy.Parent = host
		UIAnim.scaleTo(copy, HERO_SCALE, HERO_SPRING)
		UIAnim.fadeTree(copy, 1, HERO_FADE)
		task.delay(HERO_LIFE, function()
			host:Destroy()
		end)
	end)
end

local TITLE = "Queue" -- these toasts are about getting into a match, not about the party itself

-- Only the two reasons the client can both SEE and be sure the server agrees with. A pad commitment
-- doesn't replicate, so `pad` is server-only; `spectate` is left out deliberately — MatchmakingService
-- lets a spectator queue, and a client stricter than the server refuses presses that would have worked.
local BLOCKS_QUEUE = { match = true, training = true }

-- The first party member who can't be brought along. The server checks this properly (and names the
-- same reasons back over MatchmakeStatus); this is here so the answer arrives with the press.
local function busyMember(): (string?, string?)
	for _, uid in PartyController.getState().members do
		local why = if uid ~= player.UserId then PartyController.busyWhy(uid) else nil
		if why and BLOCKS_QUEUE[why] then
			local mate = Players:GetPlayerByUserId(uid)
			return (if mate then mate.DisplayName else "A party member"), PartyController.busyLine(why)
		end
	end
	return nil, nil
end

-- The party's ticket belongs to the LEADER, both to take and to give up: one member queueing commits
-- the whole roster, so it needs a single voice. A solo player leads their own party of one, so this is
-- a no-op until you are actually in a group. `quiet` is for the cancels the player did not ask for —
-- opening a panel drops your own search, but a member can't drop the party's, and being told so every
-- time they open the garage is nagging about a rule they didn't break.
local function holdsTicket(quiet: boolean?): boolean
	if PartyController.isLeader() then
		return true
	end
	if not quiet then
		UiSound.play(DENY_CUE, DENY_VOL, DENY_PITCH)
		Notice.fail(TITLE, `Only {PartyController.leaderName() or "the party leader"} can do that`, { icon = IconConfig.LOCK })
	end
	return false
end

-- A party plays as one team, so a mode whose team is smaller than the party has nowhere to seat it:
-- MatchmakingService keeps a group together only where it fits and deals an oversized one across both
-- sides, which is the party racing itself.
local function partyTooBig(mode: MatchModes.Mode): number?
	local size = #PartyController.getState().members
	return if size > mode.teamSize then size else nil
end

local function joinQueue(modeId: string, tile: GuiButton?)
	local mode = MatchModes.byId(modeId)
	if not mode then
		return
	end
	if not holdsTicket() then
		return
	end
	local tooBig = partyTooBig(mode)
	if tooBig then
		UiSound.play(DENY_CUE, DENY_VOL, DENY_PITCH)
		Notice.fail(TITLE, `{tooBig} of you — {mode.label} is {mode.teamSize} per team`, { icon = IconConfig.FLAG })
		return
	end
	local who, what = busyMember()
	if who then
		UiSound.play(DENY_CUE, DENY_VOL, DENY_PITCH)
		Notice.fail(TITLE, `{who} is {what}`, { icon = IconConfig.FLAG })
		return
	end
	UiSound.play(COMMIT_CUE, COMMIT_VOL)
	Network:FireServer("MatchmakeRequest", { action = "join", modeId = modeId, channel = CHANNEL })
	if tile then
		heroLaunch(tile)
		closeOrigin = table.find(tileOrder, tile) -- the close scatters outward from this card
	end
	-- Hand over to the top search banner, THEN close the picker: the banner takes its own hold on the
	-- screen first, so the blanking is continuous — closing first would drop the last hold for a frame
	-- and flash the whole lobby back in behind the panel on its way out.
	startSearch(mode.label)
	-- Committing IS the close, so it keeps the commit cue above and skips the dismissal one.
	MenuManager.close(MENU_ID, true)
end

-- No optimistic hideBanner: the server may refuse (we aren't the leader, or the crown moved since we
-- last heard), and a banner taken down under a queue we are STILL in reads as left while the match is
-- being formed around us. `state = "left"` is what closes it, and the server always sends one.
local function leaveQueue(quiet: boolean?)
	if not holdsTicket(quiet) then
		return
	end
	UiSound.play(UiSound.CLOSE, 0.45)
	Network:FireServer("MatchmakeRequest", { action = "leave" })
end

-- A card waiting its turn is HIDDEN rather than parked below its slot, which is only safe because
-- the holder — not the card — is what the row measures: hiding a layout child would collapse the
-- row and shuffle everything left. Hiding is also why nothing here touches transparency; the panel's
-- own riseIn is already fading the whole tree, and two writers on one property leaves the loser
-- parked wherever it last wrote.
local function dealIn()
	dealGen += 1
	local gen = dealGen
	for _, btn in tileOrder do
		btn.Visible = false
		btn.Interactable = true -- set per card, not inherited from the panel: see dealOut
	end
	for i, btn in tileOrder do
		task.delay(TILE_STAGGER * (i - 1), function()
			if gen ~= dealGen or not btn.Parent then
				return
			end
			btn.Visible = true
			UIAnim.slideIn(btn, Vector2.new(0, TILE_DROP), {
				skipFade = true,
				scale = TILE_POP,
				rotate = if i % 2 == 0 then TILE_TILT else -TILE_TILT,
				preset = TILE_SPRING,
			})
		end)
	end
end

-- Pull the cards back out, last-dealt first, under the panel's own sink. Also abandons a cascade
-- still in flight (the gen bump), so closing mid-deal stops the undealt cards rather than flicking
-- them on behind a closing panel — they were never on screen, so they have nothing to leave.
-- Cards are left displaced afterwards on purpose: dealIn parks every card before it flies it back,
-- so the next open re-homes them and there is no reset to keep in sync with.
-- The beat each card leaves on: nearest the picked card goes first and the ripple travels outward;
-- with no origin (the X button) the entrance simply runs backwards.
local function scatterOrder(n: number, origin: number?): { number }
	local order = {}
	for i = 1, n do
		order[i] = i
	end
	table.sort(order, function(a, b)
		if not origin then
			return a > b
		end
		local da, db = math.abs(a - origin), math.abs(b - origin)
		return if da == db then a < b else da < db
	end)
	return order
end

local function dealOut()
	dealGen += 1
	local gen = dealGen
	local origin = closeOrigin
	closeOrigin = nil
	local n = #tileOrder
	local beat = 0
	for _, i in scatterOrder(n, origin) do
		local btn = tileOrder[i]
		-- Belt and braces with the panel's own Interactable: that one relies on input blocking
		-- inheriting down the tree, and a card that stays clickable while it falls can queue twice.
		btn.Interactable = false
		if i == origin then
			-- The hero copy IS this card now. Leaving the original to tumble as well showed the same
			-- card twice — one swelling, one falling — which is the last thing the commit needs.
			btn.Visible = false
			continue
		end
		if not btn.Visible then
			continue -- never dealt, so it has nothing to leave
		end
		local at = beat * CLOSE_STAGGER
		beat += 1
		local tilt = if i % 2 == 0 then CLOSE_TILT else -CLOSE_TILT
		task.delay(at, function()
			if gen ~= dealGen or not btn.Parent then
				return -- re-opened under us; dealIn owns these cards now
			end
			-- Gather up...
			UIAnim.springTo(btn, {
				Position = TILE_HOME - UDim2.fromOffset(0, ANTICIPATE),
				Rotation = -tilt * 0.25,
			}, ANTICIPATE_SPRING)
			task.delay(ANTICIPATE_TIME, function()
				if gen ~= dealGen or not btn.Parent then
					return
				end
				-- ...and go. Scale is safe to drive from here; see the CLOSE block.
				UIAnim.springTo(btn, {
					Position = TILE_HOME + UDim2.fromOffset(0, CLOSE_DROP),
					Rotation = tilt,
				}, CLOSE_SPRING)
				UIAnim.scaleTo(btn, CLOSE_SCALE, CLOSE_SPRING)
			end)
		end)
	end
end

-- MenuManager owns open/close (grouping, the X key, the blur + `modal` context); this is the render.
local function setOpen(open: boolean)
	local frame = menu
	if not frame then
		return
	end
	if open then
		setFocus("picker", true)
		frame.Interactable = true
		UIAnim.riseIn(frame, PANEL_DROP, PANEL_SPRING)
		dealIn()
		return
	end
	-- Shut to input for the whole exit, which now lasts long enough to click through: a second tile
	-- picked off a panel already leaving would queue twice. It also settles the hovered card's
	-- MouseLeave HERE, at the start, instead of it firing halfway through the fall.
	frame.Interactable = false
	dealOut()
	-- The cards get CLOSE_LEAD to themselves before the panel goes; fading the tree over them would
	-- blank them where they stand. Guarded on the generation dealOut just took, so re-opening during
	-- that lead abandons the exit rather than fading out the panel we just raised.
	local gen = dealGen
	task.delay(CLOSE_LEAD, function()
		if gen ~= dealGen or not frame.Parent then
			return
		end
		UIAnim.springTo(frame, { Position = menuHome + UDim2.fromOffset(0, PANEL_EXIT_DROP) }, PANEL_EXIT_SPRING)
		UIAnim.scaleTo(frame, PANEL_EXIT_SCALE, PANEL_EXIT_SPRING)
		-- fadeTree carries its own generation stamp, so a riseIn landing mid-fade abandons this one
		-- and its onDone never fires — which is what keeps the hide below from stealing a re-open.
		UIAnim.fadeTree(frame, 1, PANEL_FADE, function()
			frame.Visible = false
			-- Undo the fade now that nothing can see it. This close is hand-rolled rather than sinkOut,
			-- and leaving the tree parked at fully-transparent is what made the panel come back with
			-- pieces missing (most visibly the mode labels) after a while on mobile — see clearFade.
			UIAnim.clearFade(frame)
			-- Released only once the panel is actually gone: the chrome returns with no animation of
			-- its own, so dropping the hold earlier pops the whole lobby in behind a panel still on
			-- screen. riseIn re-homes Position, Scale and the fade on the next open, so nothing here
			-- has to put them back.
			setFocus("picker", false)
		end)
	end)
end

-- Public: open the Play/matchmaking picker from elsewhere (the lobby PLAY button, the rematch bar
-- with no mode to repeat, the spectate bar's Play button).
function PlayMenuController.Open()
	if menu then
		MenuManager.open(MENU_ID)
	end
end

local function onStatus(payload: any)
	if type(payload) ~= "table" then
		return
	end
	if payload.state == "searching" then
		local m = if type(payload.modeId) == "string" then MatchModes.byId(payload.modeId) else nil
		-- Covers being pulled into a search by a party member (no button press here).
		if not searchActive then
			startSearch(m and m.label or "?")
		end
		-- The mode and nothing else. It used to read "2v2 · 1/4"; the headcount is not shown anywhere on
		-- the banner now, so `count`/`needed` on the payload go unread here.
		setBanner(bannerMode, m and m.label or "?")
	elseif payload.state == "starting" then
		searchActive = false
		UiSound.play(FOUND_CUE, FOUND_VOL)
		setBanner(bannerTitle, "Match found! Starting…")
		-- No cover raised here on purpose: an in-lobby match is covered by the zone wipe when the player
		-- is actually moved (TransitionCoverController), and a teleported one by TeleportScreen the
		-- moment MatchLaunch says "launching" — which is the same server tick as this.
		task.delay(1.5, hideBanner)
	elseif payload.state == "left" then
		hideBanner()
	elseif payload.state == "leader" then
		-- Our idea of who leads was stale. The banner is deliberately still up: we are STILL queued, and
		-- the request that would have taken us out was refused.
		UiSound.play(DENY_CUE, DENY_VOL, DENY_PITCH)
		local who = if typeof(payload.name) == "string" then payload.name else "the party leader"
		Notice.fail(TITLE, `Only {who} can do that`, { icon = IconConfig.LOCK })
	elseif payload.state == "party" or payload.state == "member" then
		-- Both are refusals the press normally catches first, so reaching here means the roster changed
		-- underneath it — a member accepting an invite, or walking into a match, while the picker was up.
		searchActive = false
		hideBanner()
		UiSound.play(DENY_CUE, DENY_VOL, DENY_PITCH)
		if payload.state == "party" then
			local m = if type(payload.modeId) == "string" then MatchModes.byId(payload.modeId) else nil
			Notice.fail(TITLE, `{payload.partySize or "You"} of you — {m and m.label or "that mode"} is {payload.teamSize or "fewer"} per team`, { icon = IconConfig.FLAG })
		else
			local who = if typeof(payload.name) == "string" then payload.name else "A party member"
			Notice.fail(TITLE, `{who} is {PartyController.busyLine(payload.why)}`, { icon = IconConfig.FLAG })
		end
	elseif payload.state == "error" then
		searchActive = false
		UiSound.play(DENY_CUE, DENY_VOL, DENY_PITCH)
		setBanner(bannerTitle, "Couldn't queue. Try again.")
		task.delay(1.5, hideBanner)
	end
end

-- "1v1" -> 1v1Button, "ffa" -> FfaButton. Naming the tiles after the config means adding a mode is a
-- MatchModes row plus a tile, with nothing in here to update.
local function tileNameFor(modeId: string): string
	return modeId:sub(1, 1):upper() .. modeId:sub(2) .. "Button"
end

-- The WHOLE card moves — art, glow and label as one object. It couldn't while the tile was itself
-- the UIListLayout child: a UIScale changes AbsoluteSize, so the row re-measured and shoved its
-- neighbours across (0.85 on the first card slid the other two ~17px). `wrapTile` fixes that at the
-- source by giving each card a same-size holder to sit in — the HOLDER is what the row measures, and
-- the card inside it scales as freely as any other button. See wrapTile.
-- The glow images were re-authored so their PEAK (what `lights` flares to) sits 0.5 below the value
-- the designer drew, and this dim offset lands the resting state a touch ABOVE that drawn value. So
-- the panel idles on a slightly stronger version of the original art and a pointed-at card jumps
-- 0.42 of transparency brighter, on top of the movement.
-- Their originals are on each glow's `AuthoredGlow` attribute; restore from there, not from memory.
-- No `wobble`: it would put bindButton on the card's Rotation, which the close exit owns. See the
-- CLOSE block — a hovered card's MouseLeave fires mid-exit and would spring the tilt back out from
-- under it. The press already reads through the scale alone.
local TILE_MOTION = { hover = 1.045, press = 0.97, lightDim = 0.42 }
-- Cards sit 10px apart and a 1.045 grow adds ~5.2px per side, so a hovered card just reaches its
-- neighbour. Every tile is authored at ZIndex 1, so lift the hovered one over the row (ModalUI is
-- ZIndexBehavior.Sibling) rather than letting it slide under the card to its right.
local HOVER_Z = 2

-- The tile's aura, which `lights` parks slightly dim so hovering has somewhere to flare to. The
-- individual ImageLabels, not their GlowsHolder: that holder is a CanvasGroup, whose transparency is
-- GroupTransparency — `lights` would drive BackgroundTransparency on it and light nothing.
local function glowsOf(btn: GuiButton): { GuiObject }
	local out: { GuiObject } = {}
	local overlay = btn:FindFirstChild("Overlay")
	local holder = overlay and overlay:FindFirstChild("GlowsHolder")
	if holder then
		for _, glow in holder:GetDescendants() do
			if glow:IsA("ImageLabel") then
				table.insert(out, glow)
			end
		end
	end
	return out
end

-- Give the card a holder to scale inside, so the row measures the HOLDER (fixed) instead of the card
-- (growing). The row sorts by LayoutOrder and clips nothing, so the holder only has to inherit the
-- footprint; the card then fills it. Idempotent — a second call finds its own holder and leaves it be.
local HOLDER_SUFFIX = "Holder"
local function wrapTile(btn: GuiButton)
	local parent = btn.Parent
	if not (parent and parent:IsA("GuiObject")) or parent.Name == btn.Name .. HOLDER_SUFFIX then
		return
	end
	local holder = Instance.new("Frame")
	holder.Name = btn.Name .. HOLDER_SUFFIX
	holder.BackgroundTransparency = 1
	holder.Size = btn.Size
	holder.Position = btn.Position
	holder.AnchorPoint = btn.AnchorPoint
	holder.LayoutOrder = btn.LayoutOrder
	holder.ZIndex = btn.ZIndex
	holder.Active = false
	holder.Parent = parent
	btn.AnchorPoint = Vector2.new(0.5, 0.5)
	btn.Position = UDim2.fromScale(0.5, 0.5)
	btn.Size = UDim2.fromScale(1, 1)
	btn.Parent = holder
end

-- bindButton has no audio of its own, so the blip rides its own MouseEnter. Mouse-only by nature,
-- which is what we want: touch has no hover, and a tap already gets the commit cue. The same pair of
-- events raises the card over its neighbours for as long as it is grown.
local function bindHoverCue(btn: GuiButton)
	local holder = btn.Parent
	local restZ = if holder and holder:IsA("GuiObject") then holder.ZIndex else nil
	btn.MouseEnter:Connect(function()
		UiSound.play(HOVER_CUE, HOVER_VOL, HOVER_PITCH)
		if restZ then
			(holder :: GuiObject).ZIndex = HOVER_Z
		end
	end)
	btn.MouseLeave:Connect(function()
		if restZ then
			(holder :: GuiObject).ZIndex = restZ
		end
	end)
end

-- No `target`: the motion belongs on the button itself, so the painted art, its glow ring and its
-- label all grow and depress together as one card. Safe now that wrapTile owns the layout footprint.
local function tileOpts(btn: GuiButton)
	local opts = table.clone(TILE_MOTION) :: any
	opts.lights = glowsOf(btn)
	return opts
end

local function addTileEntry(btn: GuiButton)
	table.insert(tileOrder, btn)
end

local function bindModeTiles(grid: Instance)
	for _, mode in MatchModes.List do
		-- Hidden modes are launched by something other than this menu (the tutorial's `beginners`), so
		-- they have no tile by design and must not be warned about as if one went missing.
		if mode.hidden then
			continue
		end
		local btn = grid:FindFirstChild(tileNameFor(mode.id), true)
		if btn and btn:IsA("GuiButton") then
			wrapTile(btn) -- before binding: everything below measures the card in its final home
			UIAnim.bindButton(btn, tileOpts(btn))
			bindHoverCue(btn)
			addTileEntry(btn)
			btn.Activated:Connect(function()
				joinQueue(mode.id, btn)
			end)
		else
			warn(string.format("[PlayMenuController] mode %q has no %s tile; it is unreachable from the menu",
				mode.id, tileNameFor(mode.id)))
		end
	end
end

function PlayMenuController:Init()
	player:WaitForChild("PlayerGui")
	local frame = UI.wait("GamemodeHolder", 10)
	if not frame or not frame:IsA("Frame") then
		warn("[PlayMenuController] ModalUI.GamemodeHolder missing; Play menu disabled")
		return
	end
	menu = frame :: Frame
	menuHome = frame.Position -- before any animation has touched it
	frame.Visible = false
	-- No HudScale: the panel sizes itself off a UIAspectRatioConstraint, and a UIScale on top of that
	-- double-scales it (see docs/responsive-ui.md).

	lobbyHud = UI.wait("LobbyHUD", 10)
	-- The code-built stub picker this replaced. Nothing drives it any more, so make sure a Studio
	-- toggle can't leave it sitting over the authored one.
	local stub = lobbyHud and lobbyHud:FindFirstChild("Panel")
	if stub and stub:IsA("GuiObject") then
		stub.Visible = false
	end

	local grid = frame:FindFirstChild("GamemodesHolder")
	if grid then
		bindModeTiles(grid)
		rankedButton = grid:FindFirstChild("RankedButton") :: GuiButton?
	end
	exitButton = frame:FindFirstChild("ExitButton", true) :: GuiButton?

	local sroot = UI.wait("SearchingForPlayer", 10)
	if sroot and sroot:IsA("Frame") then
		bannerRoot = sroot :: Frame
		bannerTitle = sroot:FindFirstChild("Title", true) :: TextLabel?
		bannerMode = sroot:FindFirstChild("Mode", true) :: TextLabel?
		bannerTimer = sroot:FindFirstChild("Timer", true) :: TextLabel?
		-- Text sizing and wrapping are the ART's, not ours: Mode is authored TextScaled off at 14 with
		-- wrapping disabled, which is what keeps "2v2 · 1/4" on one line. Nothing here writes TextSize,
		-- TextScaled or TextWrapped — a controller doing that fights the designer for the same property.
		-- Renamed `CancelButton` -> `Cancel` in the 2026-08-10 redesign. Both are accepted: this art has
		-- been re-authored under the code more than once, and the only symptom of missing it is a search
		-- with no way out.
		bannerCancel = (sroot:FindFirstChild("Cancel", true) or sroot:FindFirstChild("CancelButton", true)) :: GuiButton?
		-- The authored X was resolved here and never bound, so the only way out of a search was to walk
		-- onto a pad or open a panel. Circle rides the same handler: while the banner is up there is no
		-- menu open and you are not karting, so it is free (it is only the menu-back / ability 3 elsewhere).
		if bannerCancel then
			UIAnim.bindButton(bannerCancel)
			-- Wrapped, never passed directly: Activated hands its handler an InputObject, and PadHint its
			-- own arguments — either would land in `quiet` and silently turn a real press into a no-op.
			bannerCancel.Activated:Connect(function()
				leaveQueue()
			end)
			-- Smaller than the garage badges and pinned to the corner: this button is already a small
			-- round X, so a half-height glyph on it would read as the button rather than a hint about it.
			PadHint.bind(bannerCancel, PadHint.BACK, function()
				leaveQueue()
			end, { scale = 0.55 })
		else
			warn("[PlayMenuController] SearchingForPlayer.Cancel missing; the search cannot be cancelled from the banner")
		end
		sroot.Visible = false
	else
		warn("[PlayMenuController] LobbyUI.SearchingForPlayer missing; search banner disabled")
	end
end

function PlayMenuController:Start()
	if not menu then
		return
	end

	-- Grouped so opening the shop/garage/quests closes the picker (and vice versa), modal for the blur
	-- + chrome drop every other lobby panel gets. freeze = false to match them: it is an overlay you
	-- can walk behind, not a place you go.
	MenuManager.register(MENU_ID, {
		group = "panel",
		-- GamemodeHolder only: the search banner outlives the picker (you stay queued after it closes),
		-- so its visibility is not this menu's to answer for.
		roots = { menu :: Instance },
		modal = true,
		freeze = false,
		setOpen = function(open)
			setOpen(open)
		end,
	})

	-- OPENING ANY OTHER PANEL ENDS THE GLOBAL SEARCH. Two things go wrong without this, and the second
	-- is the one that leaves the lobby broken:
	--   1. You cannot be browsing the garage and committed to a queue that may teleport you out of it.
	--   2. `matchmaking` blanks the screen through UI's exclusive context, but FOCUS_HIDES ALSO hides
	--      LobbyHUD's own children by hand -- they are Frames inside a whitelisted HUD, not units the
	--      context can reason about. Raise a SECOND exclusive over that (the garage's `showcase`) and
	--      the two blankings interleave: whichever releases last restores against a screen the other
	--      already changed, and `hiddenSiblings` hands back a stale list. Dropping the search on the way
	--      in means the two are never up together, which is what makes the restore correct by
	--      construction rather than by ordering luck.
	-- Deliberately NOT limited to the garage: every panel is the player moving on.
	-- The same pass tracks WHICH other menus are up, so the queue focus can stand down under them (see
	-- otherMenusOpen) instead of blanking them.
	MenuManager.observe(function(id: string, open: boolean)
		if id == MENU_ID then
			return
		end
		if open and searchActive then
			leaveQueue(true) -- quiet: they opened a panel, they didn't press Cancel
		end
		otherMenusOpen[id] = if open then true else nil
		applyFocus()
	end)

	-- Standing on a matchmaking pad IS the matchmaking state, whether or not the picker is up: the
	-- screen clears the moment you step on and comes back when you step off. Zone-driven rather than
	-- hooked onto the pad itself, so it holds for every way in (pad, PLAY button, party pull, rematch).
	Transitions.register("PlayMenu", {
		zones = { Transitions.Zone.Queue },
		enter = function()
			setFocus("pad", true)
		end,
		exit = function()
			setFocus("pad", false)
		end,
		audit = function()
			return if focusReasons.pad then "matchmaking focus still held for the pad" else nil
		end,
	})

	-- A search can be running with NO pad under you (re-queueing from the rematch bar raises "search"
	-- on its own), so the Queue owner above never sees that one end. Leaving the lobby side entirely is
	-- the moment every matchmaking reason is definitely over. Without this the reason stays held,
	-- `matchmaking` stays raised, and its whitelist keeps the queue chrome on screen through TRAINING
	-- with everything else blanked behind it — the picker that "gets stuck on the screen".
	-- The picker itself is not cleared here: UIController closes every menu on the same transition,
	-- and clearing the reason out from under a menu that is somehow still up would drop the context
	-- while its UI is still on screen.
	Transitions.register("PlayMenuSearch", {
		zones = { Transitions.Zone.Lobby, Transitions.Zone.Queue, Transitions.Zone.Garage },
		exit = function()
			hideBanner()
		end,
		audit = function()
			local held = {}
			for reason in focusReasons do
				table.insert(held, reason)
			end
			if #held == 0 then
				return nil
			end
			table.sort(held)
			return "matchmaking focus still held: " .. table.concat(held, ", ")
		end,
	})

	if exitButton then
		UIAnim.bindButton(exitButton)
		exitButton.Activated:Connect(function()
			MenuManager.close(MENU_ID)
		end)
	end

	-- Ranked has no backend yet (no rating, no separate pool), so the tile is authored with a
	-- COMING SOON scrim and says so rather than dropping the player into a casual queue that looks ranked.
	if rankedButton then
		wrapTile(rankedButton)
		UIAnim.bindButton(rankedButton, tileOpts(rankedButton))
		bindHoverCue(rankedButton)
		addTileEntry(rankedButton) -- last beat of the deal, sitting beside the two mode rows
		rankedButton.Activated:Connect(function()
			UiSound.play(DENY_CUE, DENY_VOL, DENY_PITCH)
			Notice.fail("Ranked is coming soon.", nil, { icon = IconConfig.TROPHY })
		end)
	end

	-- bannerCancel is bound where it is resolved, in Init. It used to be bound a SECOND time here, so
	-- every press fired two leave requests and played the close cue twice over itself.

	-- The crown can move while the banner is up — the leader disconnecting promotes someone mid-search,
	-- and the X has to appear for whoever inherits it.
	PartyController.observe(function()
		if searchActive then
			refreshCancel()
		end
	end)

	Network.OnClientEvent("MatchmakeStatus"):Connect(onStatus)
end

return PlayMenuController
