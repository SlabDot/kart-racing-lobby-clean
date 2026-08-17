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

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local NoticeConfig = require(Config.NoticeConfig)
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

-- THE PANEL IS THE ONLY THING THAT MOVES. It rises in and sinks out as one object — the same
-- entrance and exit every other lobby panel gets (riseIn / sinkOut), so the picker opens and closes
-- like the shop and the garage rather than in a voice of its own. The cards ride it.
-- Deliberately NOT a per-card cascade: an earlier version dealt the tiles in one at a time and
-- scattered them on the way out, which put the better part of a second between the press and the
-- screen answering, twice, on a menu whose whole job is two clicks.
local PANEL_DROP = 34
local PANEL_SPRING = { 0.85, 5 }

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
		Notice.fail(NoticeConfig.fill(NoticeConfig.Say.OnlyThey, { who = PartyController.leaderName() or "the leader" }), { icon = IconConfig.LOCK })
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

local function joinQueue(modeId: string)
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
		Notice.fail(NoticeConfig.fill(NoticeConfig.Say.PartyTooBig, { mode = mode.label }), { icon = IconConfig.FLAG })
		return
	end
	local who, what = busyMember()
	if who then
		UiSound.play(DENY_CUE, DENY_VOL, DENY_PITCH)
		Notice.fail(NoticeConfig.fill(NoticeConfig.Say.PlayerBusy, { who = who, why = what }), { icon = IconConfig.FLAG })
		return
	end
	UiSound.play(COMMIT_CUE, COMMIT_VOL)
	Network:FireServer("MatchmakeRequest", { action = "join", modeId = modeId, channel = CHANNEL })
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
		return
	end
	-- Shut to input for the exit: a second tile picked off a panel already leaving would queue twice.
	frame.Interactable = false
	-- The focus is released by the exit LANDING, not by the press: the chrome returns with no
	-- animation of its own, so handing it back earlier pops the whole lobby in behind a panel still on
	-- screen. sinkOut skips its finish when a riseIn takes the node over mid-exit, which is exactly
	-- when the hold should stay — the picker is back up.
	UIAnim.sinkOut(frame, PANEL_DROP, function()
		setFocus("picker", false)
	end)
end

-- Public: open the Play/matchmaking picker from elsewhere (the lobby PLAY button, the rematch bar
-- with no mode to repeat, the spectate bar's Play button).
function PlayMenuController.Open()
	if menu then
		MenuManager.open(MENU_ID)
	end
end

-- Queue a mode with NO PICKER, banner and all. For onboarding: the first race's last beat is "press
-- Play", and a wall of nine modes is not what a player who has raced exactly once should have to read
-- to answer it. Everything the tiles check still runs (party leader, party too big for the mode).
function PlayMenuController.Queue(modeId: string)
	joinQueue(modeId)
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
		Notice.fail(NoticeConfig.fill(NoticeConfig.Say.OnlyThey, { who = who }), { icon = IconConfig.LOCK })
	elseif payload.state == "party" or payload.state == "member" then
		-- Both are refusals the press normally catches first, so reaching here means the roster changed
		-- underneath it — a member accepting an invite, or walking into a match, while the picker was up.
		searchActive = false
		hideBanner()
		UiSound.play(DENY_CUE, DENY_VOL, DENY_PITCH)
		if payload.state == "party" then
			local m = if type(payload.modeId) == "string" then MatchModes.byId(payload.modeId) else nil
			Notice.fail(NoticeConfig.fill(NoticeConfig.Say.PartyTooBig, { mode = m and m.label or "that mode" }), { icon = IconConfig.FLAG })
		else
			local who = if typeof(payload.name) == "string" then payload.name else "A party member"
			Notice.fail(NoticeConfig.fill(NoticeConfig.Say.PlayerBusy, { who = who, why = PartyController.busyLine(payload.why) }), { icon = IconConfig.FLAG })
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
-- No `wobble`: a tilt on hover is one motion too many on a card that already grows and lights, and
-- the press reads through the scale alone.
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
			btn.Activated:Connect(function()
				joinQueue(mode.id)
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
		rankedButton.Activated:Connect(function()
			UiSound.play(DENY_CUE, DENY_VOL, DENY_PITCH)
			Notice.fail(NoticeConfig.Text.RankedSoon, { icon = IconConfig.TROPHY })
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
