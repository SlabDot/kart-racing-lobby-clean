--!nonstrict
--@title: RematchBarController
--[[@description:
	Swaps the lobby PLAY button and the post-race bar by context:
	  * LobbyHUD.Play    -- the lobby PLAY button (replaces the old PlayMenu.Dock.OpenButton), now merged
	                        into LobbyHUD next to the PartyStrip; opens the matchmaking panel via
	                        PlayMenuController.Open. Shown in the lobby.
	  * WinPanel.Actions -- shown after a race (on Scoreboard), the button half of the authored win
	                        screen: Rematch + Leave. (The older design split those across
	                        RematchAndLeave / UnavailableAndLeave variants plus a Stats card, and both
	                        shapes still bind — see `flatBar`.) Rematch casts a vote in
	                        the server's RematchService session and reads back "Rematch 2/4"; the match
	                        relaunches once everyone still in it has accepted. Leave cancels the queue —
	                        or, for a spectator (Rematch hidden), stops spectating.
	Cleared back to the lobby on the next Voting/Racing/Intermission phase.

	This half is the LAST beat of the end screen: it flies in after WinStatsController has finished
	dealing its cards, so the result is read before the way off it is offered. Leaving fades the two
	sections that own an exit and cuts the rest.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local MatchLayer = require(Shared.MatchLayer)
local IconConfig = require(ReplicatedStorage.Config.IconConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local PadHint = require(SharedUI:WaitForChild("PadHint"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local ShadowText = require(SharedUI:WaitForChild("ShadowText"))
local StateArt = require(SharedUI:WaitForChild("StateArt"))
local Transitions = require(SharedUI:WaitForChild("Transitions"))
local PlayMenuController = require(Controllers:WaitForChild("Lobby"):WaitForChild("Panels"):WaitForChild("PlayMenuController"))
local GamepadNav = require(Controllers:WaitForChild("System"):WaitForChild("GamepadNavController"))
local Telemetry = require(SharedUI:WaitForChild("Telemetry"))
local DataController = require(Controllers:WaitForChild("DataController"))
local Results = Controllers:WaitForChild("Results")
local WinStatsController = require(Results:WaitForChild("WinStatsController"))
local WinnerShowcaseController = require(Results:WaitForChild("WinnerShowcaseController"))
local MatchSpectateController =
	require(Controllers:WaitForChild("Match"):WaitForChild("MatchSpectateController"))

-- Entrance timing. The wait itself comes from WinStatsController.revealTime(results) — the buttons sit
-- UNDER the podium now, so coming up while the winner's card is still landing reads as interrupting
-- the result rather than following it.
local STACK_LAG = 0.06
local STATS_DROP = 40 -- px the player card falls from
local STACK_RISE = 55 -- px the button bar rises from; it sits BELOW the cards, so it comes up, not in

local RematchBarController = {}

local player = Players.LocalPlayer

local winPanel: Instance? -- StarterGui.WinPanel, the whole end screen
local postScreen: Frame? -- WinPanel.Actions
local playFrame: GuiObject?
local rematchFrame: Frame?
local unavailableFrame: Frame?
local statsFrame: Frame?
-- The current design authors Rematch and Leave as buttons directly under Actions, with no player card
-- and no second "nothing to play again" variant. The variant frames above are the older shape; when
-- they are absent the whole bar is one frame that travels and binds as a unit.
local flatBar = false

local holdingResults = false
-- Do WE want Actions on screen? Read by UI's exclusive restore, which otherwise hands a node it blanked
-- back ON — PLAY AGAIN queues the moment the end screen starts fading, so the search banner's context
-- caught this bar mid-exit and closing that banner put it back over the lobby.
local barUp = false

-- The server's rematch vote for the match we're in (RematchService). `active` is what decides which
-- button variant the win screen shows: with a session we offer the real rematch, without one there is
-- nothing to play again and the screen falls back to opening the Play menu.
local session = { active = false, count = 0, total = 0, mine = false }

-- Was the race that just ended the first one? Then the same slot carries PLAY AGAIN instead: there is
-- no rematch session for a scripted one-off, and "again" for a first-timer means a REAL race, which is
-- the whole thing onboarding is walking them towards.
local tutorialEnd = false

-- THE WIN SCREEN IS UP, said once, and only for a first race. Reported here rather than off the
-- PostRace packet because the packet is ~1.9s before the buttons finish revealing, and the gap between
-- "the race ended" and "there was something to press" is exactly the drop this step exists to measure.
--
-- Client-side because that reveal is not observable from the server. Safe to allowlist: it implies no
-- purchase, reward or race result, so a client that lied could only move its own screen's timing.
local resultsReported = false

local function reportResultsShown()
	if resultsReported or not tutorialEnd then
		return
	end
	resultsReported = true
	Telemetry.step("Tutorial", "ResultsShown")
end


-- Did we WATCH the race that just ended? Then the bar is Leave alone, and Leave means stop spectating
-- rather than exit a match we were never in.
local spectatorBar = false

local function pathTo(root: Instance?, ...): any
	local node: any = root
	for _, name in { ... } do
		if not node then
			return nil
		end
		node = node:FindFirstChild(name)
	end
	return node
end

local function setText(label: TextLabel?, text: string)
	if label then
		label.Text = text
	end
end

-- A Rematch/Leave button, either shape: the current design authors each as the button itself, the
-- older one wrapped it in a same-named frame whose `Main` child was the hit target.
local function buttonIn(frame: Instance?, name: string): GuiButton?
	local node = frame and frame:FindFirstChild(name)
	if node and node:IsA("GuiButton") then
		return node
	end
	return pathTo(node, "Main") :: GuiButton?
end

-- Re-asserted on each Scoreboard, every shape touched: nothing withdraws this half any more (the
-- tutorial relabels it rather than dropping it), but a session that hid it once must not be left
-- without the button for the rest of the session.
local function setRematchShown(shown: boolean)
	for _, frame in { postScreen, rematchFrame, unavailableFrame } do
		local node = frame and frame:FindFirstChild("Rematch")
		if node and node:IsA("GuiObject") then
			node.Visible = shown
		end
	end
end

-- The bar that is actually on screen: the flat Actions section, or the variant frame chosen per match.
local function liveBar(): Instance?
	if flatBar then
		return postScreen
	end
	-- Falls back the same way onScoreboard picks its stack. It used to answer `session.active` alone,
	-- so whenever the two disagreed -- a spectator, or a variant that is not authored -- the label was
	-- written into the frame that stays hidden and the visible button kept its designer placeholder.
	return if session.active then (rematchFrame or unavailableFrame) else (unavailableFrame or rematchFrame)
end

-- WinPanel sections that run their own exit; showLobby's sweep must not cut them short. Result and
-- WashState (the win/lose word and the green/red tint) belong to WinStatsController and fade with it.
local SELF_HIDING: { [string]: true } =
	{ Banner = true, Panels = true, Holder = true, Actions = true, Result = true, WashState = true }
local EXIT_FADE = 0.18
local exitToken = 0

-- Fade the nodes the entrance flew IN (the player card, the button stack) rather than the Actions
-- frame above them: two fades rooted at different ancestors both drive one label's transparency, and
-- whichever loses leaves it parked.
local function hidePost()
	local screen = postScreen
	if not (screen and screen.Visible) then
		return
	end
	exitToken += 1
	barUp = false
	local token = exitToken
	-- Flat: the bar IS the section, so it is the only thing to fade. Otherwise fade the nodes the
	-- entrance flew in rather than the Actions frame above them — two fades rooted at different
	-- ancestors both drive one label's transparency, and whichever loses leaves it parked.
	for _, node in (if flatBar then { screen } else { statsFrame, rematchFrame, unavailableFrame }) do
		if node and node.Visible then
			UIAnim.fadeTree(node, 1, EXIT_FADE)
		end
	end
	task.delay(EXIT_FADE, function()
		if token == exitToken then
			screen.Visible = false
		end
	end)
end

-- The lobby PLAY button, which is ours to raise but not always ours to show: it sits inside LobbyHUD,
-- the one HUD the `matchmaking` whitelist keeps up, so PLAY is the single piece of lobby chrome that
-- CAN come back under the queue. The old match's Intermission lands after PLAY AGAIN has already put us
-- in the search, and that is what put PLAY over the search banner. Re-asserted on every UI pass so a
-- context that swallowed it can't leave the lobby with no way to play.
local playWanted = false

local function applyPlayButton()
	if playFrame then
		playFrame.Visible = playWanted and not UI.exclusiveActive()
	end
end

-- ONE BUTTON, TWO JOBS. PLAY is the piece of lobby chrome that stays up under a search (see
-- applyPlayButton), so during one it is the biggest thing on screen still offering to do what you have
-- already done. It becomes the way OUT instead: the art ships both looks as same-named gradients on the
-- button and on its label (Back = play, Cancel = the red one lifted off the invite's Decline), so this
-- only picks which pair is live -- no colour is written here.
--
-- Only for whoever can actually cancel. A party member's press can do nothing but earn a refusal, so
-- their button keeps saying PLAY and keeps opening the picker.
local PLAY_LABEL, CANCEL_LABEL = "Play", "Cancel"

local function applyPlayLook()
	local frame = playFrame
	if not frame then
		return
	end
	local cancelling = PlayMenuController.CanCancel()
	StateArt.toggle(frame, cancelling, "Cancel", "Back")
	ShadowText.set(frame:FindFirstChild("Title"), if cancelling then CANCEL_LABEL else PLAY_LABEL)
end

local function setPlayWanted(want: boolean)
	playWanted = want
	applyPlayButton()
end

local function showLobby()
	-- Hand the pointer back before anything else: this runs on every way off the screen (a click, the
	-- phase packet, the Transitions backstop), and a cursor left up after the results go drives the
	-- stick into a pointer instead of the kart.
	GamepadNav.releasePointer()
	-- Leaving the end screen: drop the exclusive `results` blanking so the lobby/kart UI comes back.
	UI.setContext("results", false, "RematchBar")
	holdingResults = false
	tutorialEnd = false -- belongs to the screen that is leaving; the next Scoreboard answers again
	resultsReported = false
	spectatorBar = false
	-- Close the WHOLE win screen, not just our buttons. Rematch/Leave fire on the click, which can beat
	-- the phase packet the other two sections hide on — without this the banner + stat cards sit over
	-- the lobby until the next RoundPhase lands.
	if postScreen and postScreen.Visible then
		UiSound.close() -- the whole end screen is leaving, so it gets the standard dismissal cue once
	end
	-- Banner and cards fade themselves out; anything else under WinPanel is cut. Hard-hiding those two
	-- here instead would beat their own exit (they hide on the same phase packet) and blink them out.
	WinnerShowcaseController.dismiss()
	WinStatsController.dismiss()
	hidePost()
	if winPanel then
		for _, section in winPanel:GetChildren() do
			if section:IsA("GuiObject") and not SELF_HIDING[section.Name] then
				section.Visible = false
			end
		end
	end
	setPlayWanted(true)
end

local function fillStats()
	if not statsFrame then
		return
	end
	local head = pathTo(statsFrame, "Main", "PlayerHeadshot") :: ImageLabel?
	if head then
		head.Image = ("rbxthumb://type=AvatarHeadShot&id=%d&w=150&h=150"):format(player.UserId)
	end

	local streak, wins = 0, 0
	pcall(function()
		streak = tonumber(DataController:Get("WinStreak")) or 0
		wins = tonumber(DataController:Get("Wins")) or 0
	end)
	-- Two badges: the one with a flame Icon is the win STREAK; the other is total WINS.
	for _, child in statsFrame:GetChildren() do
		if child.Name == "Streak" then
			local hasIcon = pathTo(child, "Text", "Icon") ~= nil
			local value = tostring(if hasIcon then streak else wins)
			setText(pathTo(child, "Text", "Number", "Title"), value)
			setText(pathTo(child, "Text", "Number", "Shadow"), value)
		end
	end
end

local ACCEPT_FLASH = Color3.fromRGB(255, 214, 110)

-- Is there anything to play again? A rematch is "these people, again", so a session that counts one
-- person (everyone else left, or the match was solo) has no rematch in it -- accepting alone can only
-- fall through to the queue. The button says so instead of taking a press that does nothing.
local function rematchOffered(): boolean
	return session.active and session.total > 1
end

-- The authored "this is off" look, BORROWED rather than computed: the garage already ships one in its
-- Equip/Equipped pair, and a second grey derived some other way reads as a second state. Matched by
-- ROLE, because that look is three ramps -- the plate, its rim and the word each have their own, and
-- pasting the fill ramp onto a label is how a grey button ends up with an unreadable word.
--
-- Colour only. The ramps are opaque at both ends and so is this button: a disabled plate you can read
-- the podium through stops looking like a button at all (same reason the garage tabs grey, never fade).
local authoredRamp: { [UIGradient]: ColorSequence } = {}
local offRamps: { [string]: ColorSequence }? = nil

local function roleOf(g: UIGradient): string
	local p = g.Parent
	if p and p:IsA("UIStroke") then
		return "rim"
	elseif p and p:IsA("TextLabel") then
		return "label"
	end
	return "fill"
end

-- Read off the live garage widget rather than transcribed here, so retinting Equipped in Studio
-- retints this button with it. Cached only once it finds something: a lookup that lands before the
-- zone folders are hoisted would otherwise pin an empty answer for the session.
local function offRampFor(role: string): ColorSequence?
	if not offRamps then
		local garage = UI.get("KartsGarage")
		local equip = garage and garage:FindFirstChild("Equip", true)
		local art: { [string]: ColorSequence } = {}
		local found = false
		for _, d in (if equip then equip:GetDescendants() else {}) do
			if d:IsA("UIGradient") and d.Name == "Equipped" then
				art[roleOf(d)] = d.Color
				found = true
			end
		end
		if not found then
			return nil
		end
		offRamps = art
	end
	return (offRamps :: any)[role]
end

-- Only for a role the Equipped pair doesn't ship: pulled PART of the way to its own luminance so the
-- art keeps its shape and a trace of its hue.
local GREY_MIX = 0.6
local GREY_DIM = 0.95

local function greyOf(seq: ColorSequence): ColorSequence
	local keys = table.create(#seq.Keypoints)
	for i, k in seq.Keypoints do
		local c = k.Value
		local lum = 0.299 * c.R + 0.587 * c.G + 0.114 * c.B
		local mixed = c:Lerp(Color3.new(lum, lum, lum), GREY_MIX)
		keys[i] = ColorSequenceKeypoint.new(k.Time, Color3.new(mixed.R * GREY_DIM, mixed.G * GREY_DIM, mixed.B * GREY_DIM))
	end
	return ColorSequence.new(keys)
end

-- Interactable, not Visible: the slot stays where the eye already found it, and dropping the button
-- would move Leave under the layout mid-screen. It also takes the hover with it, which is the point --
-- a plate that still lifts under the cursor reads as pressable however grey it is.
local function setDisabled(button: GuiButton, off: boolean)
	button.Interactable = not off
	for _, d in button:GetDescendants() do
		if d:IsA("UIGradient") then
			local authored = authoredRamp[d]
			if not authored then
				authored = d.Color
				authoredRamp[d] = authored
			end
			d.Color = if off then (offRampFor(roleOf(d)) or greyOf(authored)) else authored
		end
	end
end

-- "Rematch 2/4" — how many of the people you just raced have accepted. ShadowText, so the twin behind
-- the label carries the same count instead of the designer's placeholder ("Rematch 0/1", which is what
-- the fallback variant has been showing in every mode).
local function refreshRematchLabel()
	local button = buttonIn(liveBar(), "Rematch")
	if not button then
		return
	end
	local dead = not (tutorialEnd or rematchOffered())
	local text = if tutorialEnd
		then "Play Again"
		elseif dead then "Unavailable"
		else ("Rematch %d/%d"):format(session.count, session.total)
	ShadowText.set(button, text)
	setDisabled(button, dead)
end

local OUTCOME_TEXT = {
	-- The relaunch is 2s behind this packet (the old match is still landing everyone in the lobby), so
	-- without a word here the win screen just closes onto the hub and the next match arrives unannounced.
	relaunch = "Rematch starting…",
	requeue = "Not everyone came back. Searching…",
}

local function onRematchStatus(payload: any)
	if type(payload) ~= "table" then
		return
	end
	local outcome = OUTCOME_TEXT[payload.outcome]
	if outcome then
		-- Green only for the rematch that is actually happening. A requeue is the rematch falling
		-- through, and the colour has to say so before the words are read.
		local say = if payload.outcome == "relaunch" then Notice.ok else Notice.fail
		say(outcome, { icon = IconConfig.FLAG })
	end
	local was = session.count
	session.active = payload.active == true
	session.count = tonumber(payload.count) or 0
	session.total = tonumber(payload.total) or 0
	session.mine = payload.mine == true
	refreshRematchLabel()
	-- Someone else accepting is the only news this screen carries while you wait on it, so it lands as
	-- a beat rather than a silent text swap. A rim flash, NOT a punch: every label on this screen is
	-- TextScaled, so a UIScale above one resizes the text, and a spring interrupted by the screen
	-- hiding parks it there — the buttons would come back oversized next match.
	-- Main, not its holder: that is the button carrying the UICorner, so the stroke follows the rounded
	-- shape instead of boxing it.
	local bar = liveBar()
	local button = buttonIn(bar, "Rematch") :: GuiObject?
	if session.active and session.count > was and button and bar and (bar :: any).Visible then
		UIAnim.flash(button, ACCEPT_FLASH)
		UiSound.play(UiSound.TICK, 0.35, 1.25)
	end
end

local function isSpectating(): boolean
	local function attr(name: string): string
		local v = player:GetAttribute(name)
		return if typeof(v) == "string" then v else ""
	end
	return attr(MatchLayer.VIEW_ATTR) ~= "" and attr(MatchLayer.KART_ATTR) == ""
end

-- Every way the bar can decline to appear, said out loud. It is the one part of the end screen with
-- no visual failure mode — a bar that never shows and a bar that was never asked for look identical.
local function skip(why: string)
	warn(`[RematchBar] no Rematch/Leave this race: {why}`)
end

local function onScoreboard(results: any)
	if type(results) ~= "table" or not postScreen then
		skip(if postScreen then "malformed Scoreboard payload" else "WinPanel.Actions missing")
		return
	end
	-- A watcher gets the Leave half only: there is nothing to rematch, and their only way off the end
	-- screen otherwise is to sit out PostRace until Match.teardown drops them.
	spectatorBar = isSpectating()
	-- A first race ends on PLAY AGAIN. There is no rematch session for it (the beginners mode is a
	-- scripted one-off and MatchManager opens none), so the slot carries the offer that actually makes
	-- sense to a first-timer: a real match, now, without walking the lobby beats first.
	tutorialEnd = player:GetAttribute("InTutorial") == true
	-- Also raised on the PostRace phase packet; doing it here too means the chrome blanks even when the
	-- screen is driven by a bare Scoreboard (the /testwin dev command). Idempotent either way.
	UI.setContext("results", true, "RematchBar")
	holdingResults = true
	exitToken += 1 -- retire a pending exit so it can't hide the screen we are about to open

	fillStats()
	refreshRematchLabel()
	setRematchShown(not spectatorBar)

	if flatBar then
		postScreen.Visible = false
		barUp = false
		setPlayWanted(false)
		local token = exitToken
		task.delay(WinStatsController.revealTime(results), function()
			if token ~= exitToken or not postScreen then
				skip("the end screen left before the bar's entrance")
				return
			end
			barUp = true
			postScreen.Visible = true
			UIAnim.slideIn(postScreen, Vector2.new(0, STACK_RISE))
			UiSound.play(UiSound.OPEN, 0.4)
			-- ...and only NOW, with the buttons actually up: a pointer raised over a screen that has not
			-- dealt its cards yet has nothing to anchor on (the same "first open is dead" trap the panel
			-- path polls around).
			GamepadNav.claimPointer(postScreen)
			reportResultsShown()
			-- Shown, but is it on screen? Anything that blanks WinPanel.Actions after this point (an
			-- exclusive context that doesn't whitelist it, a stray sweep) is invisible from here otherwise.
			task.delay(0.5, function()
				if postScreen and not postScreen.Visible then
					skip("something hid WinPanel.Actions right after its entrance")
				end
			end)
		end)
		return
	end

	-- A live server session. This used to be "did we ever see a MatchmakeStatus searching packet",
	-- which the queue pads never send at all and which a player whose join instantly filled the queue
	-- never receives — so it was nil for nearly everyone, and every mode got the fallback variant.
	local canRematch = rematchOffered() and not spectatorBar
	-- NEVER LEAVE THEM WITH NO WAY OFF. The preferred variant is the one that matches this match, but a
	-- missing one used to mean the screen opened with an empty Actions frame: stats, no buttons, and
	-- nothing to do but wait out RoundConfig.PostRaceTime. A first race is the worst case for it --
	-- MatchManager opens no rematch session for the tutorial, so every first-timer lands on
	-- `UnavailableAndLeave`, and if that frame is not authored NOBODY gets a PLAY AGAIN button.
	--
	-- The other variant is a strictly better answer than nothing: both carry a Leave, both bind through
	-- doRematch, and the label is written per-race anyway.
	local preferred = if canRematch then rematchFrame else unavailableFrame
	local stack = preferred or rematchFrame or unavailableFrame
	if not preferred then
		skip(`the {if canRematch then "RematchAndLeave" else "UnavailableAndLeave"} variant is not authored`
			.. (if stack then " — falling back to the other one" else " and neither is"))
	end

	-- Hidden, not merely faded: a transparent button still takes clicks, and the first thing this
	-- screen must not do is fire a rematch someone poked blind while the result was still being dealt.
	for _, node in { statsFrame, rematchFrame, unavailableFrame } do
		if node then
			node.Visible = false
		end
	end
	setPlayWanted(false)
	barUp = true
	postScreen.Visible = true

	-- Last beat of the screen: the winner's card lands and its reward finishes counting, THEN the way
	-- off is offered. The player card drops from above, the button bar rises from under the podium —
	-- both absolutely positioned, so Position is free to travel.
	local token = exitToken
	task.delay(WinStatsController.revealTime(results), function()
		if token ~= exitToken or not (postScreen and postScreen.Visible) then
			return -- superseded by a new scoreboard, or the screen already left
		end
		if statsFrame then
			statsFrame.Visible = true
			UIAnim.slideIn(statsFrame, Vector2.new(0, -STATS_DROP))
		end
		UiSound.play(UiSound.OPEN, 0.4)
		task.delay(STACK_LAG, function()
			if token ~= exitToken or not (stack and postScreen.Visible) then
				return
			end
			stack.Visible = true
			UIAnim.slideIn(stack, Vector2.new(0, STACK_RISE))
			GamepadNav.claimPointer(stack)
			reportResultsShown()
		end)
	end)
end

local function onRoundPhase(payload: any)
	if type(payload) ~= "table" then
		return
	end
	local phase = payload.phase
	if phase == Enums.Phase.PostRace then
		-- Race over: blank everything down to the WinPanel (banner + stat cards + rematch/leave).
		UI.setContext("results", true, "RematchBar")
		holdingResults = true
	elseif phase == Enums.Phase.Intermission or phase == Enums.Phase.Voting or phase == Enums.Phase.Racing then
		showLobby()
	end
end

-- The two ways off a FIRST race's end screen, and the whole decision is the server's: PLAY AGAIN and
-- Leave both mean "take me to the real game", and what that costs depends on which server the race ran
-- on -- an in-lobby arena can just queue, while the reserved tutorial place has to teleport home to a
-- public lobby first (it refuses every queue by design). This side used to exit the match and queue by
-- itself, which was the right answer for exactly one of those two and silently nothing on the other.
--
-- PLAY AGAIN also gives up the lobby beats over there: they exist to walk a new player to a real race,
-- and one who has just asked for one would otherwise land under an arrow pointing at a shelf.
local function doFirstRaceExit(queue: boolean)
	Network:FireServer("TutorialReturn", { queue = queue })
	showLobby()
end

-- A VOTE, not a queue request, and deliberately does NOT leave the screen: the count is the whole
-- point, and you can only watch it fill from here. The server relaunches the match once everyone
-- still in it has accepted. Firing MatchmakeRequest here instead was the old behaviour and could
-- never work — MatchId is still set all through PostRace, and the queue rejects a player who holds one.
-- The first race is the exception above: it has no session to vote in and a real match to get to.
local function doRematch()
	if tutorialEnd then
		doFirstRaceExit(true)
		return
	end
	if not rematchOffered() then
		return -- the button is greyed and reads Unavailable; nothing to vote in
	end
	session.mine = not session.mine
	Network:FireServer("RematchVote", { want = session.mine })
	-- Optimistic, so the press answers on the frame it happened; the server's broadcast re-asserts.
	session.count = math.clamp(session.count + (if session.mine then 1 else -1), 0, session.total)
	refreshRematchLabel()
	UiSound.play(UiSound.TICK, 0.4, if session.mine then 1.35 else 0.9)
end

local function doLeave()
	-- A watcher holds no MatchId, so the match exits below would be answered with "not in a match" and
	-- leave them parked on the arena camera. Their exit is the spectate one.
	if spectatorBar then
		MatchSpectateController.Leave()
		showLobby()
		return
	end
	-- A first race has no lobby to be released INTO on the server it ran on, so its Leave is a trip home
	-- rather than a match exit. Same door as PLAY AGAIN, without the match waiting at the end of it.
	if tutorialEnd then
		doFirstRaceExit(false)
		return
	end
	-- Retract first: leaving while your vote still counts holds everyone else on a total they are
	-- waiting for you to complete.
	if session.active and session.mine then
		session.mine = false
		Network:FireServer("RematchVote", { want = false })
	end
	Network:FireServer("MatchmakeRequest", { action = "leave" })
	-- Cancelling the queue is NOT leaving the match: without this the server only pivots us home when
	-- PostRace runs out, so pressing Leave dropped the screen and left us sitting in the arena for the
	-- rest of it. WinnerShowcase's release covers the cut to the lobby.
	Network:FireServer("MatchExit")
	showLobby()
end

-- CONSOLE, and the whole reason this screen needed any: the win screen is not a MenuManager panel, so
-- GamepadNavController never raised a pointer for it -- a pad player watched the results and could
-- press neither button. Same two answers a panel gets: a pointer to aim with, and a glyph on each
-- button saying which key does it without aiming at all.
--
-- A = the primary, B = Leave. That is the console convention in both directions (confirm / back) and
-- it is the ONE place B is right: it means back here, which is exactly what Leave does. Elsewhere B is
-- reserved for closing, never for opening -- see InteractionController.
local PAD_PRIMARY = Enum.KeyCode.ButtonA
local PAD_LEAVE = Enum.KeyCode.ButtonB

-- The badge goes on the CARD, never on the transparent hit target stacked over it, or the glyph
-- becomes the thing the pointer collides with (docs: authored panels stack a click overlay on inert art).
local function padFrameFor(btn: GuiButton, frame: Frame): GuiObject
	local parent = btn.Parent
	return if parent and parent:IsA("GuiObject") and parent ~= frame then parent :: GuiObject else btn
end

local function bindVariant(frame: Frame?, onRematch: () -> ())
	if not frame then
		return
	end
	local rematchBtn = buttonIn(frame, "Rematch")
	if rematchBtn then
		UIAnim.bindButton(rematchBtn)
		rematchBtn.Activated:Connect(onRematch)
		-- bind, not attach: nothing else in the game presses this one, so the badge and the key have to
		-- be raised together. Scoped by PadHint to the node being genuinely on screen, so the three
		-- variants never answer each other's press.
		PadHint.bind(padFrameFor(rematchBtn, frame), PAD_PRIMARY, onRematch, { scale = 0.42 })
	end
	local leaveBtn = buttonIn(frame, "Leave")
	if leaveBtn then
		UIAnim.bindButton(leaveBtn)
		leaveBtn.Activated:Connect(doLeave)
		PadHint.bind(padFrameFor(leaveBtn, frame), PAD_LEAVE, doLeave, { scale = 0.42 })
	end
end

-- The Play frame replaces the lobby HUD's old play button; hide it so the old one never lingers.
local function hideOldPlayButton()
	local playMenu = UI.get("LobbyHUD")
	local oldOpen = playMenu and playMenu:FindFirstChild("OpenButton", true)
	if oldOpen and oldOpen:IsA("GuiObject") then
		oldOpen.Visible = false
	end
end

function RematchBarController:Init()
	hideOldPlayButton()

	player:WaitForChild("PlayerGui")
	local playMenu = UI.wait("LobbyHUD", 10) -- the PlayMenu frames are merged into LobbyHUD now
	playFrame = (playMenu and playMenu:FindFirstChild("Play", true)) :: GuiObject?
	if not playFrame then
		warn("[RematchBar] LobbyHUD.Play missing")
	end

	winPanel = UI.wait("WinPanel", 10)
	postScreen = (winPanel and winPanel:FindFirstChild("Actions")) :: Frame?
	if postScreen then
		postScreen.Visible = false -- sits above the stat cards via ZIndex inside WinPanel
		UI.own(postScreen, function()
			return barUp
		end)
		rematchFrame = postScreen:FindFirstChild("RematchAndLeave") :: Frame?
		unavailableFrame = postScreen:FindFirstChild("UnavailableAndLeave") :: Frame?
		statsFrame = postScreen:FindFirstChild("Stats") :: Frame?
		flatBar = rematchFrame == nil and buttonIn(postScreen, "Rematch") ~= nil
		-- This variant is the "nothing to play again" one and counts nobody, so it must not ship the
		-- designer's "Rematch 0/1" placeholder — that string is what made a dead button look like a
		-- live vote stuck at zero.
		if unavailableFrame then
			ShadowText.set(unavailableFrame:FindFirstChild("Rematch"), "Unavailable")
		end
	else
		warn("[RematchBar] StarterGui.WinPanel.Actions missing")
	end

	-- No HudScale on the Play button / party dock: both size themselves via UIAspectRatioConstraints,
	-- so a UIScale on top would double-scale them (shrinking them badly on phones). See docs/responsive-ui.md.
	showLobby()
end

function RematchBarController:Start()
	UI.onChanged(applyPlayButton)
	-- Fires once with the current state, so the button is painted on boot rather than on the first search.
	PlayMenuController.observeSearch(applyPlayLook)

	-- Both shapes, same as buttonIn() above: the current art authors Play AS the button, the older
	-- one wrapped it in a frame whose `Main` child was the hit target.
	local playBtn = (if playFrame and playFrame:IsA("GuiButton") then playFrame else pathTo(playFrame, "Main")) :: GuiButton?
	if not playBtn then
		warn("[RematchBar] LobbyHUD.Play has no button — the PLAY button will do nothing")
	end
	if playBtn then
		UIAnim.bindButton(playBtn)
		playBtn.Activated:Connect(function()
			-- Asked again on the press rather than trusted from the last paint: the crown can move, and a
			-- button that cancels a search we no longer hold the ticket for only earns a refusal.
			if PlayMenuController.CanCancel() then
				PlayMenuController.Cancel()
			else
				PlayMenuController.Open()
			end
		end)
		-- Badge only: GamepadNavController already opens the picker on this button. On the FRAME, not
		-- `Main`, so the glyph isn't parented to the thing the pointer has to hit.
		if playFrame then
			PadHint.attach(playFrame, Enum.KeyCode.ButtonX, { scale = 0.42 })
		end
	end

	if flatBar then
		-- One bar for both cases: with a live session Rematch votes, without one it opens the picker
		-- (doRematch already forks on that), so there is no second variant to bind.
		bindVariant(postScreen, doRematch)
	else
		bindVariant(rematchFrame, doRematch)
		-- Also doRematch: with no session it already falls through to the picker, and it is the one
		-- place that knows a first race ends on PLAY AGAIN rather than on a dead Rematch.
		bindVariant(unavailableFrame, doRematch)
	end

	-- Backstop for the exclusive `results` context, which blanks the lobby chrome. Match.teardown does
	-- still deliver the Intermission phase that drops it (send() walks the captured party list, not
	-- MatchId, so it lands after setLayer(false)) -- but only to players it still holds. Anyone who
	-- left the party, or any teardown that throws before phase(), would stay blanked for the session.
	Transitions.register("RematchBar", {
		zones = { Transitions.Zone.Match, Transitions.Zone.Spectate },
		exit = showLobby,
		audit = function()
			return if holdingResults then "`results` context still raised outside a match" else nil
		end,
	})

	Network.onClient("RematchStatus", onRematchStatus)
	Network.onClient("Scoreboard", onScoreboard)
	Network.onClient("RoundPhase", onRoundPhase)
end

return RematchBarController
