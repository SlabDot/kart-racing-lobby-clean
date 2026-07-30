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
local Network = require(Shared.Network)
local MatchModes = require(Config.MatchModes)
local Controllers = script:FindFirstAncestor("Controllers")
local SharedFolder = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedFolder:WaitForChild("UIAnim"))
local UI = require(SharedFolder:WaitForChild("UI"))
local MenuManager = require(SharedFolder:WaitForChild("MenuManager"))
local Notice = require(SharedFolder:WaitForChild("Notice"))
local UiSound = require(SharedFolder:WaitForChild("UiSound"))
local Transitions = require(SharedFolder:WaitForChild("Transitions"))
local LoadingScreen = require(Controllers:WaitForChild("System"):WaitForChild("LoadingScreenController"))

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

local committing = false -- a tile was just clicked; see joinQueue

local menu: Frame?
local exitButton: GuiButton?
local rankedButton: GuiButton?
local lobbyHud: Instance?

-- The authored "Searching for players..." banner (LobbyUI.SearchingForPlayer).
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

-- The authored banner draws every string twice: the label plus a <Name>Shadow sibling behind it.
-- Setting only the label leaves the shadow reading stale text through it.
local function setBanner(label: TextLabel?, text: string)
	if not label then
		return
	end
	label.Text = text
	local shadow = label.Parent and label.Parent:FindFirstChild(label.Name .. "Shadow")
	if shadow and shadow:IsA("TextLabel") then
		shadow.Text = text
	end
end

-- MATCHMAKING FOCUS -- while you are picking a mode or waiting in the queue, that IS the screen: the
-- currency pill, task strip, hotbar, party dock and every other panel go away until you leave. The
-- blanking itself is UI's `matchmaking` exclusive context; the one thing it can't do is the lobby
-- HUD's own children, because they are Frames inside a whitelisted HUD rather than units of their own
-- — so the ones that were actually up are hidden here and put back on release.
-- VsFrame is deliberately NOT here: the team-vs-team strip IS the thing the pad is for, and
-- VsHudController owns when it shows. BottomHotbar stays listed for the off-pad case (the PLAY
-- button) — on a pad VsHudController has already hidden it, so it never gets double-owned.
local FOCUS_HIDES = { "BottomHotbar", "Play", "PartyStrip", "InvitePrompt" }
-- The versus strip is the only thing left on screen, so give it the room.
local VS_SCALE = 1.5
local hiddenSiblings: { GuiObject } = {}
local focused = false
-- Three things can hold the screen and they overlap: standing on a pad, having the picker open, and
-- waiting in the queue. Reference-counted by reason, or closing the picker while still stood on the
-- pad would hand the lobby chrome back underneath you.
local focusReasons: { [string]: true } = {}

local function setFocus(reason: string, on: boolean)
	focusReasons[reason] = if on then true else nil
	local want = next(focusReasons) ~= nil
	if want == focused then
		return
	end
	focused = want
	on = want
	UI.setContext("matchmaking", on, "PlayMenu")
	-- Scale rather than resize: the strip's slots are offset-sized, so growing the frame would only
	-- pad it, and a UIScale composes with whatever HudScale published as the resting size.
	local vs = lobbyHud and lobbyHud:FindFirstChild("VsFrame")
	if vs and vs:IsA("GuiObject") then
		UIAnim.scaleTo(vs, if on then VS_SCALE else 1)
	end
	if on then
		if lobbyHud then
			for _, name in FOCUS_HIDES do
				local sib = lobbyHud:FindFirstChild(name)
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
	end
end

local function hideBanner()
	searchActive = false
	if bannerRoot then
		bannerRoot.Visible = false
	end
	setFocus("search", false) -- search over; the pad still holds it if you are stood on one
end

-- Show the top banner and run the elapsed timer until the search ends.
local function startSearch(modeLabel: string)
	searchStart = os.clock()
	searchActive = true
	setFocus("search", true) -- re-queueing from the rematch bar never opens the picker, so raise it here too
	setBanner(bannerTitle, "Searching for players...")
	setBanner(bannerMode, modeLabel)
	setBanner(bannerTimer, "0:00")
	if bannerRoot then bannerRoot.Visible = true end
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

local function joinQueue(modeId: string)
	local mode = MatchModes.byId(modeId)
	if not mode then
		return
	end
	UiSound.play(COMMIT_CUE, COMMIT_VOL)
	Network:FireServer("MatchmakeRequest", { action = "join", modeId = modeId, channel = CHANNEL })
	-- Hand over to the top search banner, THEN close the picker: the banner takes its own hold on the
	-- screen first, so the blanking is continuous — closing first would drop the last hold for a frame
	-- and flash the whole lobby back in behind the panel on its way out.
	startSearch(mode.label)
	-- Committing IS the close, so it gets the commit cue and not the dismissal one. Suppressed rather
	-- than left to UiSound's throttle to swallow, which happens to work today and silently stops
	-- working the moment either cue moves a frame apart.
	committing = true
	MenuManager.close(MENU_ID)
	committing = false
end

local function leaveQueue()
	UiSound.play(UiSound.CLOSE, 0.45)
	hideBanner()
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
		UiSound.play(UiSound.OPEN, 0.5)
		UIAnim.riseIn(frame)
		return
	end
	if not committing then
		UiSound.play(UiSound.CLOSE, 0.5)
	end
	-- Release on the frame the panel is actually gone: the chrome comes back with no animation of its
	-- own, so dropping the hold up front pops the whole lobby in behind a panel still sinking over it.
	-- A re-open mid-close never fires this (sinkOut abandons a superseded exit), which is right — the
	-- re-open has already re-taken the hold.
	UIAnim.sinkOut(frame, nil, function()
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
		setBanner(bannerMode, string.format("%s  ·  %s/%s",
			m and m.label or "?", tostring(payload.count or "?"), tostring(payload.needed or "?")))
	elseif payload.state == "starting" then
		searchActive = false
		UiSound.play(FOUND_CUE, FOUND_VOL)
		setBanner(bannerTitle, "Match found! Starting…")
		-- Full loading screen over the handoff into the match (the match's own Loading phase takes over).
		local m = if type(payload.modeId) == "string" then MatchModes.byId(payload.modeId) else nil
		LoadingScreen.showMatchmaking(m and m.label or nil)
		task.delay(1.5, hideBanner)
	elseif payload.state == "left" then
		hideBanner()
	elseif payload.state == "error" then
		searchActive = false
		UiSound.play(DENY_CUE, DENY_VOL, DENY_PITCH)
		setBanner(bannerTitle, "Couldn't queue — try again.")
		task.delay(1.5, hideBanner)
	end
end

-- "1v1" -> 1v1Button, "ffa" -> FfaButton. Naming the tiles after the config means adding a mode is a
-- MatchModes row plus a tile, with nothing in here to update.
local function tileNameFor(modeId: string): string
	return modeId:sub(1, 1):upper() .. modeId:sub(2) .. "Button"
end

-- GLOW ONLY. The tile art does not move at all — no scale, no tilt, no rise: the card is a painted
-- scene and pushing it around reads as cheap. Its aura is the entire reaction.
-- The glow images were re-authored so their PEAK (what `lights` flares to) sits 0.5 below the value
-- the designer drew, and this dim offset lands the resting state a touch ABOVE that drawn value. So
-- the panel idles on a slightly stronger version of the original art and a pointed-at card jumps
-- 0.42 of transparency brighter — the whole reaction, with nothing else moving to carry it.
-- Their originals are on each glow's `AuthoredGlow` attribute; restore from there, not from memory.
local TILE_MOTION = { hover = 1, press = 1, lightDim = 0.42 }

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

-- bindButton has no audio of its own, so the blip rides its own MouseEnter. Mouse-only by nature,
-- which is what we want: touch has no hover, and a tap already gets the commit cue.
local function bindHoverCue(btn: GuiButton)
	btn.MouseEnter:Connect(function()
		UiSound.play(HOVER_CUE, HOVER_VOL, HOVER_PITCH)
	end)
end

local function tileOpts(btn: GuiButton)
	local opts = table.clone(TILE_MOTION) :: any
	opts.lights = glowsOf(btn)
	return opts
end

local function bindModeTiles(grid: Instance)
	for _, mode in MatchModes.List do
		local btn = grid:FindFirstChild(tileNameFor(mode.id), true)
		if btn and btn:IsA("GuiButton") then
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
		bannerCancel = sroot:FindFirstChild("CancelButton", true) :: GuiButton?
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
		modal = true,
		freeze = false,
		setOpen = function(open)
			setOpen(open)
		end,
	})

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

	if exitButton then
		UIAnim.bindButton(exitButton)
		exitButton.Activated:Connect(function()
			MenuManager.close(MENU_ID)
		end)
	end

	-- Ranked has no backend yet (no rating, no separate pool), so the tile is authored with a
	-- COMING SOON scrim and says so rather than dropping the player into a casual queue that looks ranked.
	if rankedButton then
		UIAnim.bindButton(rankedButton, tileOpts(rankedButton))
		bindHoverCue(rankedButton)
		rankedButton.Activated:Connect(function()
			UiSound.play(DENY_CUE, DENY_VOL, DENY_PITCH)
			Notice.flash("Ranked is coming soon.")
		end)
	end

	if bannerCancel then
		UIAnim.bindButton(bannerCancel)
		bannerCancel.Activated:Connect(leaveQueue)
	end

	Network.OnClientEvent("MatchmakeStatus"):Connect(onStatus)
end

return PlayMenuController
