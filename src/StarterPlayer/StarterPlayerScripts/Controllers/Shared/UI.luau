--@title: UI
--[[@description:
	The client UI control point: LAYOUT (StarterGui zone folders are flattened up to PlayerGui at
	boot), LOOKUP (UI.get / UI.wait / UI.observe resolve a screen or HUD frame off a two-level index) and
	VISIBILITY (UI.Huds maps each managed screen to a policy; UI.setContext drives them).

	An EXCLUSIVE context blanks the screen to a whitelist; ties go to the last raised, except for the
	few in EXCLUSIVE_RANK. Open menus are exempt via UI.addAllowProvider, so a panel never needs a
	whitelist entry. Adding a UI: a line in UI.Huds, or UI.register from its controller. See
	docs/ui-system.md for the policy vocabulary.
]]

local Players = game:GetService("Players")

-- Not via Import: UI is built before the import anchor exists.
local Log = require(game:GetService("ReplicatedStorage"):WaitForChild("Scripts"):WaitForChild("Log"))
local MatchmakingConfig = require(game:GetService("ReplicatedStorage"):WaitForChild("Config"):WaitForChild("MatchmakingConfig"))

local UI = {}

local player = Players.LocalPlayer

-- Managed screens -> policy. The single place to reason about chrome.
UI.Huds = {
	-- `keep` for matchmaking alone: the versus strip is a CHILD of this frame.
	LobbyHUD = { keep = { matchmaking = true } },
	-- Chrome, except while YOU are queueing: watching the other stations fill is the point of it.
	QueueBoard = { keep = { matchmaking = true } },
	-- The one wallet. Not kept for match/training: the controller raises it per payout, and a fighting `keep` flashes.
	CurrencyHUD = "lobby",
	-- Container: each context is kept for ONE child something else whitelists (open panel, versus strip, pill)
	LobbyUI = { keep = { modal = true, matchmaking = true, showcase = true, match = true, training = true,
		stockShop = true, profile = true } },
	-- Lobby-only, but tasksDone is the strip's OWN flourish: "lobby" blanked it the instant it raised that context.
	TasksFrame = { keep = { tasksDone = true } },
	-- Parked: an empty `show` matches no context, so it stays down until the authored exit pill lands.
	TrainingButton = { show = {} },
	SpectateUI = { show = { spectate = true } },
	MapVoting = { show = { vote = true } },
	-- Up while SPECTATING too: a watcher is being shown the race, and the feed is part of the race.
	ActionFeed = { show = { match = true, spectate = true } },
	-- "manual" is exact here: any context closes it, and only Tab or its own X reopens it.
	Leaderboard = "manual",
	-- Not "manual": that is only ever forced OFF, and `profile` has to leave this one standing.
	PlayerProfileUI = { show = { profile = true } },
	-- The room's backdrop; its SCREEN is whitelisted under `showcase`. Never also give it a MenuDef backdrop.
	GarageBackground = { show = { showcase = true } },
}

-- CONTAINERS: a merged ScreenGui whose top-level Frames are the real HUDs, each named as its old ScreenGui
-- was. Listing one means an exclusive hides those Frames individually; omitting it blanks the lot.
UI.Containers = {
	LobbyUI = true,
	MatchUI = true,
	SharedUI = true,
	ModalUI = true,
	WinPanel = true,
	DebugUI = true,
	-- Listed so the unit an exclusive reasons about stays the ActionFeed FRAME, as it was in MatchUI.
	Actions = true,
	-- Split off MatchUI for ONE property: ScreenInsets is per-ScreenGui, and MatchUI is CoreUISafeInsets.
	MatchTop = true,
}

-- ANY Folder, never a name list: the organising folder must not be load-bearing.
local function isLayoutFolder(node: Instance): boolean
	return node:IsA("Folder")
end

-- An EXCLUSIVE context hides every screen not on its whitelist -- registered or not -- and restores them.
local EXCLUSIVE = {
	-- The race sections are the watched racer's readouts, mirrored off kart attributes by InGameHud.
	spectate = {
		SpectateUI = true,
		LoadingScreen = true,
		Scoreboard = true,
		ScoreboardSolo = true,
		-- MatchTop's unit: the lap/timer block and the series plate both live under it.
		Inset = true,
		RaceInfoHud = true,
		MiniLeaderboard = true,
		AbilityBar = true,
	},
	-- Training ability picker. MatchBackdrop is its scrim.
	abilityPick = { SelectorUI = true, MatchBackdrop = true },
	-- Its own context: it must outrank the `matchmaking` the queue still holds. SelectorUI is SELF_OWNED.
	selection = { SelectorUI = true, MatchBackdrop = true },
	-- Race over. EVERY WinPanel section must be named: a renamed one silently stops appearing. RaceBanner and
	-- HitVignette ride the packet that raises this, so unlisted they are re-hidden the frame they show.
	results = { Holder = true, Result = true, WashState = true, Actions = true, Banner = true,
		LevelUp = true, RaceBanner = true, Notice = true, HitVignette = true },
	-- Reachable from training, where the driving HUD would sit over the showroom. ModalBackgrounds is the
	-- SCREEN and is what must be named. SearchingForPlayer: a queue with no banner is a silent teleport.
	showcase = { KartsGarage = true, ModalBackgrounds = true, ScreenFade = true, SearchingForPlayer = true },
	-- Queueing. LobbyHUD for its QueueCard child; InviteFriends because the context outlives the picker.
	-- TouchGui: a disabled ScreenGui sinks nothing, so blanking it left the thumbstick live-but-invisible.
	matchmaking = {
		LobbyHUD = true,
		SearchingForPlayer = true,
		GamemodeHolder = true,
		ModalBackgrounds = true,
		InviteFriends = true,
		InviteScrim = true,
		TouchGui = true,
	},
	-- The card is the whole screen. ModalBackgrounds is backdrop art, not a HUD.
	profile = { PlayerProfileUI = true, ModalBackgrounds = true, SearchingForPlayer = true },
	-- The shop IS the screen. Notice is how it answers ("Bought X!"); GiftPicker opens from a shelf card.
	stockShop = { StockShop = true, Notice = true, GiftPicker = true, GiftScrim = true,
		ModalBackgrounds = true, SearchingForPlayer = true },
	-- TasksScrim is its tint and a unit of its own, so the pass would blank what it is dimming behind.
	tasksDone = { TasksFrame = true, TasksScrim = true },
}

-- Exempt from every whitelist: the gear is reachable in every zone (TopbarPlus screens are Topbar*).
local function alwaysShown(name: string): boolean
	-- A notice is an ANSWER; ZoneCover hides the teleport; the teaching overlays point INTO the raiser.
	return name == "Settings" or name == "Notice" or name == "ZoneCover"
		or name == "Pointer" or name == "KeyHint" or name == "Spotlight"
		or string.sub(name, 1, 6) == "Topbar"
end

-- ScreenManager owns these: an exclusive may blank one, but handing it back strands its owner.
local SELF_OWNED = { LoadingScreen = true, SelectorUI = true }

local pg: Instance? = nil
local changedSubs: { () -> () } = {}
local activeContexts: { [string]: boolean } = {}
local exclusiveHidden: { [Instance]: boolean } = {} -- nodes (ScreenGui or Frame) we force-hid for an exclusive context

-- Nodes owned by a CONTROLLER: "I hid this" and "its owner closed it" are the same hidden node, so ask.
local ownedNodes: { [Instance]: () -> boolean } = {}

-- Unclaimed nodes keep the restore-everything behaviour, which is right for the kart HUD and banners.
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

-- Stamped off the LAST container to land: they replicate in Explorer order and the heavy ones trail, so
-- keying off the first declared their children missing while still in flight. See UI.wait.
local authoredAt: number? = nil
local firstContainerAt: number? = nil
local landedContainers: { [string]: boolean } = {}
local landedCount = 0

local containerTotal = 0
for _ in UI.Containers do
	containerTotal += 1
end

-- A container that is never coming would hold the batch open and charge every UI.wait its full timeout.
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

-- Slack for a straggler, not a real expectation: the copy is one engine operation.
local MISSING_GRACE = 0.75

-- Named once each, so a deleted screen is one line rather than a silent controller.
local reportedMissing: { [string]: boolean } = {}
-- Every name addressed here is a hoisted screen or a HUD frame directly under one, so the whole lookup
-- universe is two levels -- 99 nodes indexed once, not a walk over 12k.
local index: { [string]: Instance } = {}
local indexed = false
local ambiguous: { [string]: string } = {}

-- Deeper than the index reaches: addressed by path rather than found. This is the whole set -- every
-- other addressed name is a screen or sits directly under one.
local DEEP: { [string]: string } = {
	Banner = "Notice/Root/Banner",
	BottomHotbar = "LobbyUI/LobbyHUD/Main/BottomHotbar",
	RaceInfoHud = "MatchTop/Inset/RaceInfoHud",
	SeriesTop = "MatchTop/Inset/Top",
}

local function walkPath(root: Instance, path: string): Instance?
	local node: Instance? = root
	for segment in string.gmatch(path, "[^/]+") do
		if not node then
			return nil
		end
		node = (node :: Instance):FindFirstChild(segment)
	end
	return node
end

local function buildIndex(g: Instance)
	table.clear(index)
	table.clear(ambiguous)
	for _, screen in g:GetChildren() do
		if screen:IsA("LayerCollector") then
			index[screen.Name] = screen
		end
	end
	-- A screen outranks a frame: WinPanel.Actions and Ranked.Leaderboard each shadow one of the same name.
	for _, screen in g:GetChildren() do
		if screen:IsA("LayerCollector") then
			for _, child in screen:GetChildren() do
				local held = index[child.Name]
				if not held then
					index[child.Name] = child
				elseif not held:IsA("LayerCollector") then
					local owner = held.Parent
					ambiguous[child.Name] = `{if owner then owner.Name else "?"} and {screen.Name}`
				end
			end
		end
	end
	indexed = true
end

local function locate(name: string): Instance?
	local g = gui()
	if not g then
		return nil
	end
	local path = DEEP[name]
	if path then
		return walkPath(g, path)
	end
	if not indexed then
		buildIndex(g)
	end
	local hit = index[name]
	if not (hit and hit:IsDescendantOf(g)) then
		-- A HUD frame can land under a container after the index was taken; rebuilding is 99 nodes.
		buildIndex(g)
		hit = index[name]
		if not (hit and hit:IsDescendantOf(g)) then
			return nil
		end
	end
	if ambiguous[name] then
		warn(`[UI] "{name}" names a frame under both {ambiguous[name]} -- address it by path`)
	end
	return hit
end

function UI.get(name: string): Instance?
	local g = gui()
	return g and locate(name)
end

function UI.wait(name: string, timeout: number?): Instance?
	local g = pg or player:WaitForChild("PlayerGui")
	pg = g
	local found = locate(name)
	if found then
		return found
	end
	-- Polled, not DescendantAdded: with nothing ever added the event never fires and the Init hangs.
	local deadline = os.clock() + (timeout or 10)
	while os.clock() < deadline do
		task.wait(0.1)
		found = locate(name)
		if found then
			return found
		end
		-- Waiting out the timeout can only return nil, and every Init runs on ONE synchronous chain.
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

-- The non-blocking counterpart to UI.wait: it never sits on the Init chain, and it survives a RE-COPY
-- (ResetOnSpawn hands back a NEW instance). onAppear may return a cleanup, run when that one goes.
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
	-- A destroyed frame keeps a non-nil Parent; descendancy is the only honest liveness test.
	if entry.node and not entry.node:IsDescendantOf(g) then
		dropObserved(entry)
	end
	if entry.node then
		return
	end
	local found = locate(entry.name)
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
	refreshObserver(entry)
	return function()
		local live = observers[id]
		if live then
			observers[id] = nil
			dropObserved(live)
		end
	end
end

-- Screens this PLACE has no use for. The art arrives anyway, so nothing may hand one back, ever.
local retired: { [string]: boolean } = {}

-- A managed node is a ScreenGui or a Frame inside a container; the two spell "show" differently.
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

-- `manual` returns nil ("leave it alone") when no context is active: those are only ever forced off.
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

-- WHICH EXCLUSIVE WINS when two are up. Recency by default -- "the screen you just asked for" -- and this
-- is the short list where it is not: contexts raised by the ROUND, plus tasksDone, a 3-second flourish.
local EXCLUSIVE_RANK: { [string]: number } = {
	-- The end screen of the LAST race must never outrank the picker for the next one.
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

-- OPEN MENUS ARE NEVER BLANKED. Asked live each pass, so a panel lighting up mid-context is covered.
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

-- A container contributes its top-level Frames; every other ScreenGui contributes itself.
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

-- A blanked node that turns itself back on has to be caught: at the end of a race half a dozen
-- controllers react to one packet in arbitrary order. Torn down the moment the context clears.
local exclusiveWatch: { RBXScriptConnection } = {}

local function stopWatching()
	for _, conn in exclusiveWatch do
		conn:Disconnect()
	end
	table.clear(exclusiveWatch)
end

-- Only if still parented, not policy-managed (that pass just answered), not ScreenManager's, and wanted.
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
				-- A node the OUTGOING context blanked can be on the incoming one's whitelist.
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
					-- Our own write fires this too. Re-asked, not captured: a panel opening here becomes allowed.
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
			-- The policy is the newer answer: a bar hidden by `results` must not return when that clears.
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
		local s = locate(name)
		if s and (s:IsA("ScreenGui") or s:IsA("GuiObject")) then
			local shown = visibleUnder(policy)
			-- A policy can blank a panel from ABOVE (LobbyUI holds them); the open-menu claim answers for both.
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

-- The exclusive restore hands a node back EXACTLY as it found it, and the race HUD animates out.
function UI.onChanged(fn: () -> ())
	table.insert(changedSubs, fn)
end

-- Active until EVERY owner releases it: as a boolean, whichever cleared first switched it off under the other.
local contextOwners: { [string]: { [string]: true } } = {}

local function contextActive(context: string): boolean
	local owners = contextOwners[context]
	return owners ~= nil and next(owners) ~= nil
end

-- Claim a node whose visibility belongs to a CONTROLLER. Asked at RESTORE time, the only moment the
-- answer is knowable -- every panel is such a node, and blanking one used to switch it back ON.
function UI.own(node: Instance?, isWanted: () -> boolean)
	if node then
		ownedNodes[node] = isWanted
	end
end

function UI.contextActive(context: string): boolean
	return contextActive(context)
end

-- Not "any context": training and match are always-on, and the Tab board should still open there.
function UI.exclusiveActive(): boolean
	return exclusiveWhitelist() ~= nil
end

-- Mark a context active/inactive and re-apply. `owner` makes a stuck context attributable.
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
		-- Rising edge only: a second owner must not shuffle the context to the front of the recency order.
		if now then
			contextSeq += 1
			contextRaisedAt[context] = contextSeq
		else
			contextRaisedAt[context] = nil
		end
		applyHuds()
	end
end

-- MenuManager registers the one that matters: "this is a root of a menu that is OPEN".
function UI.addAllowProvider(fn: (node: Instance) -> boolean)
	table.insert(allowProviders, fn)
	applyHuds()
end

-- MenuManager audits every panel it opens through this, so opening into the void is a named warning.
function UI.blockedBy(node: Instance): string?
	local ctx = winningExclusive()
	if not ctx then
		return nil
	end
	return if isAllowed(node, EXCLUSIVE[ctx]) then nil else ctx
end

function UI.register(name: string, policy: any)
	UI.Huds[name] = policy
	applyHuds()
end

-- Correct drift with no context change: a lobby HUD left disabled in Studio snaps back.
function UI.apply()
	applyHuds()
end

-- A name arriving a SECOND time is a re-copy: the instance controllers bound at Init is destroyed under
-- them. ResetOnSpawn on the screen is not it -- the engine asks the top-level StarterGui child.
local seenScreens: { [string]: boolean } = {}

local function noteScreen(s: ScreenGui)
	-- Only screens this module MANAGES: the old ResetOnSpawn test answered false for all seventeen.
	if seenScreens[s.Name] and (UI.Huds[s.Name] ~= nil or UI.Containers[s.Name] ~= nil) then
		warn(`[UI] {s.Name} was re-copied on respawn — it is not a top-level StarterGui child, so ServerInit's flatten missed it; its controllers now hold destroyed frames`)
	end
	seenScreens[s.Name] = true
	indexed = false
	if UI.Containers[s.Name] and UI.Huds[s.Name] == nil and not retired[s.Name] then
		s.Enabled = true
	end
end

-- Code-built screens size themselves, so they stay out of the orphan audit.
local RUNTIME_SCREEN_PREFIXES = { "Topbar", "Menu_" }

local function isRuntimeScreen(name: string): boolean
	for _, prefix in RUNTIME_SCREEN_PREFIXES do
		if string.sub(name, 1, #prefix) == prefix then
			return true
		end
	end
	return false
end

-- Every LayerCollector: a world board is a SurfaceGui whose controller looks for it under PlayerGui.
-- UI.init hoists every authored screen in one sweep and refreshes once at the end; refreshing per
-- child made that O(screens x observers) full-tree lookups.
local booting = false

local function hoist(child: Instance)
	local g = gui()
	if not (g and child:IsA("LayerCollector")) then
		return
	end
	indexed = false
	markAuthored(child)
	child.Parent = g
	if not booting then
		refreshObservers() -- a re-copy lands here; observers re-bind to the new instance
	end
	if not child:IsA("ScreenGui") then
		-- A SurfaceGui draws in studs: no screen-space policy applies.
		return
	end
	-- A screen that (re)appears takes its POLICY visibility, not whatever Enabled it was authored with.
	if UI.Huds[child.Name] ~= nil then
		local shown = visibleUnder(UI.Huds[child.Name])
		if shown ~= nil then
			setShown(child, shown)
		end
	end
end

-- Nested folders are followed too, so no depth of tidying-up can strand a screen.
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

-- Containers must stay Enabled: each child drives its own Visible, and one left disabled in Studio blanks
-- every HUD in it. By name AND class -- a recursive lookup hands back the `Actions` Frame in WinPanel.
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

-- Authored Visible, but their owner only hides them on the way OUT, so they show from boot.
local HIDE_AT_BOOT: { [string]: { string } } = {
	ModalBackgrounds = { "GreenBackground" },
}

local function hideAtBoot(g: Instance)
	for screenName, frames in HIDE_AT_BOOT do
		local s = findScreen(g, screenName)
		if s then
			for _, name in frames do
				local f = s:FindFirstChild(name)
				if f and f:IsA("GuiObject") then
					(f :: GuiObject).Visible = false
				end
			end
		end
	end
end

-- Built at runtime by their own controller, so "no instance yet" is normal.
local RUNTIME_BUILT = {
	LoadingScreen = true, ScreenFade = true, MatchBackdrop = true, TeleportScreen = true,
	Pointer = true, KeyHint = true, Spotlight = true,
	InviteScrim = true, GiftScrim = true, TasksScrim = true,
	TouchGui = true, -- the PlayerModule's own touch controls
	GunnerFire = true, -- built by GunnerController when a duo rider takes the back seat
	-- Waiting on art rather than missing it (see the parked policy above).
	TrainingButton = true,
}

-- Every name this module addresses: a policy key, a container, a whitelist entry.
local function addressedNames(): { [string]: boolean }
	local names: { [string]: boolean } = {}
	for name in UI.Huds do names[name] = true end
	for name in UI.Containers do names[name] = true end
	for name in SELF_OWNED do names[name] = true end
	for _, wl in EXCLUSIVE do
		for name in wl do names[name] = true end
	end
	return names
end

-- A name that stops resolving is silent: the policy never fires, and a stale whitelist entry blanks the
-- thing it was meant to spare.
local audited = false

function UI.audit()
	if audited or not Log.isVerbose() then
		return
	end
	local g = gui()
	if not g then
		return
	end
	audited = true

	-- The index IS the lookup, so auditing it needs no walk of its own.
	if not indexed then
		buildIndex(g)
	end

	local orphans, shadowed = {}, {}
	for name in addressedNames() do
		if index[name] == nil and DEEP[name] == nil then
			if not RUNTIME_BUILT[name] and not isRuntimeScreen(name) then
				table.insert(orphans, name)
			end
		elseif ambiguous[name] then
			table.insert(shadowed, `{name} ({ambiguous[name]})`)
		end
	end
	table.sort(orphans)
	table.sort(shadowed)

	if #orphans > 0 then
		warn(`[UI audit] addressed but not in PlayerGui — the policy/whitelist entry does nothing: `
			.. table.concat(orphans, ", "))
	end
	if #shadowed > 0 then
		warn(`[UI audit] one name, a frame under two screens — address it by path: `
			.. table.concat(shadowed, ", "))
	end
end

-- ONCE from ClientInit, BEFORE ModuleLoader.Start, so screens are hoisted before any Init waits on one.
function UI.init()
	if initialized then
		return
	end
	initialized = true
	local g = player:WaitForChild("PlayerGui")
	pg = g
	if workspace:GetAttribute("TutorialPlace") == true then
		-- Union, not replace.
		for name in MatchmakingConfig.tutorialSkipSet("Screens") do
			retired[name] = true
		end
	end
	-- Seed BEFORE hoisting: hoist reparents folder-nested screens, which would read as a fresh copy.
	for _, node in g:GetDescendants() do
		if node:IsA("ScreenGui") then
			seenScreens[node.Name] = true
			markAuthored(node) -- the batch can beat UI.init on a warm respawn
		end
	end
	booting = true
	for _, node in g:GetChildren() do
		watchFolder(node)
	end
	booting = false
	-- StarterGui's copy is tied to the character, so it can land after this runs.
	g.ChildAdded:Connect(function(node)
		watchFolder(node)
		if node:IsA("ScreenGui") then
			markAuthored(node)
			noteScreen(node)
			if retired[node.Name] then
				(node :: ScreenGui).Enabled = false
			end
			if HIDE_AT_BOOT[node.Name] then
				hideAtBoot(node.Parent :: Instance)
			end
			-- A screen landing straight under PlayerGui keeps whatever Enabled Studio authored otherwise.
			applyHuds()
			refreshObservers()
		end
	end)
	enableContainers(g)
	retireScreens(g)
	hideAtBoot(g)
	applyHuds()
	refreshObservers()
end

-- The authored copy lands well after UI.init, so boot waits here rather than lifting the overlay onto a
-- frame where every screen is still at whatever Studio saved. False = still short at the timeout.
function UI.waitForAuthored(timeout: number?): boolean
	local g = pg or player:WaitForChild("PlayerGui")
	pg = g

	-- One walk per poll rather than findScreen per name: 20Hz over a PlayerGui of tens of thousands.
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

	-- Partial is still worth the pass: one missing container must not cost the others their fix-up.
	local ok = have > 0
	if ok then
		-- One batch, but not one frame: let the rest of it in before the pass.
		task.wait(0.15)
		enableContainers(g)
		UI.audit()
	end
	applyHuds()
	return have >= containerTotal
end

return UI
