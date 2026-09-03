--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: MenuManager
--[[@description:
	Registry + controller for toggleable client menus. A menu registers an id, optional toggle
	key, optional exclusivity `group`, and EITHER `setOpen(open)` (owns its UI) OR `build(gui)`
	(manager lazy-builds a ScreenGui on first open). Owns the single InputBegan routing toggle
	keys + the X close key, so keybinds can't collide and grouped panels can't stack. Also owns the
	shared open/close cue, so a panel is audible on both edges however it was dismissed.

	THE INVARIANT: a menu that is OPEN is on screen, and a menu that is on screen is open.

	Every path that opens or closes a panel goes through here, and a panel that takes over the display
	declares `exclusive` rather than raising the UI context itself -- so the context cannot outlive the
	panel and blank whatever opens next. In return the registry guarantees the other direction: the
	roots of every open menu are exempt from exclusive blanking (UI.addAllowProvider below) and keep
	their container up, so it no longer matters WHICH context is up when a panel opens. auditOpen checks
	the invariant a beat later and names anything still holding a panel down.

	A close that bypasses this leaves `entry.open` true forever, and the NEXT open returns early as a
	no-op (the garage that could never be reopened after a match revoked it).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local BootGate = require(script.Parent:WaitForChild("BootGate"))
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))
local ModalBackdrop = require(script.Parent:WaitForChild("ModalBackdrop"))
local Blur = require(script.Parent:WaitForChild("Blur"))
local UI = require(script.Parent:WaitForChild("UI"))
local UiSound = require(script.Parent:WaitForChild("UiSound"))
local PadHint = require(script.Parent:WaitForChild("PadHint"))
local Zones = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Zones"))

-- MODAL PRESENTATION -- the shared "this panel is the whole screen now" treatment: blur the world
-- behind it and drop the lobby chrome (UI.Huds' "lobby" policy hides on any active context, and
-- LobbyUI itself keeps = {modal} so the container survives while its chrome children don't).
-- Owned here rather than per-controller: it has to be raised by the FIRST modal to open and dropped
-- by the LAST to close, which no single menu can know on its own.
local MODAL_CONTEXT = "modal"
local MODAL_BLUR = 24

-- Close key. NOT Escape: Escape also opens Roblox's own game menu, so dismissing a panel with it put
-- the platform menu on screen instead. Keep it off KeybindConfig's defaults (see the ABILITY_KEYS note).
local CLOSE_KEY = Enum.KeyCode.X
-- The console half of CLOSE_KEY. L1 is the one we advertise (PadHint.BACK owns that choice and every
-- badge drawn from it); Circle stays live but unlabelled, because it is the platform's back button and
-- a console player will try it whatever the screen says.
local BACK_PAD = PadHint.BACK
local BACK_PAD_ALT = Enum.KeyCode.ButtonB

-- OPEN / CLOSE CUE -- owned here so every panel is audible on both edges. Per-controller cues only
-- ever covered the paths that controller knew about, so the X key, a hotbar toggle and half the
-- close buttons opened with a sound and shut in silence. Closing is the whoosh with a click layered
-- over it (UiSound.close) — the click is the half you can pick out from the panel's exit animation.
local OPEN_VOLUME = 0.5

export type MenuDef = {
	key: Enum.KeyCode?,
	group: string?,
	label: string?, -- display name on the mobile launcher (defaults to a prettified id)
	displayOrder: number?,
	-- Blur the world + hide lobby chrome while open. Opt-in: the garage is a grouped panel too, but
	-- it IS a 3D showcase, so blurring the thing you came to look at would be backwards.
	modal: boolean?,
	-- The UI EXCLUSIVE context this panel raises: while it is open the screen blanks to that context's
	-- whitelist (see UI's EXCLUSIVE table). Declared here rather than raised by the controller, because
	-- a context is the one piece of a panel's state that MUST NOT outlive it -- a controller that drops
	-- its own at the end of a close animation leaves it up over the NEXT panel, and the exclusive pass
	-- then blanks a screen the player just asked for. Raised before the panel renders and dropped a
	-- beat after it is gone, exactly like the modal chrome.
	-- The garage is the deliberate exception (it raises `showcase` itself): its context has to change
	-- under the fade it tears down beneath, which is a full second away from MenuManager's edges.
	exclusive: string?,
	-- Authored full-screen art shown BEHIND this panel: the name of a Frame in the ModalBackgrounds
	-- screen. Every `modal` panel gets DEFAULT_BACKDROP without asking — the treatment already clears
	-- the screen for the panel, and the backdrop is what fills what it cleared. Name another frame to
	-- differ, or `false` to opt out: the garage's panels are modal but sit over a 3D showcase, and a
	-- full-bleed backdrop hides the kart you opened them to look at.
	backdrop: (string | boolean)?,
	-- Sits ON TOP of whatever panel is up instead of replacing it (the invite panel, the gift picker,
	-- the item close-up), so it deliberately has NO group -- closing it has to hand you back to the
	-- panel underneath. Set this so the group's exclusivity can still reach it: without it, swapping
	-- the panel underneath leaves the child floating over an unrelated screen, still holding the
	-- shared modal blur up (invite -> garage: the garage opens under a blur that never clears).
	layered: boolean?,
	-- The node(s) this menu shows and hides (its panel, plus any scrim). Declaring them claims them
	-- with UI.own, so an exclusive context that blanked them on its way past can't hand them back after
	-- this menu has closed -- the panel that reappears in the lobby with its close button dead, because
	-- the registry has it flagged shut and close() early-returns. Any menu driving an unregistered
	-- (whitelist-only) node wants this; it is a no-op for one whose visibility a UI.Huds policy owns.
	-- Name whatever UI reasons about as a UNIT: a Frame inside a container, but the ScreenGui itself for
	-- a menu that owns one (the garage). Claiming the Frame inside a screen the pass switches off whole
	-- leaves the screen unclaimed, which is the half that gets handed back.
	-- A menu whose screen is only found later (an authored one behind a UI.wait) registers without it
	-- and calls addRoots when it lands.
	roots: { Instance }?,
	-- Freeze the character while open (default TRUE — a menu is normally a "stop and look" state).
	-- Set false for overlays you should be able to walk around behind, e.g. Settings.
	freeze: boolean?,
	-- Tears down asynchronously (the garage fades to black, rebuilds the lobby camera under it, then
	-- reveals). setOpen(false, onDone) MUST call onDone when that finishes: a grouped peer opening
	-- after this one waits on it, or it would rise underneath the fade.
	async: boolean?,
	-- Play the shared open/close cue (default TRUE). Set false for a menu with its own voice — the
	-- garage times its cue to the fade it tears down under, and would otherwise double up.
	cue: boolean?,
	-- Provide exactly one of setOpen / build:
	setOpen: ((open: boolean, onDone: (() -> ())?) -> ())?, -- menu owns its own UI
	build: ((gui: ScreenGui) -> ())?, -- manager owns a ScreenGui, lazy-built on first open
}

type Entry = {
	def: MenuDef,
	open: boolean,
	gui: ScreenGui?,
	built: boolean,
}

local MenuManager = {}

local entries: { [string]: Entry } = {}
local byKey: { [Enum.KeyCode]: string } = {}
local openStack: { string } = {} -- most-recent-open last (CLOSE_KEY closes the top)

-- Fired for every open AND close, whoever caused it. A menu can be reached from the hotbar, a world
-- prompt, a keybind or a grouped peer's exclusivity close, so anything deriving state from "is this
-- panel up" (the hotbar's unread notifications) has to hear it here rather than off one entry point.
-- `silent` is the third argument and carries WHY: false is the player dismissing this panel, true is a
-- close they did not ask for (a grouped peer swapping it out, closeAll on the way into a race). An
-- observer that OPENS something back must gate on it -- the shop and the garage each reopen the other
-- when a detour ends, and answering a teardown that way put both of them up inside training.
local observers: { (id: string, open: boolean, silent: boolean) -> () } = {}
local pendingCloses = 0 -- async teardowns still in flight (see MenuDef.async)

local function playerGui(): PlayerGui?
	local lp = Players.LocalPlayer
	return lp and lp:FindFirstChildOfClass("PlayerGui")
end

-- Tell UI this node's visibility follows this menu's open flag. Asked at RESTORE time, not now, so it
-- always reflects the CURRENT state: without it an exclusive context that blanked the node on its way
-- past switches it back on when it clears, over whatever is on screen by then, with the registry
-- reading it as closed (see UI.own).
local function claim(id: string, node: Instance?)
	UI.own(node, function()
		local e = entries[id]
		return e ~= nil and e.open
	end)
end

-- For `build` menus: create the ScreenGui on first open and run the build fn once.
local function ensureBuilt(id: string, entry: Entry)
	if entry.built or not entry.def.build then
		return
	end
	local pg = playerGui()
	if not pg then
		return -- retry on next open, once PlayerGui exists
	end
	entry.built = true
	local gui = Instance.new("ScreenGui")
	gui.Name = "Menu_" .. id
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.DisplayOrder = entry.def.displayOrder or 40
	gui.Enabled = false
	gui.Parent = pg
	entry.gui = gui
	claim(id, gui) -- our own screen is a unit of its own to the exclusive pass; unclaimed it comes back
	local ok, err = pcall(entry.def.build, gui)
	if not ok then
		warn(string.format("[MenuManager] build for %q errored: %s", id, tostring(err)))
	end
end

-- First GuiObject under a built menu's ScreenGui — the panel we pop in/out (the ScreenGui itself
-- can't scale). nil for menus that parent nothing yet, in which case we just toggle Enabled.
local function rootChild(gui: ScreenGui): GuiObject?
	for _, c in gui:GetChildren() do
		if c:IsA("GuiObject") then
			return c
		end
	end
	return nil
end

local function render(id: string, entry: Entry, open: boolean)
	if entry.def.build then
		ensureBuilt(id, entry)
		local gui = entry.gui
		if gui then
			local child = rootChild(gui)
			if open then
				gui.Enabled = true
				if child then
					UIAnim.popIn(child)
				end
			elseif child then
				UIAnim.popOut(child, function()
					if not entry.open then -- a re-open mid-close keeps it up
						gui.Enabled = false
					end
				end)
			else
				gui.Enabled = false
			end
		end
	end
	if entry.def.setOpen then
		local onDone: (() -> ())? = nil
		if entry.def.async and not open then
			pendingCloses += 1
			local fired = false
			onDone = function()
				if fired then
					return
				end
				fired = true
				pendingCloses = math.max(0, pendingCloses - 1)
			end
		end
		-- xpcall, not pcall: a panel's setOpen is a whole entrance, and the message alone ("X is not a
		-- valid member of Y") names the instance that blew up but nothing about WHERE -- which leaves
		-- the reader grepping a dozen controllers for a property write. The stack is the answer.
		local ok, err = xpcall(entry.def.setOpen, function(e)
			return debug.traceback(tostring(e), 2)
		end, open, onDone)
		if not ok then
			warn(string.format("[MenuManager] setOpen for %q errored: %s", id, tostring(err)))
			if onDone then
				onDone() -- an errored close must not strand every menu behind it
			end
		end
	end
end

-- Block until async teardowns report back, so a menu can't open under a peer's fade. Bounded: one
-- menu that never calls onDone must not wedge the rest.
local AWAIT_TIMEOUT = 3
local function awaitPending()
	if pendingCloses <= 0 then
		return
	end
	local deadline = os.clock() + AWAIT_TIMEOUT
	while pendingCloses > 0 and os.clock() < deadline do
		task.wait()
	end
	if pendingCloses > 0 then
		warn("[MenuManager] async close didn't report back; continuing")
		pendingCloses = 0
	end
end

-- Reconcile the modal treatment against "is any modal menu open". Driven off one bool instead of
-- paired show/hide calls per menu, so Blur's refcount can't drift out of balance.
-- DEFERRED, and that's the whole point: opening a grouped modal closes its peer FIRST, so a direct
-- call would see zero modals open for an instant and tear the blur down + flash the lobby chrome
-- back in, only to raise both again a line later. Coalescing to one evaluation per frame means a
-- panel-to-panel swap never leaves the modal state at all.
local modalActive = false
local reconcileQueued = false

local function reconcileModal()
	if reconcileQueued then
		return
	end
	reconcileQueued = true
	task.defer(function()
		reconcileQueued = false
		local want = false
		for _, entry in entries do
			if entry.open and entry.def.modal then
				want = true
				break
			end
		end
		if want == modalActive then
			return
		end
		modalActive = want
		if want then
			Blur.show(MODAL_BLUR)
			UI.setContext(MODAL_CONTEXT, true, "MenuManager") -- chrome leaves as the panel zooms in
			return
		end
		Blur.hide() -- start clearing under the panel; the world sharpens as it goes
		-- The chrome comes back with no animation of its own (UI drives Visible), so snapping it on
		-- NOW would pop the whole lobby in behind a panel that is still shrinking on top of it. Let
		-- the exit land first: panel away, THEN lobby back.
		task.delay(UIAnim.EXIT_TIME, function()
			if not modalActive then
				UI.setContext(MODAL_CONTEXT, false, "MenuManager")
			end
		end)
	end)
end

-- BACKDROPS (MenuDef.backdrop) -- the ModalBackgrounds screen holds one authored full-bleed art frame
-- per look, all hidden, and a panel names the one it wants. Its DisplayOrder puts it under every other
-- screen, so it fills the space the modal treatment just cleared rather than covering anything.
-- Topmost-wins rather than refcounted: two backdrops on screen at once is two pieces of art fighting,
-- and the panel the player is actually looking at is the one whose look should win.
local DEFAULT_BACKDROP = "GreenBackground"
local activeBackdrop: string? = nil
local backdropQueued = false

local function backdropOf(def: MenuDef): string?
	local named = def.backdrop
	if type(named) == "string" then
		return named
	end
	if named == false then
		return nil
	end
	return if def.modal then DEFAULT_BACKDROP else nil
end

-- Deferred and coalesced for the same reason reconcileModal is: a grouped swap closes the outgoing
-- panel before it opens the incoming one, and a direct call would see nothing open in between.
local function reconcileBackdrop()
	if backdropQueued then
		return
	end
	backdropQueued = true
	task.defer(function()
		backdropQueued = false
		local want: string? = nil
		for i = #openStack, 1, -1 do
			local entry = entries[openStack[i]]
			local named = if entry and entry.open then backdropOf(entry.def) else nil
			if named then
				want = named
				break
			end
		end
		if want == activeBackdrop then
			return
		end
		activeBackdrop = want
		if want then
			ModalBackdrop.show(want)
		else
			ModalBackdrop.hide()
		end
	end)
end

-- PER-PANEL EXCLUSIVE CONTEXTS (MenuDef.exclusive) -- raised and dropped off the same open-set the
-- modal treatment runs on, so a panel can neither forget to drop its own nor hold it past its close.
-- Raising is IMMEDIATE (hiding more of the screen can never flash, and the panel's entrance starts in
-- this same frame); dropping waits out the exit, like the chrome above, so the screen behind doesn't
-- pop in under a panel still on its way off.
local activeExclusives: { [string]: boolean } = {}

-- A panel closed to make way for another is still ON SCREEN for the length of its exit, so it keeps
-- its blanking exemption (below) until that lands. Without the grace the incoming panel's context cuts
-- the outgoing one to black on its first frame, and a swap reads as a flicker rather than a handover.
local closingUntil: { [string]: number } = {}

local function reconcileExclusives()
	local want: { [string]: boolean } = {}
	for _, entry in entries do
		if entry.open and entry.def.exclusive then
			want[entry.def.exclusive] = true
		end
	end
	for ctx in want do
		if not activeExclusives[ctx] then
			activeExclusives[ctx] = true
			UI.setContext(ctx, true, "MenuManager")
		end
	end
	for ctx in activeExclusives do
		if not want[ctx] then
			activeExclusives[ctx] = nil
			task.delay(UIAnim.EXIT_TIME, function()
				if not activeExclusives[ctx] then -- a re-open inside the exit keeps it up
					UI.setContext(ctx, false, "MenuManager")
				end
			end)
		end
	end
end

-- THE INVARIANT, ENFORCED AND THEN CHECKED: a menu that is open is on screen.
--   * enforced -- every open menu's roots are exempt from exclusive blanking (the provider at the
--     bottom of this file). That is what makes "which context is up" irrelevant to whether the panel
--     the player just opened is visible, and it retires the old habit of naming each panel by hand in
--     every whitelist it might ever be opened over.
--   * checked -- see auditOpen. Enforcement only covers the ways WE know of to blank a screen.
--
-- One re-apply per frame. The exempt set changes with no context change at all (a panel opening over
-- an exclusive is exactly that), so without this nothing would re-resolve the screen for it.
local settleQueued = false

local function settle()
	if settleQueued then
		return
	end
	settleQueued = true
	task.defer(function()
		settleQueued = false
		UI.apply()
	end)
end

-- Visible AND under an enabled ScreenGui AND not inside a hidden parent: "the player can see this".
local function onScreen(node: Instance): boolean
	local n: Instance? = node
	while n do
		if n:IsA("GuiObject") and not (n :: GuiObject).Visible then
			return false
		elseif n:IsA("ScreenGui") then
			return (n :: ScreenGui).Enabled
		elseif n:IsA("PlayerGui") then
			return true
		end
		n = n.Parent
	end
	return false
end

-- A panel the player asked for that they cannot see is the bug this whole file exists to prevent, and
-- it is silent by nature: the registry says open, the controller believes it is open, and the screen is
-- blank. So ask, one beat after the entrance has had its chance to run, and name the context sitting on
-- it if there is one. Not fatal and not healed -- a wrong guess at healing hides the real cause -- but
-- never again invisible in the log.
local AUDIT_DELAY = 0.25 -- longer than any entrance; short enough to land while the panel is still up

local function auditOpen(id: string)
	task.delay(AUDIT_DELAY, function()
		local entry = entries[id]
		if not (entry and entry.open) then
			return
		end
		local roots = MenuManager.rootsOf(id)
		if #roots == 0 then
			return -- nothing declared to check; `roots` is what makes a menu auditable
		end
		for _, root in roots do
			if onScreen(root) then
				return
			end
		end
		local blocker = UI.blockedBy(roots[1])
		warn(string.format(
			"[MenuManager] %q is open but nothing of it is on screen%s",
			id,
			if blocker then ` — the "{blocker}" exclusive context is blanking it` else " — check its own render"))
	end)
end

-- MOVEMENT LOCK -- a menu is a "stop and look" state, so freeze the character (and hide the mobile
-- move thumbstick) while ANY menu is open. Driven off the same open-set as the modal treatment via a
-- single bool, so a second panel can't double-disable and closing the LAST one always re-enables.
-- Uses the default PlayerModule Controls: one call covers keyboard/gamepad/touch AND removes the
-- touch-controls GUI, so there's nothing device-specific to special-case.
local controlsCache: any = nil
local function getControls(): any
	if controlsCache then
		return controlsCache
	end
	local lp = Players.LocalPlayer
	local ps = lp and lp:FindFirstChild("PlayerScripts")
	local pm = ps and ps:FindFirstChild("PlayerModule")
	if not pm then
		return nil -- not injected yet; retried on the next open
	end
	local ok, moduleTable = pcall(require, pm)
	if not ok then
		return nil
	end
	local ok2, controls = pcall(function()
		return moduleTable:GetControls()
	end)
	if not ok2 then
		return nil
	end
	controlsCache = controls
	return controls
end

local movementFrozen = false
local function setMovementFrozen(on: boolean)
	if on == movementFrozen then
		return
	end
	local controls = getControls()
	if not controls then
		return -- leave `movementFrozen` false so the next open retries once Controls exist
	end
	movementFrozen = on
	if on then
		controls:Disable()
	else
		controls:Enable()
	end
end

-- NO CHARACTER TO MOVE: PlayerRider stows the real body for as long as a rider is drawn, and the
-- PlayerModule left enabled over the gap calls Player:Move against a body that isn't there on every
-- frame -- by far the loudest line in the analytics, on both sides of the lobby/match split.
--
-- The one place those controls still have a job with no character is a kart being steered by the
-- "roblox" MobileAssist scheme, where the PlayerModule's own thumbstick IS the steering
-- (InGameHud/RobloxStick polls GetMoveVector). Asked only OUTSIDE the lobby: the scheme answers off a
-- staff dropdown that a PC account can set too, and it must not buy anyone free movement in the hub.
--
-- Lazy require: MobileAssist reaches KartTuning and InputMode, and pulling that whole chain in at the
-- top of MenuManager cycles back through Import.
local function noBodyToMove(): boolean
	local lp = Players.LocalPlayer
	if not lp or lp.Character then
		return false
	end
	local zone = lp:GetAttribute(Zones.ATTR)
	if typeof(zone) ~= "string" or Zones.isLobbySide(zone :: string) then
		return true
	end
	local ok, scheme = pcall(function()
		return require(script.Parent:WaitForChild("MobileAssist")).scheme()
	end)
	return not (ok and scheme == "roblox")
end

-- Deferred + coalesced for the same reason the modal reconcile is: a grouped panel swap closes its
-- peer (open-set momentarily empty) before opening the next, and a direct call would re-enable then
-- disable — flashing the thumbstick back for a frame. One evaluation per frame off the final open-set.
local movementReconcileQueued = false
local function reconcileMovement()
	-- THE STOW CANNOT WAIT FOR THE DEFER. PlayerRider clears `Character` on the server, and in the
	-- frame between that replicating and the deferred pass running, the PlayerModule gets a
	-- RenderStepped and calls Player:Move against a body that is already gone -- one engine warning
	-- per race. Freezing early can never flicker: there is nothing to move.
	if noBodyToMove() then
		setMovementFrozen(true)
	end
	if movementReconcileQueued then
		return
	end
	movementReconcileQueued = true
	task.defer(function()
		movementReconcileQueued = false
		-- Only menus that ASK to freeze count. Most panels are "stop and look", but Settings is
		-- reachable from the topbar anywhere and reads as an overlay, not a place you go — being
		-- rooted to the spot while you turn the volume down is just being stuck.
		local freeze = noBodyToMove()
		for _, id in openStack do
			local e = entries[id]
			if e and e.def.freeze ~= false then
				freeze = true
				break
			end
		end
		setMovementFrozen(freeze)
	end)
end

-- A respawn hands the player a new character with the default controls ENABLED, whatever we last told
-- the PlayerModule — so dying (or resetting) with a menu up walked you around behind it. The memo is
-- what would swallow the re-freeze, so clear it and let the reconcile above answer again off the
-- open-set. Nothing to do on the way out of a menu: enabling twice is a no-op.
local function refreezeAfterRespawn()
	if not movementFrozen then
		return
	end
	movementFrozen = false
	reconcileMovement()
end

-- `silent` suppresses the cue for closes the player didn't ask for: a peer being swapped out from
-- under the panel they DID open (the incoming open cue is the swap), and teardowns driven by
-- something else entirely (leaving the lobby, unregistering an admin menu).
-- A VETO ON CLOSING, for a step the player must not be able to walk out of (onboarding's guided
-- purchase). Keyed by menu id; return false to refuse.
--
-- It lives HERE rather than in the panel because there are four ways out of one -- the authored X, the
-- close key, the gamepad's B, and a controller calling close() -- and they all come through setOpen.
-- Guarding the button alone leaves the other three open, which on a pad is the only way out a console
-- player has.
--
-- `force` is what the GAME uses to take a screen down (closeAll on a zone change, a race starting) and
-- it always wins: a guard left up by a controller that died would otherwise strand a panel over the
-- lobby for the rest of the session.
local closeGuards: { [string]: ((silent: boolean) -> boolean)? } = {}

-- ...and the mirror of it: one veto over OPENING anything, for a state that owns the whole screen
-- (onboarding walking the player through the lobby). Global rather than per-menu because the point is
-- everything it was NOT told about -- a per-menu list would silently let through every panel added
-- after it was written. Return false to refuse.
local openGuard: ((id: string) -> boolean)? = nil

local function setOpen(id: string, open: boolean, silent: boolean?, force: boolean?)
	local entry = entries[id]
	if not entry then
		warn(string.format("[MenuManager] open/close of unknown menu %q", id))
		return
	end
	if entry.open == open then
		return
	end
	if not open and not force then
		local guard = closeGuards[id]
		-- The guard is told WHY. `silent` is a close the player did not ask for -- a peer swapping this
		-- panel out -- and a guard that refuses one of those leaves both panels on screen at once.
		if guard and guard(silent == true) == false then
			return
		end
	end
	if open and openGuard and openGuard(id) == false then
		return
	end
	-- Nothing may open under the join loading screen. It sinks input, but a menu can also be opened by
	-- a world prompt or a controller reacting to state, and the panel renders OVER the overlay — you
	-- close it and the loading screen you thought was gone is still there.
	if open and BootGate.isActive() then
		return
	end

	-- A grouped menu changing state — EITHER way — takes the layered children with it. They have no
	-- group of their own (they layer rather than replace), which is exactly why the peer pass below
	-- can't see them: whatever they were sitting on top of is going away, so they go too.
	if entry.def.group then
		for otherId, other in entries do
			if other.open and other.def.layered then
				setOpen(otherId, false, true)
			end
		end
	end

	-- Exclusivity: opening a grouped menu closes its peers first, and waits out any that tear down
	-- asynchronously (yields — callers are event handlers, which already run on their own thread).
	if open and entry.def.group then
		for otherId, other in entries do
			if otherId ~= id and other.open and other.def.group == entry.def.group then
				setOpen(otherId, false, true)
			end
		end
		awaitPending()
		if entry.open == open then
			return -- something raced us to it while we waited
		end
	end

	entry.open = open
	reconcileModal()
	reconcileBackdrop() -- deferred, so it reads the openStack updated further down, not this frame's
	reconcileExclusives() -- before render: the screen it blanks must already be gone as the panel rises
	reconcileMovement()
	if not silent and entry.def.cue ~= false then
		if open then
			UiSound.play(UiSound.OPEN, OPEN_VOLUME)
		else
			UiSound.close()
		end
	end
	render(id, entry, open)

	local idx = table.find(openStack, id)
	if idx then
		table.remove(openStack, idx)
	end
	if open then
		table.insert(openStack, id)
		closingUntil[id] = nil
		auditOpen(id)
	else
		closingUntil[id] = os.clock() + UIAnim.EXIT_TIME
		task.delay(UIAnim.EXIT_TIME, settle) -- re-resolve once the grace is over
	end
	settle()

	for _, fn in observers do
		task.spawn(fn, id, open, silent == true)
	end
end

function MenuManager.register(id: string, def: MenuDef)
	local existing = entries[id]
	if existing then
		warn(string.format("[MenuManager] menu %q re-registered (replacing previous def)", id))
		if existing.def.key and byKey[existing.def.key] == id then
			byKey[existing.def.key] = nil
		end
		existing.def = def
	else
		entries[id] = { def = def, open = false, gui = nil, built = false }
	end
	for _, root in def.roots or {} do
		claim(id, root)
	end
	-- A setOpen menu with nothing claimed is invisible to UI's restore pass, which is the difference
	-- between a panel that stays shut when a match blanks it and one that reappears over the race. Asked
	-- late because an authored screen can arrive behind a UI.wait long after Init (see addRoots).
	if not (def.roots or def.build) then
		task.delay(20, function()
			local e = entries[id]
			if e and not e.def.roots then
				warn(string.format(
					"[MenuManager] %q declares no roots — UI can hand its panel back after it closes (see MenuDef.roots)",
					id))
			end
		end)
	end
	if def.key then
		local bound = byKey[def.key]
		if bound and bound ~= id then
			warn(string.format("[MenuManager] key %s is already bound to %q — %q now overrides it (pick distinct keys)",
				tostring(def.key), bound, id))
		end
		byKey[def.key] = id
	end
end

function MenuManager.unregister(id: string)
	local entry = entries[id]
	if not entry then
		return -- idempotent
	end
	setOpen(id, false, true)
	if entry.def.key and byKey[entry.def.key] == id then
		byKey[entry.def.key] = nil
	end
	if entry.gui then
		entry.gui:Destroy()
	end
	entries[id] = nil
end

-- Declare a root after registration, for a menu whose screen is authored and only resolves later (the
-- garage waits on KartsGarage). Registering without one and never adding it is the leak MenuDef.roots
-- describes; this is how a late-bound screen closes that hole without holding up its registration.
function MenuManager.addRoots(id: string, roots: { Instance })
	local entry = entries[id]
	if not entry then
		warn(string.format("[MenuManager] addRoots for unknown menu %q", id))
		return
	end
	local list = entry.def.roots
	if not list then
		list = {}
		entry.def.roots = list
	end
	for _, root in roots do
		if not table.find(list :: { Instance }, root) then
			table.insert(list :: { Instance }, root)
		end
		claim(id, root)
	end
end

function MenuManager.open(id: string)
	setOpen(id, true)
end
-- `silent`: the caller is playing its own cue for this close (committing to something from inside the
-- panel), so the dismissal cue would double up.
function MenuManager.close(id: string, silent: boolean?)
	setOpen(id, false, silent)
end
function MenuManager.toggle(id: string)
	local entry = entries[id]
	setOpen(id, not (entry and entry.open))
end
function MenuManager.observe(fn: (id: string, open: boolean, silent: boolean) -> ()): () -> ()
	table.insert(observers, fn)
	return function()
		local idx = table.find(observers, fn)
		if idx then
			table.remove(observers, idx)
		end
	end
end

-- Yields until every async teardown has reported back (MenuDef.async). Grouped opens do this for
-- themselves; this is for a screen that is NOT a menu and would otherwise rise into a panel's fade —
-- the training ability picker opening through the garage's.
function MenuManager.awaitPending()
	awaitPending()
end

function MenuManager.isOpen(id: string): boolean
	local entry = entries[id]
	return entry ~= nil and entry.open
end

-- The menu CLOSE_KEY / ButtonB would dismiss: most-recently opened.
function MenuManager.topOpen(): string?
	return openStack[#openStack]
end

-- Where a menu's content lives, for anything that has to reach INTO an open panel — gamepad
-- navigation picking a button to select. Declared `roots` first (the accurate answer); a `build`
-- menu's manager-owned ScreenGui otherwise.
function MenuManager.rootsOf(id: string): { Instance }
	local entry = entries[id]
	if not entry then
		return {}
	end
	if entry.def.roots then
		return entry.def.roots
	end
	local gui = entry.gui
	local child = if gui then rootChild(gui) else nil
	return if child then { child } else {}
end

-- "is ANY menu up?" — for things that aren't menus themselves but must not talk over one (the
-- all-tasks-done flourish). Prefer groupOpen when you mean a specific family.
function MenuManager.anyOpen(): boolean
	return #openStack > 0
end

-- "is anything in this group up?" — lets other systems derive state (InteractionController hides its
-- prompts off this) instead of every menu remembering to tell them on open AND on close.
function MenuManager.groupOpen(group: string): boolean
	for _, entry in entries do
		if entry.open and entry.def.group == group then
			return true
		end
	end
	return false
end
-- Every menu that is up, most-recently-opened first.
function MenuManager.openIds(): { string }
	local out = table.clone(openStack)
	table.sort(out) -- callers report this; a stable order reads the same every time
	return out
end

-- Both are teardowns driven by something other than the player (a zone change, a match starting), so
-- they close silently — a cue here would fire out of nowhere with no panel in front of you.
-- Top of the stack down, so a layered child is dismissed before the panel it was sitting on rather
-- than being swept along by it: the peer pass inside setOpen is exclusivity, not teardown order, and
-- what it takes with it depends on which key `entries` happened to hand out first.
-- The game taking the screen down, so it goes past any close guard (see closeGuards).
function MenuManager.closeAll()
	local stack = table.clone(openStack)
	for i = #stack, 1, -1 do
		setOpen(stack[i], false, true, true)
	end
end

-- Refuse closes of `id` while `fn` returns false; nil clears it. Always pair the set with the clear
-- off the same state, and never leave one behind a timeout. `silent` says the close was NOT the
-- player's doing: a guard standing in for a Back step must let those through (see setOpen).
function MenuManager.setCloseGuard(id: string, fn: ((silent: boolean) -> boolean)?)
	closeGuards[id] = fn
end

-- Refuse every menu `fn` returns false for; nil clears it. One at a time: a second caller would be a
-- second thing that can strand the lobby with no menus, and there is only one state in the game that
-- owns the screen this way.
function MenuManager.setOpenGuard(fn: ((id: string) -> boolean)?)
	openGuard = fn
end
function MenuManager.closeGroup(group: string)
	for id, entry in entries do
		if entry.def.group == group then
			setOpen(id, false, true, true)
		end
	end
end

-- "This node belongs to a menu that is OPEN" — the registry's half of the invariant above. UI asks it
-- for every unit an exclusive context would blank, and for anything that lights up while one is held.
-- BOTH directions of the ancestry are allowed: the unit UI reasons about is a whole ScreenGui (or a
-- container's top-level Frame), and a root can sit either side of that line — a panel IS the unit, a
-- deeper root is inside one, and hiding that outer unit would take the panel with it.
do
	local lp = Players.LocalPlayer
	if lp then
		lp.CharacterAdded:Connect(refreezeAfterRespawn)
		lp.CharacterRemoving:Connect(reconcileMovement)
		-- PlayerRider stows by assigning `player.Character = nil` on the server, which is a property
		-- write and not a respawn -- the two signals above can both miss it, leaving the PlayerModule
		-- driving a body that is already gone.
		lp:GetPropertyChangedSignal("Character"):Connect(reconcileMovement)
		lp:GetAttributeChangedSignal(Zones.ATTR):Connect(reconcileMovement)
		if not lp.Character then
			reconcileMovement()
		end
	end
end

UI.addAllowProvider(function(node: Instance): boolean
	for id, entry in entries do
		local closing = closingUntil[id]
		if entry.open or (closing ~= nil and os.clock() < closing) then
			for _, root in MenuManager.rootsOf(id) do
				if root == node or root:IsDescendantOf(node) or node:IsDescendantOf(root) then
					return true
				end
			end
		end
	end
	return false
end)

UserInputService.InputBegan:Connect(function(input, gameProcessed)
	-- Tested BEFORE gameProcessed, unlike everything below it. The gamepad virtual cursor is parked over
	-- a button most of the time it is up, which makes every press read as processed — gate on it and a
	-- console player has no way back out of a panel. Safe to check early because a pad button, unlike the
	-- "x" of CLOSE_KEY, can never be someone typing. Both only act while a menu is UP, which is what
	-- keeps L1 free for whatever it does in a kart.
	if (input.KeyCode == BACK_PAD or input.KeyCode == BACK_PAD_ALT) and #openStack > 0 then
		setOpen(openStack[#openStack], false)
		return
	end
	if gameProcessed then
		return -- typing in a TextBox, etc. — don't fire menu hotkeys (or eat a typed "x" as a close)
	end
	-- CLOSE_KEY dismisses the most-recent menu. Returning here means it can never also be a toggle key.
	if input.KeyCode == CLOSE_KEY then
		local top = openStack[#openStack]
		if top then
			setOpen(top, false)
		end
		return
	end
	local id = byKey[input.KeyCode]
	if id then
		MenuManager.toggle(id)
	end
end)

return MenuManager
