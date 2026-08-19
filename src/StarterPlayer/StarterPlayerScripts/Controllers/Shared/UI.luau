--@title: UI
--[[@description:
	Centralized client UI control point (sits alongside ScreenManager for modal screens and
	MenuManager for toggleable menus). Three concerns, so controllers don't reinvent them:

	  * LAYOUT  — StarterGui is organized into Lobby/Training/Match/Spectate/Shared folders; at
	    runtime these are flattened up to PlayerGui so every name lookup works regardless of nesting.
	  * LOOKUP  — UI.get(name) / UI.wait(name, t): one folder-agnostic way to find any ScreenGui.
	  * VISIBILITY — one declarative registry (UI.Huds) maps each managed ScreenGui to a POLICY; the
	    active CONTEXT set (training / match / spectate / showcase / …) drives show/hide. Controllers
	    flip a context with UI.setContext(name, on); the registry does the rest.

	An EXCLUSIVE context blanks the screen to a whitelist. Which one wins when two are up is decided by
	RECENCY (the last raised), with a short rank table for the handful that must not be — see
	EXCLUSIVE_RANK. Panels never have to appear in a whitelist: MenuManager claims the roots of every
	open menu through UI.addAllowProvider, and a claimed node is exempt from blanking AND keeps its
	container up.

	ADD A NEW UI — pick ONE of:
	  * Authored lobby HUD that should hide while karting → add a line to UI.Huds below.
	  * Code-built / dynamic HUD → call UI.register("MyHud", policy) from its controller's Init.
	Policies:
	  "lobby"            visible only in the idle lobby; hides when ANY context is active (chrome).
	  { keep = {ctx} }   visible in the lobby AND these contexts; hidden in any other.
	  { show = {ctx} }   hidden by default; visible ONLY while one of these contexts is active.
	  "manual"           only force-HIDDEN when a context starts; its own controller decides return.
	See docs/ui-system.md.
]]

local Players = game:GetService("Players")

local HudScale = require(script.Parent:WaitForChild("HudScale"))
-- Reached through ReplicatedStorage rather than Import: UI is built before the import anchor is, and
-- the audit is the only thing here that needs it.
local Log = require(game:GetService("ReplicatedStorage"):WaitForChild("Scripts"):WaitForChild("Log"))
local MatchmakingConfig = require(game:GetService("ReplicatedStorage"):WaitForChild("Config"):WaitForChild("MatchmakingConfig"))

local UI = {}

local player = Players.LocalPlayer

-- Managed ScreenGuis -> visibility policy (see header). The single place to reason about chrome.
UI.Huds = {
	-- Idle-lobby chrome, plus the one exception: the versus strip is a CHILD of this frame, so plain
	-- "lobby" (hidden the moment any context is raised) took it down with everything else the instant
	-- the queue context went up. `keep` reads the same for every other context — modal, showcase,
	-- spectate all still blank it — it only spares it during matchmaking, where its child is the point.
	LobbyHUD = { keep = { matchmaking = true } },
	-- The queue board (who else is forming a match). Chrome, except while YOU are queueing: watching
	-- the other stations fill is the point of it, so it survives `matchmaking` like the versus strip.
	QueueBoard = { keep = { matchmaking = true } },
	-- The Volts pill: chrome, and the ONLY wallet in the game (the garage's own currency widget is gone),
	-- so it survives `showcase` -- you are shopping there. It is deliberately NOT kept for match or
	-- training: over a race the wallet is a NOTIFICATION, not chrome, and CurrencyHudController raises it
	-- for a couple of seconds per payout and takes it away again. Listing those contexts here made this
	-- pass show it at the start of every race, a frame before the controller's onChanged hid it again --
	-- subscribers run AFTER the visibility loop below, so a `keep` the controller disagrees with is a
	-- guaranteed flash. Its LobbyUI container DOES keep them, or there would be nothing to raise.
	-- NOT kept for `showcase` any more: the garage authors its own VoltPill and CurrencyHudController
	-- binds the balance to that one while the garage is up, so keeping this would put two wallets on
	-- screen. It is still chrome everywhere else, and deliberately not kept for match or training —
	-- over a race the wallet is a NOTIFICATION, raised by the controller for a couple of seconds per
	-- payout and taken away again. Listing those contexts here made this pass show it at the start of
	-- every race, a frame before the controller's onChanged hid it again: subscribers run AFTER the
	-- visibility loop, so a `keep` the controller disagrees with is a guaranteed flash.
	CurrencyHUD = "lobby",
	-- Container: the lobby panels (ShopPanel / BackpackPanel / QuestsPanel) plus the lobby chrome all
	-- live in this one ScreenGui as Frames — each drives its own Visible, so the ScreenGui only has to
	-- follow the context. SettingsPanel deliberately sits in SharedUI instead: it is reachable from the
	-- topbar in EVERY zone, and anything parented here is dark the moment a non-lobby context is up.
	-- It must NOT be plain "lobby": MenuManager raises the
	-- `modal` context when a panel opens, which is exactly what hides the chrome above — and that
	-- would take the container, and the open panel with it, down too. `keep` survives modal and
	-- nothing else, so a match/vote/spectate still blanks the whole thing.
	-- Not "manual" either: that only ever forces OFF (nil once the context clears) and nothing sets
	-- Enabled = true on it any more, so the lobby would stay dark after the first match.
	-- `matchmaking` is kept for the same reason `modal` is, and it bites the same way: the versus strip
	-- and the search banner live INSIDE this container, so letting the queue context blank it takes the
	-- one thing the pad exists to show down with it. A context whose whitelist names anything in here
	-- has to be listed, or the exclusive pass never gets a say.
	-- `showcase` is the third for exactly that reason: the Volts pill is a Frame in here, and the garage
	-- whitelists it. Disabling the container would take the pill down with it however the pill's own
	-- policy reads — the container's answer always wins, because it is the thing being switched off.
	-- Everything else in here still goes dark in the garage: each child is a unit the exclusive pass
	-- hides on its own.
	-- `match` and `training` are here for the same reason `showcase` is, and only for that reason: the
	-- Volts pill is a Frame in this container and its own policy keeps it in both. The container's
	-- answer always wins, so the pill's would never have been asked. Every other child is a registered
	-- unit whose own policy is plain chrome, so they still go dark.
	-- `stockShop` and `profile` for one child only, the same way `showcase` is here for the Volts pill:
	-- both whitelist the search banner, which lives in this container, and a disabled container is never
	-- asked. Their other children stay dark — each is a unit the exclusive pass hides on its own.
	LobbyUI = { keep = { modal = true, matchmaking = true, showcase = true, match = true, training = true,
		stockShop = true, profile = true } },
	-- KartsGarage is the garage (2D design) — fully owned by KartShowcaseController, which enables it on
	-- Open and disables it on Close. It must NOT be chrome, or the showcase context would hide itself.
	-- The PLAY button + party dock live in LobbyHUD (chrome above). The mode picker itself is
	-- GamemodeHolder in the ModalUI container — a full-screen modal, so it belongs with the other
	-- modal screens rather than inside the lobby chrome it covers.
	-- Settings is a TopbarPlus icon in the real Roblox topbar now (not managed here).
	-- The daily-task strip is lobby-only, so it clears out once training starts. The training button is
	-- now an EXIT only — you enter by walking into the TpTraining doorway, so it has no lobby job left.
	-- TrainingButtonController owns which variant (full Action / phone ActionCompact) shows.
	TasksFrame = "lobby",
	-- Parked until the authored exit UI lands: an empty `show` never matches a context, so the button
	-- stays down everywhere. Leaving training is L (TrainingController) or the exit gate until then.
	TrainingButton = { show = {} },
	-- Authored spectate bar (driven by MatchSpectateController, which binds its ◀/▶/exit + name) —
	-- present only while actively spectating.
	SpectateUI = { show = { spectate = true } },
	-- Authored map-vote screen (driven by VotingController) — present only during a vote.
	MapVoting = { show = { vote = true } },
	-- Ability kill-feed (ActionFeedController): racing chatter, so it stays down in the lobby and in
	-- training even though hits are reported there too. A Frame inside the `Actions` container below.
	-- Up while SPECTATING as well — a watcher is being shown the race, and the feed is part of the race.
	ActionFeed = { show = { match = true, spectate = true } },
	-- The Tab player list (LeaderboardController), which replaced the Roblox one. "manual" is exactly
	-- right: any context starting closes it, and only Tab or its own X ever opens it again — it must
	-- never come back on its own over a match, the garage or a panel.
	Leaderboard = "manual",
	-- Another player's profile card. Not "manual": that is only ever forced OFF, and the `profile`
	-- context below both hides the rest of the screen AND has to leave this one standing.
	PlayerProfileUI = { show = { profile = true } },
	-- The garage's floor strip — a frame in the shared ModalBackgrounds screen (DisplayOrder -1000, so
	-- every background sits under everything). `show` and not chrome: it is the room's own background
	-- and has no business behind the lobby. This drives its Visible; its SCREEN is whitelisted under
	-- `showcase` below, because the exclusive pass blanks every ScreenGui it isn't told about and that
	-- would take the frame down however this policy reads.
	-- Do NOT also give it a MenuDef backdrop: ModalBackdrop owns the Visible of any frame it is asked
	-- for, and two owners on one frame is the bug this whole screen has already had once.
	GarageBackground = { show = { showcase = true } },
}

-- CONTAINERS — a merged ScreenGui whose top-level Frames are the real HUDs/panels. StarterGui used to
-- carry one ScreenGui per HUD (30+ of them); now related ones share a container and each is a Frame
-- named exactly as its old ScreenGui was, so UI.get/wait and the UI.Huds keys above are unchanged —
-- they just resolve to a Frame, and we drive Visible instead of Enabled.
-- Listing a ScreenGui here means "the units to reason about are my children, not me": an exclusive
-- context hides those Frames individually rather than blanking the whole container (Scoreboard has to
-- survive `spectate` while the rest of the match HUD hides).
-- StarterGui is grouped into four ZONE folders, flattened to PlayerGui at boot (see LAYOUT below), and
-- within them the screens are ordered by z-band:
--   Lobby/  ModalBackgrounds(-1000) LobbyUI(-1) Leaderboard(0) KartsGarage(8)
--   Match/  MatchTop(30) Actions(30) MatchUI(30) OtherPlayers(30) WinPanel(60) HitVignette(90)
--   Shared/ SharedUI(35) ModalUI(41) Notice(150) ZoneCover(1e6)
--   Debug/  DebugUI(100)
-- The folder is for whoever opens the Explorer and nothing else — every lookup is by NAME.
-- A container MUST be listed here or an exclusive context blanks the whole thing: `spectate`
-- whitelists Scoreboard/SpectateUI, which are Frames inside MatchUI. Screens that are NOT containers
-- (KartsGarage, HitVignette, Notice, ZoneCover, OtherPlayers, ModalBackgrounds) are each one unit.
UI.Containers = {
	LobbyUI = true,
	MatchUI = true,
	SharedUI = true,
	ModalUI = true,
	WinPanel = true,
	DebugUI = true,
	-- The kill feed's own ScreenGui (it moved out of MatchUI). Listed so the unit an exclusive context
	-- reasons about stays the ActionFeed FRAME, as it was inside MatchUI — and so `enableContainers`
	-- force-enables it, which is the one thing that survives someone toggling it off in Studio.
	Actions = true,
	-- The top race readouts' own ScreenGui, same z-band as MatchUI and split off it for ONE property:
	-- ScreenInsets. MatchUI is CoreUISafeInsets, so its whole coordinate space starts below the Roblox
	-- topbar and nothing in it can begin at the top of the screen. The lap/timer block (top-CENTRE) and
	-- the standings board (top-RIGHT) both want that strip, so both live here; the three topbar icons
	-- that shared the right side — gear, standings, ping — stand themselves down for the match.
	-- ScreenInsets is per-ScreenGui, so wanting two answers means wanting two ScreenGuis; the
	-- alternative is a negative offset in code, which is the one thing docs/responsive-ui says never
	-- to write.
	MatchTop = true,
}

-- ANY Folder under PlayerGui is a layout folder. It used to be a hardcoded name list, and a folder
-- that wasn't on it was skipped in silence: someone grouped the in-game screens under `Game`, which
-- nothing hoisted, so MatchTop / Actions / WinPanel kept the Enabled = false they were authored with,
-- got no HudScale binding, and no respawn re-copy warning. The organising folder is a convenience for
-- whoever opens the Explorer; it must never be load-bearing.
local function isLayoutFolder(node: Instance): boolean
	return node:IsA("Folder")
end

-- An EXCLUSIVE context blanks the screen down to a whitelist: while it's active EVERY other ScreenGui
-- (registered or not — kart HUD, mobile controls, banners, …) is hidden and restored on exit. Spectate
-- shows only its bar for now; add the "top" standings etc. to the whitelist when they exist.
local EXCLUSIVE = {
	-- LoadingScreen stays allowed so the lobby→spectate handoff overlay can cover the stream-in;
	-- Scoreboard is the hold-Tab match board, which we want available while spectating too. The three
	-- race sections are the watched racer's readouts, mirrored off kart attributes by InGameHud — the
	-- ability row is inert there (no fire target, no key badges) and moves off bottom-centre so it can't
	-- be mistaken for your own bar.
	spectate = {
		SpectateUI = true,
		LoadingScreen = true,
		Scoreboard = true,
		ScoreboardSolo = true,
		RaceInfoHud = true,
		MiniLeaderboard = true,
		AbilityBar = true,
	},
	-- Training ability picker: a clean modal — hide all other UI (kart HUD, training chrome, mobile
	-- controls) behind the selector + its backdrop until it's closed. MatchBackdrop is the scrim.
	abilityPick = { SelectorUI = true, MatchBackdrop = true },
	-- The MATCH loadout picker (Selection phase), raised by SelectionController. Same two units as
	-- abilityPick, but a context of its own because it has to outrank whatever the LOBBY left up: this
	-- screen opens straight out of the queue, where `matchmaking` is still held (it tracks being focused
	-- on the queue, which outlives the picker menu — see below). SelectorUI is SELF_OWNED, so a context
	-- that blanks it never hands it back, and the picker stayed dark for the whole match.
	selection = { SelectorUI = true, MatchBackdrop = true },
	-- Race over (PostRace): blank the whole screen down to the end screen — the sections of the authored
	-- WinPanel (Holder = the player card, Result = the win/lose word, WashState = the green/red tint,
	-- Actions = rematch/leave; Banner and Panels are the previous design's, kept so an older place file
	-- still shows its end screen). EVERY section has to be listed by name: this whitelist is what a
	-- renamed section falls off, and the symptom is the section simply never appearing.
	-- Everything else (kart HUD, mobile controls, chrome) hides until the player rematches or leaves.
	-- Set by RematchBarController on the PostRace packet, which lands BEFORE the VICTORY/DEFEAT banner —
	-- so RaceBanner has to be listed or the watcher re-hides it the frame it shows itself and only the
	-- sting survives. It sits in the SharedUI container, so it is a unit of its own here.
	-- Notice rides along for the same reason it does in stockShop below: the rematch outcome ("starting
	-- again", "searching for a match") is the ANSWER to the button the player just pressed, and it can
	-- land before the phase packet that drops this context.
	-- HitVignette for the same reason as RaceBanner, one layer further out: it is the VICTORY/DEFEAT
	-- wash that frames the banner, raised by the same packet this context blanks the screen for.
	-- Banner has no art at the moment (WinnerShowcaseController warns and stands its victory banner
	-- down); the entry stays so the whitelist is ready if it is re-authored. `Panels` was the previous
	-- design's and is gone from every place file — UI.audit reports the difference.
	results = { Holder = true, Result = true, WashState = true, Actions = true, Banner = true,
		RaceBanner = true, Notice = true, HitVignette = true },
	-- The garage is reachable from training (M), where the player keeps their kart — so unlike the
	-- lobby, the driving HUD (ability bar, touch controls, training hint) is live and would sit on top
	-- of the showroom. Blank to the garage itself; ScreenFade covers the open/close either way.
	-- CurrencyHUD rides along: the garage sells things, and its own currency widget was retired in favour
	-- of the one pill. Whitelisting is not enough on its own — its policy above has to keep it too.
	-- GarageBackground is the room's backdrop rather than a HUD, and it is the reason a whitelist entry
	-- is not optional: it renders under everything (DisplayOrder -10), so being blanked here looked like
	-- the art had simply not been added.
	-- ModalBackgrounds is the SCREEN, and it is what has to be named: it is not a UI.Containers entry,
	-- so the unit this pass hides is the whole screen and naming only the GarageBackground frame inside
	-- it blanked the backdrop it was meant to spare. Whitelisting the screen leaves every frame in
	-- there to its own owner — the garage strip to the policy above, the modal art to ModalBackdrop.
	-- SearchingForPlayer rides along here and in stockShop / profile below: a global search keeps
	-- running while the player browses (nothing cancels it any more), and a queue with no banner is a
	-- teleport out of the garage with no warning and no way to cancel it.
	showcase = { KartsGarage = true, ModalBackgrounds = true, ScreenFade = true, SearchingForPlayer = true },
	-- Queueing: the mode picker (GamemodeHolder — 1v1 / 2v2 / … / Ranked) and the search banner are the
	-- only things on screen until the player leaves the queue. LobbyHUD is whitelisted for its QueueCard
	-- child (the queue card the pad exists to show) — PlayMenuController hides the HUD's other children
	-- itself, since they are not units of their own.
	-- Invite Friends (with its scrim) is whitelisted because `matchmaking` tracks being FOCUSED on the
	-- queue — which outlives the picker menu itself, since you stay queued after it closes. The invite
	-- panel is a "panel"-group member now and REPLACES the picker rather than stacking on it (it hands
	-- you back on dismiss), but it still has to be visible while that context is up.
	-- TouchGui is the PlayerModule's own touch controls, and this is the ONE exclusive raised while the
	-- player still drives their character (it comes from standing on the pad, not from a menu, so
	-- nothing calls Controls:Disable). Blanking it left the thumbstick live-but-invisible: it moves the
	-- character off a ContextAction binding, but a disabled ScreenGui sinks nothing, so every drag ALSO
	-- reached the touch camera — walking on a phone panned the view with you.
	-- ModalBackgrounds for the same reason `stockShop` lists it: it is MenuManager's backdrop art at
	-- DisplayOrder -1000, not a HUD, so blanking it opened the picker over the bare world.
	matchmaking = {
		LobbyHUD = true,
		SearchingForPlayer = true,
		GamemodeHolder = true,
		ModalBackgrounds = true,
		InviteFriends = true,
		InviteScrim = true,
		TouchGui = true,
	},
	-- Viewing another player's profile: the card is the whole screen, so the lobby chrome, the daily
	-- tasks strip and the touch controls all clear out behind it. Set by PlayerProfileController.
	-- ModalBackgrounds for the same reason it is listed under stockShop below: it is MenuManager's
	-- backdrop art, not a HUD.
	profile = { PlayerProfileUI = true, ModalBackgrounds = true, SearchingForPlayer = true },
	-- The rotating ability shelf: the shop IS the screen while it's up, so the lobby chrome, the tasks
	-- strip and the currency HUD all clear out behind it. Notice rides along because the shop's own
	-- answers go through it ("Bought X!", "Not enough Volts") -- blanking that would swallow the reply
	-- to the button the player just pressed. Set by StockShopController.
	-- GiftPicker + its scrim ride along too: the gift button is ON a shelf card, so the picker it opens
	-- is part of the shop, not something that replaced it.
	-- ModalBackgrounds for the same reason GarageBackground is listed under `showcase`: it is the art
	-- MenuManager puts BEHIND any modal panel (DisplayOrder -1000), not a HUD, so blanking it read as
	-- the backdrop never having been wired up -- and it flashed on the way out, when the context dropped
	-- and the restore switched it back on underneath its own fade.
	stockShop = { StockShop = true, Notice = true, GiftPicker = true, GiftScrim = true,
		ModalBackgrounds = true, SearchingForPlayer = true },
	-- Finishing the LAST daily task: the strip flies to screen centre over a blurred world for ~3s, so
	-- for those seconds it is the only thing on screen. TasksScrim is its tint — a sibling Frame in the
	-- SharedUI container (see LobbyUIController), so it is a unit of its own here and has to be listed
	-- or the pass blanks the very thing it is dimming behind. Set by LobbyUIController.
	tasksDone = { TasksFrame = true, TasksScrim = true },
}

-- Zoneless: the settings panel is opened from the topbar gear in EVERY zone, so an exclusive context
-- (queue, results, garage, spectate) must not blank it — or the gear that opens it. TopbarPlus builds
-- its own screens at runtime as TopbarStandard / TopbarCentered (+ their Clipped twins).
local function alwaysShown(name: string): boolean
	-- `Notice` is here for the same reason it asserts its own DisplayOrder: a notice is the ANSWER to
	-- something — a purchase, a refusal, an announcement to the whole server — and an answer that lands
	-- behind whatever is on screen was never delivered. Two whitelists named it by hand (results,
	-- stockShop) and every other context blanked it, so an announcement fired while anyone was in the
	-- garage, the queue or a profile card simply did not exist for them.
	-- ZoneCover is the transition cover, and it is the one screen whose whole job is to be in front
	-- of everything else. Blanking it mid-transition switches off the very thing hiding the teleport --
	-- which reads as the cover "flashing" and vanishing on the way into training, because entering
	-- raises an exclusive and the pass took the cover down with the lobby chrome. ScreenFade is
	-- whitelisted by hand under `showcase` for the same reason; this one has to hold under EVERY
	-- context, so it belongs here rather than in six whitelists.
	-- Pointer / KeyHint are the TEACHING overlays (Shared/Pointer, Shared/KeyHint): a click icon parked
	-- on the very tile a screen is asking you to press, and the key caps beside it. Each builds its own
	-- ScreenGui at runtime, and the pass hides every screen it does not recognise — so raising the
	-- ability picker (`selection`, `abilityPick`) switched off the icon pointing INTO it, and creating
	-- the screen mid-context blanked it on arrival (PlayerGui.ChildAdded re-runs this pass). They are
	-- never up unless something is pointing, and Pointer mirrors its target's own visibility, so being
	-- exempt cannot leave one stranded over a screen that has gone.
	-- Spotlight is the same pair of hands as Pointer: the tint AROUND the taught button. It is only up
	-- while something is pointing, and it follows its target's own visibility, so exempting it cannot
	-- strand a dim over a screen that has gone.
	return name == "SettingsPanel" or name == "Notice" or name == "ZoneCover"
		or name == "Pointer" or name == "KeyHint" or name == "Spotlight"
		or string.sub(name, 1, 6) == "Topbar"
end

-- Screens whose visibility is owned by ScreenManager. An exclusive context may blank them, but must
-- never hand them back: a restore behind ScreenManager's back leaves the overlay up with its owner
-- believing it is already down, and requestHide then does nothing — the stuck "ENTERING SPECTATE"
-- screen after a watched match ends.
local SELF_OWNED = { LoadingScreen = true, SelectorUI = true }

-- Which scale slider a screen follows. Only screens that DON'T attach themselves need naming: a
-- controller calling HudScale.attach with its own group and reference size keeps ownership.
local HUD_GROUP = {
	KartHUD = true,
	AbilityBar = true,
	MobileControls = true,
	MobileSteer = true,
	MobileJoystick = true,
	KeybindHints = true,
	TrainingHud = true,
	Countdown = true,
	RaceInfoHud = true,
	MiniLeaderboard = true,
	Scoreboard = true,
	ScoreboardSolo = true,
	ActionFeed = true,
	GunnerFire = true, -- the back-seat rider's fire button: gameplay control, not chrome
	Cue = true, -- the tutorial key prompt (Tutorial/CueCard): read over the road while driving
}

local pg: Instance? = nil
local changedSubs: { () -> () } = {}
local activeContexts: { [string]: boolean } = {}
local exclusiveHidden: { [Instance]: boolean } = {} -- nodes (ScreenGui or Frame) we force-hid for an exclusive context

-- Nodes whose visibility belongs to a CONTROLLER rather than a policy — every panel in this game, since
-- they are whitelist entries and not UI.Huds entries. The restore pass below cannot tell "I hid this"
-- from "its owner closed it while I had it hidden" (both are just a hidden node), so it asks the owner.
-- See UI.own for what that fixes.
local ownedNodes: { [Instance]: () -> boolean } = {}

-- False only when a claim exists AND says the node should be down. Unclaimed nodes (the kart HUD,
-- mobile controls, banners) keep the restore-everything behaviour, which is right for them.
local function wantedByOwner(node: Instance): boolean
	local fn = ownedNodes[node]
	if not fn then
		return true
	end
	local ok, want = pcall(fn)
	return not ok or want == true
end
local initialized = false

local function gui(): Instance?
	pg = pg or player:FindFirstChild("PlayerGui")
	return pg
end

-- When the authored StarterGui batch arrived, stamped off the LAST container to land. Before that, a
-- name missing from PlayerGui simply hasn't been copied yet; after it, that name is almost certainly
-- never coming — and telling those two apart is the whole difference between a wait worth making and a
-- timeout worth skipping. See UI.wait.
-- Keying off the FIRST container was wrong: the copy is one batch but the containers replicate in
-- Explorer order, and the heavy ones trail. SharedUI and ModalUI (~2k descendants each) are last, so
-- their children — the ability bar, the currency pill, the mode picker, the gift panel — were being
-- declared missing while they were still in flight, which disabled those controllers for the session.
local authoredAt: number? = nil
local firstContainerAt: number? = nil
local landedContainers: { [string]: boolean } = {}
local landedCount = 0

local containerTotal = 0
for _ in UI.Containers do
	containerTotal += 1
end

-- A container that is absent for good — deleted in Studio, never authored in this place — would
-- otherwise hold the batch open forever and charge every UI.wait its full timeout, which is the stall
-- this whole mechanism exists to avoid. Generous: it only has to outlast the slowest honest copy.
local BATCH_DEADLINE = 8

local function markAuthored(node: Instance)
	if authoredAt ~= nil or not UI.Containers[node.Name] or landedContainers[node.Name] then
		return
	end
	landedContainers[node.Name] = true
	landedCount += 1
	firstContainerAt = firstContainerAt or os.clock()
	if landedCount >= containerTotal then
		authoredAt = os.clock()
	end
end

local function batchLanded(): number?
	if authoredAt then
		return authoredAt
	end
	if firstContainerAt and os.clock() - firstContainerAt >= BATCH_DEADLINE then
		local missing = {}
		for name in UI.Containers do
			if not landedContainers[name] then
				table.insert(missing, name)
			end
		end
		warn(`[UI] container(s) never arrived after {BATCH_DEADLINE}s: {table.concat(missing, ", ")} — `
			.. "treating the batch as landed")
		authoredAt = os.clock()
		return authoredAt
	end
	return nil
end

-- How long after the batch lands a straggler still gets. The copy is one engine operation, so its
-- children land within a frame or two of each other; this is slack, not a real expectation.
local MISSING_GRACE = 0.75

-- Named once each, so a deleted screen is a line in the log instead of a controller that silently
-- does nothing for the rest of the session.
local reportedMissing: { [string]: boolean } = {}

-- Resolved UI.Huds nodes. Zone flips are frequent enough now that a full recursive PlayerGui walk per
-- registry entry per apply() is the hot cost. An entry is only trusted while it is still UNDER
-- PlayerGui -- a Frame whose container was destroyed keeps a non-nil Parent, so `.Parent` is not a
-- sufficient liveness test; `hoist` drops the whole cache so a re-copied screen wins over the old one.
local hudCache: { [string]: Instance? } = {}

-- NEAREST WINS. Roblox's recursive FindFirstChild is DEPTH-first: it commits to the first branch and
-- hands back whatever namesake it meets down there, so which of two same-named frames you get depends
-- on sibling order in the Explorer. Every unit this module addresses is a ScreenGui or one of its
-- top-level Frames, and an incidental namesake -- the `Countdown` label inside a shop panel, the
-- `AbilityBar` copy inside MobileControls, the wrapper that shares its child's name -- is always
-- DEEPER than the one meant. Breadth-first makes that the rule instead of a coincidence, and leaves
-- only a TIE unanswerable; UI.audit reports those.
-- Past the depth any unit lives at there is nothing left to arbitrate, so the C search finishes the
-- job -- a miss otherwise walks the whole tree in Luau, and UI.wait polls it ten times a second.
local NEAREST_DEPTH = 4

local function nearest(root: Instance, name: string): Instance?
	local frontier = { root }
	for _ = 1, NEAREST_DEPTH do
		local below = {}
		for _, node in frontier do
			for _, child in node:GetChildren() do
				if child.Name == name then
					return child
				end
				table.insert(below, child)
			end
		end
		if #below == 0 then
			return nil
		end
		frontier = below
	end
	return root:FindFirstChild(name, true)
end

local function resolveHud(g: Instance, name: string): Instance?
	local cached = hudCache[name]
	if cached and cached:IsDescendantOf(g) then
		return cached
	end
	local found = nearest(g, name)
	hudCache[name] = found
	return found
end

-- LOOKUP --------------------------------------------------------------------

function UI.get(name: string): Instance?
	local g = gui()
	return g and nearest(g, name)
end

function UI.wait(name: string, timeout: number?): Instance?
	local g = pg or player:WaitForChild("PlayerGui")
	pg = g
	local found = nearest(g, name)
	if found then
		return found
	end
	-- Poll rather than wait on DescendantAdded: if nothing is ever added the event never fires and the
	-- timeout is never reached, which hangs the caller's Init past the loader's watchdog.
	local deadline = os.clock() + (timeout or 10)
	while os.clock() < deadline do
		task.wait(0.1)
		found = nearest(g, name)
		if found then
			return found
		end
		-- The batch has landed and this name wasn't in it, so waiting out the rest of the timeout can
		-- only ever return nil. That matters because every controller's Init runs on ONE synchronous
		-- chain: a caller sitting out 10s for a screen that no longer exists charges those 10s to every
		-- controller after it, and to the loading screen, which holds until the loader is done. Two
		-- deleted GUIs were costing twenty seconds of every join between them.
		local landedAt = batchLanded()
		if landedAt and os.clock() - landedAt >= MISSING_GRACE then
			if not reportedMissing[name] then
				reportedMissing[name] = true
				warn(`[UI] {name} is not in PlayerGui and the authored batch has already landed — `
					.. `its controller is disabled for this session`)
			end
			return nil
		end
	end
	return nil
end

-- The non-blocking counterpart to UI.wait, and the one to reach for in new controllers. Two things it
-- can express that UI.wait cannot:
--   * It never sits on the Init chain. Every controller's Init runs in one synchronous chain, so a
--     UI.wait that misses charges its whole timeout to every controller after it.
--   * It survives a RE-COPY. ResetOnSpawn hands the screen back as a NEW instance; a controller that
--     resolved once keeps writing to the destroyed one for the rest of the session (the thing
--     `seenScreens` below can only warn about). onAppear runs again with the new instance.
-- onAppear may return a cleanup function, run when that instance goes away — same shape as Streamable's
-- observeChild, for the same reason: appearing and disappearing is the honest model for authored UI.
type Observer = { name: string, fn: (Instance) -> (() -> ())?, node: Instance?, cleanup: (() -> ())? }

local observers: { [number]: Observer } = {}
local nextObserverId = 0

local function dropObserved(entry: Observer)
	local cleanup = entry.cleanup
	entry.node, entry.cleanup = nil, nil
	if cleanup then
		task.spawn(cleanup)
	end
end

local function refreshObserver(entry: Observer)
	local g = gui()
	if not g then
		return
	end
	-- A destroyed frame keeps a non-nil Parent, so descendancy is the only honest liveness test — the
	-- same reason resolveHud checks it rather than `.Parent`.
	if entry.node and not entry.node:IsDescendantOf(g) then
		dropObserved(entry)
	end
	if entry.node then
		return
	end
	local found = nearest(g, entry.name)
	if not found then
		return
	end
	entry.node = found
	local ok, cleanup = pcall(entry.fn, found)
	if not ok then
		warn(`[UI] observer for {entry.name} errored: {cleanup}`)
		entry.cleanup = nil
	else
		entry.cleanup = if typeof(cleanup) == "function" then cleanup else nil
	end
end

local function refreshObservers()
	for _, entry in observers do
		refreshObserver(entry)
	end
end

function UI.observe(name: string, onAppear: (Instance) -> (() -> ())?): () -> ()
	nextObserverId += 1
	local id = nextObserverId
	local entry: Observer = { name = name, fn = onAppear }
	observers[id] = entry
	refreshObserver(entry) -- already present is the common case; don't make the caller wait a frame for it
	return function()
		local live = observers[id]
		if live then
			observers[id] = nil
			dropObserved(live)
		end
	end
end

-- VISIBILITY ----------------------------------------------------------------

-- Screens this PLACE has no use for (MatchmakingConfig.TutorialSkip.Screens on a tutorial server).
-- Their controllers are skipped, but the art is authored in StarterGui and arrives anyway, so
-- something has to hold them down: nothing may hand one back, ever.
local retired: { [string]: boolean } = {}

-- A managed node is a whole ScreenGui or a Frame inside a container; the two spell "show" differently.
local function setShown(node: Instance, on: boolean)
	if node:IsA("ScreenGui") then
		if on and retired[node.Name] then
			return
		end
		(node :: ScreenGui).Enabled = on
	elseif node:IsA("GuiObject") then
		(node :: GuiObject).Visible = on
	end
end

local function isShown(node: Instance): boolean
	if node:IsA("ScreenGui") then
		return (node :: ScreenGui).Enabled
	elseif node:IsA("GuiObject") then
		return (node :: GuiObject).Visible
	end
	return false
end

local function anyActive(): boolean
	return next(activeContexts) ~= nil
end

-- Resolve a single HUD's Enabled from its policy + the active contexts. `manual` HUDs are only
-- ever forced off (returns nil = "leave Enabled alone" when no context is active).
local function visibleUnder(policy: any): boolean?
	if policy == "lobby" then
		return not anyActive()
	elseif policy == "manual" then
		return if anyActive() then false else nil
	elseif type(policy) == "table" then
		if policy.keep then
			for ctx in activeContexts do
				if not policy.keep[ctx] then
					return false
				end
			end
			return true
		elseif policy.show then
			for ctx in policy.show do
				if activeContexts[ctx] then
					return true
				end
			end
			return false
		end
	end
	return nil
end

-- WHICH EXCLUSIVE WINS. Two of them CAN be up at once -- a spectator whose match ends holds `spectate`
-- while RematchBar raises `results` -- and only one whitelist can be applied, so the tie has to be
-- broken somehow.
--
-- The default is RECENCY: the context raised LAST wins. A fixed ladder answers "which screen matters
-- more" with a guess made when it was written, and it was wrong for every pair its author didn't
-- picture -- opening the shop while stood on a queue pad left `matchmaking` on top, so the panel the
-- player had just asked for was blanked on arrival while its controller went on believing it was open
-- (blur, and nothing else). "The screen you just asked for" is right for every lobby pair and needs no
-- maintenance as screens are added.
--
-- RANK is the short list where recency is NOT the answer, and it overrides it outright:
--   results / abilityPick / spectate -- raised by the ROUND, not by the player. A lobby screen that
--     somehow survives into one of them must not end up sitting over the end screen.
--   tasksDone -- a 3-second flourish, so anything the player is actually doing takes the screen back.
-- Everything unlisted is 0 and competes on recency; that is where new screens belong.
local EXCLUSIVE_RANK: { [string]: number } = {
	-- Above `results`: the end screen of the LAST race must never outrank the picker for the next one.
	selection = 40,
	results = 30,
	abilityPick = 20,
	spectate = 10,
	tasksDone = -10,
}

local contextSeq = 0
local contextRaisedAt: { [string]: number } = {} -- when each active context went up; recency above

-- The active exclusive context with the screen, by (rank, recency). nil if none is up.
local function winningExclusive(): string?
	local best, bestRank, bestSeq = nil, -math.huge, -math.huge
	for ctx in activeContexts do
		if EXCLUSIVE[ctx] then
			local rank = EXCLUSIVE_RANK[ctx] or 0
			local seq = contextRaisedAt[ctx] or 0
			if rank > bestRank or (rank == bestRank and seq > bestSeq) then
				best, bestRank, bestSeq = ctx, rank, seq
			end
		end
	end
	return best
end

local function exclusiveWhitelist(): { [string]: boolean }?
	local ctx = winningExclusive()
	return if ctx then EXCLUSIVE[ctx] else nil
end

-- OPEN MENUS ARE NEVER BLANKED. Registered as a provider by MenuManager (which knows the roots of
-- every open panel) rather than pushed as a set, so the answer is taken live at the moment of each
-- pass -- including from the re-hide watcher below, which fires on a panel that lights up mid-context.
-- Before this, every whitelist had to name by hand each panel that might be opened over it, and the
-- one nobody thought of went dark with its owner believing it was on screen.
local allowProviders: { (node: Instance) -> boolean } = {}

local function allowedByProvider(node: Instance): boolean
	for _, fn in allowProviders do
		local ok, allow = pcall(fn, node)
		if ok and allow then
			return true
		end
	end
	return false
end

local function isAllowed(node: Instance, wl: { [string]: boolean }): boolean
	return wl[node.Name] == true or alwaysShown(node.Name) or allowedByProvider(node)
end

-- The units an exclusive context reasons about: a container contributes its top-level Frames (each is
-- a real HUD), every other ScreenGui contributes itself. Blanking a whole container would take the
-- whitelisted Frames inside it down too.
local function exclusiveNodes(g: Instance): { Instance }
	local out: { Instance } = {}
	for _, s in g:GetDescendants() do
		if s:IsA("ScreenGui") then
			if UI.Containers[s.Name] then
				for _, child in s:GetChildren() do
					if child:IsA("GuiObject") then
						table.insert(out, child)
					end
				end
			else
				table.insert(out, s)
			end
		end
	end
	return out
end

-- A blanked node that turns itself back on has to be caught. This pass runs ONCE per context change,
-- but a HUD is free to show itself at any moment afterwards — and at the end of a race half a dozen
-- controllers react to the same RoundPhase packet, in arbitrary order. Whichever of them runs after
-- this pass put its HUD straight back over the results screen, which is the "sometimes the HUD is
-- still there" bug: not a missing hide, a hide that was overwritten a frame later.
--
-- So while an exclusive is up we WATCH the units and re-hide any that light up. Torn down the moment
-- the context clears, so nothing is left listening in the common case.
local exclusiveWatch: { RBXScriptConnection } = {}

local function stopWatching()
	for _, conn in exclusiveWatch do
		conn:Disconnect()
	end
	table.clear(exclusiveWatch)
end

-- While an exclusive context is active, hide every node not on its whitelist (remembering the ones we
-- hid); once it clears, restore exactly those. Runs after the per-HUD policy pass.
-- A node WE blanked, handed back: only if it is still parented, isn't a policy-managed HUD (the policy
-- pass just answered for those), isn't ScreenManager's, and its owner still wants it up.
local function restoreHidden(node: Instance)
	if
		node.Parent
		and UI.Huds[node.Name] == nil
		and not SELF_OWNED[node.Name]
		and wantedByOwner(node)
	then
		setShown(node, true)
	end
end

local function applyExclusive()
	local g = gui()
	if not g then
		return
	end
	local wl = exclusiveWhitelist()
	if wl then
		stopWatching() -- the node set changes between contexts; rebuild rather than accumulate
		for _, node in exclusiveNodes(g) do
			local allowed = isAllowed(node, wl)
			if allowed then
				-- Handing over between two exclusives: a node the OUTGOING context blanked can be on the
				-- incoming one's whitelist, and then it has to come back on — dropping the record alone
				-- left it dark with its controller believing it was open. That is the shop opened while
				-- the queue still held `matchmaking` (it outranks `stockShop`, so the panel was blanked
				-- on arrival): the queue lets go a moment later and nothing ever switched the shop on.
				if exclusiveHidden[node] then
					exclusiveHidden[node] = nil
					restoreHidden(node)
				end
			elseif isShown(node) then
				exclusiveHidden[node] = true
				setShown(node, false)
			end
			if not allowed then
				local prop = if node:IsA("ScreenGui") then "Enabled" else "Visible"
				table.insert(exclusiveWatch, node:GetPropertyChangedSignal(prop):Connect(function()
					-- Only while still blanked, and only for a node that just came ON: our own write
					-- above fires this too, and re-entering would be a loop. Re-asked rather than
					-- captured: a panel opening under this context becomes allowed WITHOUT the node set
					-- changing, and re-hiding it here is what fought its entrance animation.
					local wlNow = exclusiveWhitelist()
					if wlNow and isShown(node) and not isAllowed(node, wlNow) then
						exclusiveHidden[node] = true
						setShown(node, false)
					end
				end))
			end
		end
	else
		stopWatching()
		for node in exclusiveHidden do
			-- A registry-managed HUD was already resolved by the policy pass that ran just above, and its
			-- policy is the newer answer: a spectate bar hidden by `results` must NOT come back when that
			-- clears, because `spectate` is gone too. Restoring it verbatim is what left the spectate bar
			-- (and the Tab list, whose "manual" policy is only ever forced off) parked over the lobby.
			-- wantedByOwner is the same idea one step further out: a claimed node's controller may have
			-- closed it while we had it blanked, and handing it back is how a panel ends up on screen
			-- with its own menu flagged shut (close button dead, because close() early-returns).
			restoreHidden(node)
			exclusiveHidden[node] = nil
		end
	end
end

local function applyHuds()
	local g = gui()
	if not g then
		return
	end
	for name, policy in UI.Huds do
		-- Resolves a ScreenGui or, once merged, the same-named Frame inside a container.
		local s = resolveHud(g, name)
		if s and (s:IsA("ScreenGui") or s:IsA("GuiObject")) then
			local shown = visibleUnder(policy)
			-- A policy can blank a panel from ABOVE: the lobby panels are Frames inside the LobbyUI
			-- container, whose own policy goes dark under any context its `keep` list doesn't name — so
			-- opening one panel over another's context took the whole container, and the panel inside it,
			-- down for the length of the outgoing context. An open menu keeps its container up; the same
			-- claim that exempts it from exclusive blanking answers for this too, instead of every
			-- container's keep list having to name every context a panel might raise.
			if shown == false and allowedByProvider(s) then
				shown = true
			end
			if shown ~= nil then
				setShown(s, shown)
			end
		end
	end
	applyExclusive()
	for _, fn in changedSubs do
		task.spawn(fn)
	end
end

-- For HUDs that drive their own Visible outside the registry (the in-game HUD sections): re-assert
-- after every apply. The exclusive restore above hands a node back EXACTLY as it found it, and the
-- race HUD animates out — so a panel still mid-retract when `results` snapshots the screen is switched
-- back on when that context clears, over the lobby, with its owner believing it is already down.
function UI.onChanged(fn: () -> ())
	table.insert(changedSubs, fn)
end

-- Who is asserting each context. A context stays active until EVERY owner releases it: `spectate` is
-- raised by both the match spectate controller and the legacy race one, and as a plain boolean
-- whichever cleared first switched it off under the other.
local contextOwners: { [string]: { [string]: true } } = {}

local function contextActive(context: string): boolean
	local owners = contextOwners[context]
	return owners ~= nil and next(owners) ~= nil
end

-- For HUDs that drive their own Visible outside this registry (the in-game HUD sections) and so have
-- to know when to stand down. Registry-managed HUDs should use a policy instead.
-- Claim a node whose visibility belongs to a CONTROLLER rather than to a policy, with a predicate for
-- "should this be up right now". The restore pass consults it instead of blindly switching the node
-- back on — and it is asked at RESTORE time, which is the only moment the answer is knowable.
--
-- Every panel in this game is such a node: they are whitelist entries, not UI.Huds entries, so the
-- restore had nothing to go on and could not tell "I hid this" from "its owner closed it while I had
-- it hidden". Both are just a hidden node. So an exclusive that blanked a panel on its way past would
-- switch it back ON when it cleared: enter training with the backpack open (`abilityPick` blanks it,
-- closeGroup closes it underneath), come back, and the backpack is on screen while MenuManager has it
-- down as closed — which is also why its close button did nothing, close() returning early on a menu
-- that is already flagged shut.
function UI.own(node: Instance?, isWanted: () -> boolean)
	if node then
		ownedNodes[node] = isWanted
	end
end

function UI.contextActive(context: string): boolean
	return contextActive(context)
end

-- Is a screen-BLANKING context up? For input-driven HUDs that must not raise themselves over a screen
-- the registry has already cleared down to a whitelist (the Tab leaderboard). Not "any context":
-- training and match are always-on zone contexts, and those are places the board should still open.
function UI.exclusiveActive(): boolean
	return exclusiveWhitelist() ~= nil
end

-- Mark a context active/inactive (training / match / spectate / showcase / …) and re-apply.
-- `owner` is required: it makes a stuck context attributable to whoever never released it.
function UI.setContext(context: string, active: boolean, owner: string)
	if type(owner) ~= "string" then
		error(`UI.setContext("{context}") needs an owner string — see docs/zones-and-transitions.md`, 2)
	end
	local was = contextActive(context)

	local owners = contextOwners[context]
	if not owners then
		owners = {}
		contextOwners[context] = owners
	end
	owners[owner] = if active then true else nil

	local now = contextActive(context)
	activeContexts[context] = now or nil -- derived mirror; the HUD policies read this
	if was ~= now then
		-- Stamped on the RISING edge only, so a second owner joining an already-active context doesn't
		-- shuffle it to the front of the recency order (see EXCLUSIVE_RANK).
		if now then
			contextSeq += 1
			contextRaisedAt[context] = contextSeq
		else
			contextRaisedAt[context] = nil
		end
		applyHuds()
	end
end

-- Exempt a node from exclusive blanking for as long as `fn` says so. MenuManager registers the one
-- provider that matters — "this is a root of a menu that is OPEN" — see allowProviders.
function UI.addAllowProvider(fn: (node: Instance) -> boolean)
	table.insert(allowProviders, fn)
	applyHuds()
end

-- Which exclusive context is currently keeping this node off the screen, or nil if nothing is. For the
-- owner that has just shown something and wants to know whether the player can actually see it —
-- MenuManager audits every panel it opens through this, so a screen that opens into the void is a
-- named warning instead of a blank screen and a bug report.
function UI.blockedBy(node: Instance): string?
	local ctx = winningExclusive()
	if not ctx then
		return nil
	end
	return if isAllowed(node, EXCLUSIVE[ctx]) then nil else ctx
end

-- Register (or replace) a HUD's policy at runtime, then apply it immediately.
function UI.register(name: string, policy: any)
	UI.Huds[name] = policy
	applyHuds()
end

-- Re-assert every managed HUD's policy against the current contexts. `setContext` already does this
-- when a context flips, but call this to correct drift with no context change — e.g. a lobby HUD left
-- disabled in Studio should snap back on the next zone event rather than staying dark at runtime.
function UI.apply()
	applyHuds()
end

-- LAYOUT (flatten) ----------------------------------------------------------

-- Every screen PlayerGui has held this session. A name arriving a SECOND time is a re-copy: the
-- instance the controllers bound at Init has been destroyed under them, so they spend the rest of the
-- session writing Visible on orphans while the live copy sits at whatever Studio authored (dark, for a
-- container). Nothing here can re-bind them, so name it loudly rather than leaving a dead UI to be
-- found in play.
--
-- ResetOnSpawn = false ON THE SCREEN IS NOT THE ANSWER and saying so here sent one debugging session
-- the wrong way: every authored screen already carries it and all seventeen were still re-copied. The
-- engine asks the TOP-LEVEL StarterGui child, and a Folder has no such property, so a screen nested in
-- one is replaced with its folder. ServerInit flattens StarterGui before the first join for exactly
-- this; a name arriving twice now means that flatten did not reach it (added after boot, or nested
-- somewhere it does not walk).
local seenScreens: { [string]: boolean } = {}

local function noteScreen(s: ScreenGui)
	-- Only for screens this module MANAGES, which is the same set as the authored ones. The old test
	-- was the screen's own ResetOnSpawn, and it silently answered false for all seventeen of them --
	-- so the one warn that would have named this never fired. A code-built overlay recreated per use
	-- (SlimeThrowOverlay) is in neither table and is a second instance by design.
	if seenScreens[s.Name] and (UI.Huds[s.Name] ~= nil or UI.Containers[s.Name] ~= nil) then
		warn(`[UI] {s.Name} was re-copied on respawn — it is not a top-level StarterGui child, so ServerInit's flatten missed it; its controllers now hold destroyed frames`)
	end
	seenScreens[s.Name] = true
	table.clear(hudCache)
	if UI.Containers[s.Name] and UI.Huds[s.Name] == nil and not retired[s.Name] then
		s.Enabled = true
	end
end

-- The HUD/menu scale sliders used to reach only the eight code-built HUDs that remembered to call
-- HudScale.attach, so moving them did nothing to the authored screens the player is actually looking
-- at. Bind every authored screen's top-level frames to their group instead (a ScreenGui can't carry a
-- UIScale). Purely multiplicative and 1.0 by default, so the designer's layout is untouched until the
-- player asks. Authored screens only — the runtime ones (the topbar) size themselves.
local autoScaled: { [Instance]: boolean } = {}

-- Code-built screens size themselves (TopbarPlus lays its widgets out against the real topbar
-- inset), so they stay out of this.
local RUNTIME_SCREEN_PREFIXES = { "Topbar", "Menu_" }

local function isRuntimeScreen(name: string): boolean
	for _, prefix in RUNTIME_SCREEN_PREFIXES do
		if string.sub(name, 1, #prefix) == prefix then
			return true
		end
	end
	return false
end

local function autoScale(screen: ScreenGui)
	if autoScaled[screen] or isRuntimeScreen(screen.Name) then
		return
	end
	autoScaled[screen] = true
	local fallback = if HUD_GROUP[screen.Name] then "hud" else "menu"

	-- A full-bleed wrapper (size 1,1 at the screen corner) is not a HUD — it's a canvas the real HUDs
	-- are positioned inside. Scaling IT drags everything toward its corner anchor, which is what made
	-- shrinking look like the HUD flying off. Scale the frames inside instead: each already carries the
	-- anchor for the edge it hugs, so it shrinks in place.
	local function isFullBleed(f: GuiObject): boolean
		local s = f.Size
		return s.X.Scale >= 0.99 and s.Y.Scale >= 0.99 and s.X.Offset == 0 and s.Y.Offset == 0
	end

	local function bindFrame(f: GuiObject, group: string, depth: number)
		if isFullBleed(f) and depth < 2 then
			for _, child in f:GetChildren() do
				if child:IsA("GuiObject") then
					bindFrame(child, if HUD_GROUP[child.Name] then "hud" else group, depth + 1)
				end
			end
			return
		end
		HudScale.autoGroup(f, group)
	end

	local function bind(child: Instance)
		if child:IsA("GuiObject") then
			bindFrame(child, if HUD_GROUP[child.Name] then "hud" else fallback, 0)
		end
	end
	for _, child in screen:GetChildren() do
		bind(child)
	end
	screen.ChildAdded:Connect(bind)
end

-- Every LayerCollector, not just ScreenGuis: a world board is authored as a SurfaceGui and its
-- controller looks for it as a direct child of PlayerGui, so leaving it in the folder stranded it
-- exactly the way the `Game` folder stranded the match HUD. The folder is never load-bearing.
local function hoist(child: Instance)
	local g = gui()
	if not (g and child:IsA("LayerCollector")) then
		return
	end
	table.clear(hudCache)
	markAuthored(child)
	child.Parent = g
	refreshObservers() -- a re-copy lands here; observers re-bind to the new instance
	if not child:IsA("ScreenGui") then
		-- A SurfaceGui draws on a part, in studs: it has no screen-space policy and HudScale would be
		-- scaling world art against a slider meant for the HUD.
		return
	end
	-- A managed screen that (re)appears — e.g. ResetOnSpawn re-copies it into its folder — must
	-- take its POLICY visibility, not whatever Enabled it was authored with, or it can leak.
	if UI.Huds[child.Name] ~= nil then
		local shown = visibleUnder(UI.Huds[child.Name])
		if shown ~= nil then
			setShown(child, shown)
		end
	end
	autoScale(child :: ScreenGui)
end

-- Nested folders are followed too, so no depth of tidying-up in the Explorer can strand a screen.
local function watchFolder(node: Instance)
	if not isLayoutFolder(node) then
		return
	end
	local function take(child: Instance)
		if isLayoutFolder(child) then
			watchFolder(child)
		else
			hoist(child)
		end
	end
	for _, child in node:GetChildren() do
		take(child)
	end
	node.ChildAdded:Connect(take) -- ResetOnSpawn re-copies land back in the folder
end

-- Container ScreenGuis carry their HUDs as child Frames and must stay Enabled: each child drives its
-- own Visible, and exclusive contexts hide those children individually rather than blanking the
-- container. A container left disabled in Studio — as SharedUI was — blanks every HUD inside it (tasks,
-- ability bar, settings, mobile controls) with nothing at runtime to correct it. LobbyUI is exempt: it
-- is ALSO a policy-managed HUD, so applyHuds owns its Enabled.
-- By name AND by class, recursively: a container can still be sitting inside its authoring folder when
-- this runs, and a plain FindFirstChild(name, true) would hand back the first NAMESAKE it met — the
-- `Actions` Frame inside WinPanel rather than the `Actions` ScreenGui beside it — which then failed the
-- IsA check and left the real container dark.
local function findScreen(g: Instance, name: string): ScreenGui?
	for _, d in g:GetDescendants() do
		if d.Name == name and d:IsA("ScreenGui") then
			return d :: ScreenGui
		end
	end
	return nil
end

local function enableContainers(g: Instance)
	for name in UI.Containers do
		if UI.Huds[name] == nil and not retired[name] then
			local s = findScreen(g, name)
			if s then
				s.Enabled = true
			end
		end
	end
end

local function retireScreens(g: Instance)
	for _, d in g:GetDescendants() do
		if d:IsA("ScreenGui") and retired[d.Name] then
			(d :: ScreenGui).Enabled = false
		end
	end
end

-- AUDIT ---------------------------------------------------------------------

-- Screens nothing authors: built at runtime by their own controller, so "no instance yet" is normal.
local RUNTIME_BUILT = {
	LoadingScreen = true, ScreenFade = true, MatchBackdrop = true, TeleportScreen = true,
	Pointer = true, KeyHint = true, Spotlight = true,
	InviteScrim = true, GiftScrim = true, TasksScrim = true,
	TouchGui = true, -- the PlayerModule's own touch controls
	GunnerFire = true, -- built by GunnerController when a duo rider takes the back seat
	MyHud = true, -- the example name in the UI.register docstring
	-- Waiting on art rather than missing it: the policy parks it behind an empty `show` and
	-- TrainingButtonController sits on a UI.observe until the authored exit pill lands.
	TrainingButton = true,
}

-- Every name this module ADDRESSES: a policy key, a container, a whitelist entry, a scale group.
local function addressedNames(): { [string]: boolean }
	local names: { [string]: boolean } = {}
	for name in UI.Huds do names[name] = true end
	for name in UI.Containers do names[name] = true end
	for name in HUD_GROUP do names[name] = true end
	for name in SELF_OWNED do names[name] = true end
	for _, wl in EXCLUSIVE do
		for name in wl do names[name] = true end
	end
	return names
end

-- Authored UI is edited without the code (see docs/ui-system.md), and a name that stops resolving is
-- silent by construction: a policy for a screen that is gone simply never fires, and a whitelist entry
-- that no longer matches blanks the very thing it was meant to spare. One pass, once the batch has
-- landed, turns both into a line in Output.
--
-- The AMBIGUOUS half is what `nearest` cannot answer. A name repeating at DIFFERENT depths is normal
-- and resolved (shallowest wins); what nothing can arbitrate is two namesakes at the SAME depth, where
-- the answer is sibling order in the Explorer. That is the collision worth a line in Output, and
-- reporting it the moment it is authored beats someone spending an evening on a panel that binds the
-- wrong frame.
local audited = false

-- Nothing a player can act on, and it costs a full PlayerGui walk on the join frame, so it runs where
-- the answer is useful: Studio, or a live server deliberately switched to LogVerbose.
function UI.audit()
	if audited or not Log.isVerbose() then
		return
	end
	local g = gui()
	if not g then
		return
	end
	audited = true

	-- How many candidates sit at the SHALLOWEST depth the name occurs at — the population `nearest`
	-- actually chooses between. Anything deeper is already resolved past and is not worth reporting.
	local depth: { [string]: number } = {}
	local atDepth: { [string]: number } = {}
	local function walk(node: Instance, d: number)
		for _, child in node:GetChildren() do
			if child:IsA("GuiObject") or child:IsA("ScreenGui") then
				local best = depth[child.Name]
				if best == nil or d < best then
					depth[child.Name], atDepth[child.Name] = d, 1
				elseif d == best then
					atDepth[child.Name] += 1
				end
			end
			walk(child, d + 1)
		end
	end
	walk(g, 1)

	local orphans, ambiguous = {}, {}
	for name in addressedNames() do
		local tied = atDepth[name]
		if tied == nil then
			if not RUNTIME_BUILT[name] and not isRuntimeScreen(name) then
				table.insert(orphans, name)
			end
		elseif tied > 1 then
			table.insert(ambiguous, `{name} x{tied}`)
		end
	end
	table.sort(orphans)
	table.sort(ambiguous)

	if #orphans > 0 then
		warn(`[UI audit] addressed but not in PlayerGui — the policy/whitelist entry does nothing: `
			.. table.concat(orphans, ", "))
	end
	if #ambiguous > 0 then
		warn(`[UI audit] same name at the same depth, so which one UI.get returns is Explorer order — `
			.. `rename one or resolve through its container: ` .. table.concat(ambiguous, ", "))
	end
end

-- Called ONCE from ClientInit, BEFORE ModuleLoader.Start — so the watcher is connected and the
-- existing ScreenGuis are hoisted before any controller's Init does playerGui:WaitForChild.
-- Idempotent (a stray second call is a no-op).
function UI.init()
	if initialized then
		return
	end
	initialized = true
	local g = player:WaitForChild("PlayerGui")
	pg = g
	if workspace:GetAttribute("TutorialPlace") == true then
		retired = MatchmakingConfig.tutorialSkipSet("Screens")
	end
	-- Seed the roster BEFORE hoisting: hoist reparents folder-nested screens, which fires the handler
	-- below, and a screen we hadn't recorded yet would read as a fresh copy.
	for _, node in g:GetDescendants() do
		if node:IsA("ScreenGui") then
			seenScreens[node.Name] = true
			markAuthored(node) -- the batch can beat UI.init on a warm respawn
		end
	end
	for _, node in g:GetChildren() do
		watchFolder(node)
	end
	-- StarterGui's copy can land AFTER this runs (it is tied to the character, not to PlayerScripts
	-- loading), so binding only what is already here left the authored screens — the ability bar, the
	-- touch cluster, the lobby chrome — with no scale binding at all in the common case.
	g.ChildAdded:Connect(function(node)
		watchFolder(node)
		if node:IsA("ScreenGui") then
			markAuthored(node)
			noteScreen(node)
			autoScale(node)
			if retired[node.Name] then
				(node :: ScreenGui).Enabled = false
			end
			-- A screen landing straight under PlayerGui (rather than in a folder, where hoist does it)
			-- would otherwise keep whatever Enabled Studio authored until the next context flip.
			applyHuds()
			refreshObservers()
		end
	end)
	enableContainers(g)
	retireScreens(g)
	for _, node in g:GetChildren() do
		if node:IsA("ScreenGui") then
			autoScale(node)
		end
	end
	applyHuds()
	refreshObservers()
end

-- The StarterGui copy is tied to the character, so it lands well AFTER UI.init and often after the last
-- controller has Started. Until it does, PlayerGui holds none of the authored screens; the frame it
-- arrives in, every one of them is at whatever Enabled/Visible Studio saved. Boot waits here (see
-- ClientInit) so the loading overlay isn't lifted onto that frame. Returns false if any container was
-- still missing at the timeout — the caller opens anyway rather than trapping the player behind a
-- screen that will never come.
function UI.waitForAuthored(timeout: number?): boolean
	local g = pg or player:WaitForChild("PlayerGui")
	pg = g

	-- Every container, not just one: they replicate in Explorer order and the heavy ones arrive seconds
	-- behind the first. One descendant walk per poll rather than findScreen per name — this runs at 20Hz
	-- over a PlayerGui in the tens of thousands of instances.
	local function containersPresent(): number
		local seen, n = {}, 0
		for _, d in g:GetDescendants() do
			if UI.Containers[d.Name] and not seen[d.Name] and d:IsA("ScreenGui") then
				seen[d.Name] = true
				n += 1
			end
		end
		return n
	end

	local deadline = os.clock() + (timeout or 10)
	local have = containersPresent()
	while have < containerTotal and os.clock() < deadline do
		task.wait(0.05)
		have = containersPresent()
	end

	-- Partial is still worth the pass: one missing container must not cost the other seven their
	-- Enabled fix-up, and the caller opens either way.
	local ok = have > 0
	if ok then
		-- The copy arrives as one batch, but not in one frame; let the rest of it in before the pass.
		task.wait(0.15)
		enableContainers(g)
		UI.audit() -- the one moment everything authored is present and nothing has been hidden yet
	end
	applyHuds()
	return have >= containerTotal
end

return UI
