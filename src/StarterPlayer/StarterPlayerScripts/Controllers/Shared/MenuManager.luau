--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: MenuManager
--[[@description:
	Registry + controller for toggleable client menus. A menu registers an id, optional toggle
	key, optional exclusivity `group`, and EITHER `setOpen(open)` (owns its UI) OR `build(gui)`
	(manager lazy-builds a ScreenGui on first open). Owns the single InputBegan routing toggle
	keys + the X close key, so keybinds can't collide and grouped panels can't stack. Also owns the
	shared open/close cue, so a panel is audible on both edges however it was dismissed.

	THE INVARIANT: any screen that takes over the display -- one that raises a UI EXCLUSIVE context --
	must be registered here, in the "panel" group, and EVERY path that opens or closes it must go
	through MenuManager. Two exclusive screens up at once do not merge; UI picks ONE whitelist by
	EXCLUSIVE_PRIORITY, so the loser is hidden while its controller still believes it is open -- and it
	springs back the moment the winner closes. Registering is what makes that unrepresentable: opening
	any panel closes its peer first, and the peer's own close drops its own context. A close that
	bypasses this leaves `entry.open` true forever, and the NEXT open returns early as a no-op (the
	garage that could never be reopened after a match revoked it).
]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local BootGate = require(script.Parent:WaitForChild("BootGate"))
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))
local Blur = require(script.Parent:WaitForChild("Blur"))
local UI = require(script.Parent:WaitForChild("UI"))
local UiSound = require(script.Parent:WaitForChild("UiSound"))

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
	roots: { GuiObject }?,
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
local observers: { (id: string, open: boolean) -> () } = {}
local pendingCloses = 0 -- async teardowns still in flight (see MenuDef.async)

local function playerGui(): PlayerGui?
	local lp = Players.LocalPlayer
	return lp and lp:FindFirstChildOfClass("PlayerGui")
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
		local ok, err = pcall(entry.def.setOpen, open, onDone)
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

-- Deferred + coalesced for the same reason the modal reconcile is: a grouped panel swap closes its
-- peer (open-set momentarily empty) before opening the next, and a direct call would re-enable then
-- disable — flashing the thumbstick back for a frame. One evaluation per frame off the final open-set.
local movementReconcileQueued = false
local function reconcileMovement()
	if movementReconcileQueued then
		return
	end
	movementReconcileQueued = true
	task.defer(function()
		movementReconcileQueued = false
		-- Only menus that ASK to freeze count. Most panels are "stop and look", but Settings is
		-- reachable from the topbar anywhere and reads as an overlay, not a place you go — being
		-- rooted to the spot while you turn the volume down is just being stuck.
		local freeze = false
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

-- `silent` suppresses the cue for closes the player didn't ask for: a peer being swapped out from
-- under the panel they DID open (the incoming open cue is the swap), and teardowns driven by
-- something else entirely (leaving the lobby, unregistering an admin menu).
local function setOpen(id: string, open: boolean, silent: boolean?)
	local entry = entries[id]
	if not entry then
		warn(string.format("[MenuManager] open/close of unknown menu %q", id))
		return
	end
	if entry.open == open then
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
	end

	for _, fn in observers do
		task.spawn(fn, id, open)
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
	-- Asked at restore time, not now, so it always reflects the CURRENT open state.
	for _, root in def.roots or {} do
		UI.own(root, function()
			local e = entries[id]
			return e ~= nil and e.open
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
function MenuManager.observe(fn: (id: string, open: boolean) -> ()): () -> ()
	table.insert(observers, fn)
	return function()
		local idx = table.find(observers, fn)
		if idx then
			table.remove(observers, idx)
		end
	end
end

function MenuManager.isOpen(id: string): boolean
	local entry = entries[id]
	return entry ~= nil and entry.open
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
-- Both are teardowns driven by something other than the player (a zone change, a match starting), so
-- they close silently — a cue here would fire out of nowhere with no panel in front of you.
function MenuManager.closeAll()
	for id in entries do
		setOpen(id, false, true)
	end
end
function MenuManager.closeGroup(group: string)
	for id, entry in entries do
		if entry.def.group == group then
			setOpen(id, false, true)
		end
	end
end

-- "AbilityLoadout" -> "Ability Loadout"
local function prettify(id: string): string
	return (id:gsub("(%l)(%u)", "%1 %2"))
end

-- Drives the launcher list, rebuilt on open so admin-gated menus appear only while registered.
function MenuManager.listMenus(): { { id: string, label: string, key: Enum.KeyCode? } }
	local out = {}
	for id, entry in entries do
		table.insert(out, { id = id, label = entry.def.label or prettify(id), key = entry.def.key })
	end
	table.sort(out, function(a, b)
		return a.label < b.label
	end)
	return out
end

local launcherGui: ScreenGui? = nil

-- One "☰" button (top-left) opening a tap-list of every menu; the only way to reach menus on touch. Call once.
function MenuManager.attachLauncher()
	if launcherGui then
		return
	end
	local pg = playerGui()
	if not pg then
		return
	end
	local gui = Instance.new("ScreenGui")
	gui.Name = "MenuLauncher"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 45
	gui.Parent = pg
	launcherGui = gui

	local btn = Instance.new("TextButton")
	btn.Name = "LauncherBtn"
	btn.AnchorPoint = Vector2.new(0, 0)
	btn.Position = UDim2.new(0, 16, 0, 16)
	btn.Size = UDim2.fromOffset(46, 46)
	btn.BackgroundColor3 = Color3.fromRGB(24, 25, 34)
	btn.BackgroundTransparency = 0.15
	btn.Text = "\u{2630}" -- hamburger
	btn.TextSize = 24
	btn.Font = Enum.Font.GothamBold
	btn.TextColor3 = Color3.fromRGB(220, 225, 235)
	btn.AutoButtonColor = true
	btn.Parent = gui
	local bc = Instance.new("UICorner")
	bc.CornerRadius = UDim.new(0, 12)
	bc.Parent = btn

	local list = Instance.new("Frame")
	list.Name = "List"
	list.AnchorPoint = Vector2.new(0, 0)
	list.Position = UDim2.new(0, 16, 0, 70)
	list.Size = UDim2.new(0, 210, 0, 0)
	list.AutomaticSize = Enum.AutomaticSize.Y
	list.BackgroundColor3 = Color3.fromRGB(15, 16, 22)
	list.BackgroundTransparency = 0.1
	list.BorderSizePixel = 0
	list.Visible = false
	list.Parent = gui
	local lc = Instance.new("UICorner")
	lc.CornerRadius = UDim.new(0, 10)
	lc.Parent = list
	local ll = Instance.new("UIListLayout")
	ll.Padding = UDim.new(0, 4)
	ll.SortOrder = Enum.SortOrder.LayoutOrder
	ll.Parent = list
	local lpad = Instance.new("UIPadding")
	lpad.PaddingTop = UDim.new(0, 6)
	lpad.PaddingBottom = UDim.new(0, 6)
	lpad.PaddingLeft = UDim.new(0, 6)
	lpad.PaddingRight = UDim.new(0, 6)
	lpad.Parent = list

	local function rebuild()
		for _, ch in list:GetChildren() do
			if ch:IsA("TextButton") then
				ch:Destroy()
			end
		end
		for i, m in MenuManager.listMenus() do
			local row = Instance.new("TextButton")
			row.Size = UDim2.new(1, 0, 0, 30)
			row.BackgroundColor3 = Color3.fromRGB(35, 38, 50)
			row.BorderSizePixel = 0
			row.AutoButtonColor = true
			row.Font = Enum.Font.GothamMedium
			row.TextSize = 13
			row.TextColor3 = Color3.fromRGB(225, 230, 240)
			row.TextXAlignment = Enum.TextXAlignment.Left
			row.LayoutOrder = i
			local hint = if m.key then "  (" .. m.key.Name .. ")" else ""
			row.Text = "  " .. m.label .. hint
			row.Parent = list
			local rc = Instance.new("UICorner")
			rc.CornerRadius = UDim.new(0, 6)
			rc.Parent = row
			row.Activated:Connect(function()
				list.Visible = false
				MenuManager.toggle(m.id)
			end)
		end
	end

	btn.Activated:Connect(function()
		if list.Visible then
			list.Visible = false
		else
			rebuild()
			list.Visible = true
		end
	end)
end

UserInputService.InputBegan:Connect(function(input, gameProcessed)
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
