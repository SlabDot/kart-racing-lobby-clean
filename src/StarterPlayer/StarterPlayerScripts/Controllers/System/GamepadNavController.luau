--!strict
--@title: GamepadNavController
--[[@description:
	Makes the UI reachable with a controller. Opening a panel raises the engine's gamepad virtual cursor
	(GamepadService) and closing the last one puts it away, so menus are pointed at rather than stepped
	through: the panels are laid out for a mouse, and selection navigation can only reach GuiButtons —
	not the scrolling lists, drag handles or world SurfaceGui boards. View/Share toggles it by hand, and
	whenever it is off, selection navigation takes over as the fallback.

	Also owns the lobby's pad shortcuts to the hotbar panels. Every open and close goes through
	MenuManager, so all of this hangs off one observer rather than per-panel wiring.
]]

local GamepadService = game:GetService("GamepadService")
local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Icon = require(ReplicatedStorage.Scripts.Utilities.ClientModuleUtils._Icon) -- TopbarPlus v3
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local InputMode = Import("InputMode")
local MenuManager = Import("MenuManager")
local PlayerState = Import("PlayerState")

local GamepadNavController = {}

local player = Players.LocalPlayer

-- Lobby shortcuts, by MenuManager id (the D-pad ones are also the hotbar button names). Bound OUTSIDE
-- a kart only: the D-pad is the gamepad steering bind and ButtonX is ability slot 1, so every one of
-- these would fight a drive bind on the track.
local SHORTCUT_MENUS: { [Enum.KeyCode]: string } = {
	[Enum.KeyCode.DPadLeft] = "Garage",
	[Enum.KeyCode.DPadDown] = "Quests",
	[Enum.KeyCode.DPadRight] = "Shop",
	[Enum.KeyCode.DPadUp] = "Backpack",
	[Enum.KeyCode.ButtonX] = "PlayMenu", -- Square on a DualShock, X on an Xbox pad
	[Enum.KeyCode.ButtonY] = "InviteFriends", -- Triangle on a DualShock, Y on an Xbox pad
}

local PLAY_MENU = "PlayMenu"
local INVITE_MENU = "InviteFriends"

-- The panel to reopen once the invite panel closes. InviteFriends is a grouped "panel", so reaching it
-- from the mode picker necessarily closes the picker -- the trip back is what makes that invisible, and
-- what stops Triangle from costing the player the mode they were half-way through choosing.
local returnTo: string? = nil

-- View on an Xbox pad, the touchpad click on a DualSense (that is what ButtonSelect resolves to there).
-- Picked because it is the only utility button with no drive bind and no UI meaning of its own: A
-- activates, B is back, X and Y are the shortcuts above, and Start belongs to the platform menu.
local CURSOR_KEY = Enum.KeyCode.ButtonSelect
local TOGGLE_DEBOUNCE = 0.2
local lastToggleAt = 0

-- How deep to search an opened panel for something to select. Panels nest a few frames deep
-- (Panel > Main > Content > Row > Button); an unbounded walk over a long scrolling list is wasted work.
local MAX_DEPTH = 8

-- `Active` is the test for "this is a REAL button", not something to go and set. Authored panels stack a
-- transparent hit target over inert art, and both are GuiButtons; the art ships Active=false and
-- UIAnim.bindButton turns it true only on the one it binds a handler to. Waking the rest up puts a live
-- overlay on top of the target underneath, which eats the click while the art still plays its press
-- animation — a buy button that animates and never buys.
-- Genuinely on screen: every ancestor up to an ENABLED ScreenGui visible too. `node.Visible` alone is
-- not enough — a button inside a closed panel never stops being visible in its own right, and both
-- GuiService.SelectedObject and GamepadService:EnableGamepadCursor REJECT such a node outright
-- ("must have all parents with visible == true"), which cost us the pointer entirely.
local function onScreen(node: GuiObject): boolean
	if node.AbsoluteSize.X <= 0 or node.AbsoluteSize.Y <= 0 then
		return false
	end
	-- Visible-and-parented is not the whole test: the engine refuses an anchor sitting off the screen
	-- too ("because it is outside the viewport"), and a refused Enable leaves NO pointer. Live hit this
	-- on WinPanel.Actions, which is parked off-rect until it animates in.
	local cam = workspace.CurrentCamera
	if cam then
		local vp, pos, size = cam.ViewportSize, node.AbsolutePosition, node.AbsoluteSize
		if pos.X + size.X <= 0 or pos.Y + size.Y <= 0 or pos.X >= vp.X or pos.Y >= vp.Y then
			return false
		end
	end
	local cur: Instance? = node
	while cur do
		if cur:IsA("GuiObject") and not (cur :: GuiObject).Visible then
			return false
		end
		if cur:IsA("ScreenGui") then
			return (cur :: ScreenGui).Enabled
		end
		cur = cur.Parent
	end
	return false
end

local function isSelectable(o: Instance): boolean
	if not o:IsA("GuiButton") then
		return false
	end
	local b = o :: GuiButton
	return b.Active and onScreen(b)
end

-- Selectable is safe to set: it only adds the button to gamepad navigation and changes nothing about
-- which node receives a click.
local function claim(b: GuiButton)
	b.Selectable = true
end

-- Topmost-then-leftmost button in the panel: where a player's eye lands, and stable across reflows in a
-- way "first child" is not (authoring order has nothing to do with layout).
local function firstButton(root: Instance): GuiButton?
	local best: GuiButton? = nil
	local function walk(node: Instance, depth: number)
		if depth > MAX_DEPTH then
			return
		end
		for _, child in node:GetChildren() do
			if isSelectable(child) then
				local b = child :: GuiButton
				claim(b)
				local bp = if best then best.AbsolutePosition else nil
				local cp = b.AbsolutePosition
				if not bp or cp.Y < bp.Y - 2 or (math.abs(cp.Y - bp.Y) <= 2 and cp.X < bp.X) then
					best = b
				end
			end
			if child:IsA("GuiObject") and (child :: GuiObject).Visible then
				walk(child, depth + 1)
			end
		end
	end
	walk(root, 0)
	return best
end

-- Whatever real button is on screen, for a menu that declares no `roots` (the Garage: it owns a 3D
-- showcase rather than a panel, so MenuManager has nothing to hand us). Without this such a menu has no
-- anchor AND nothing selectable -- a controller in the garage could not press its own exit button.
local function onScreenButton(): GuiButton?
	local pg = player:FindFirstChildOfClass("PlayerGui")
	if not pg then
		return nil
	end
	local best: GuiButton? = nil
	for _, gui in pg:GetChildren() do
		if gui:IsA("ScreenGui") and gui.Enabled then
			local found = firstButton(gui)
			if found then
				local bp = if best then best.AbsolutePosition else nil
				local cp = found.AbsolutePosition
				if not bp or cp.Y < bp.Y - 2 or (math.abs(cp.Y - bp.Y) <= 2 and cp.X < bp.X) then
					best = found
				end
			end
		end
	end
	return best
end

-- Every button the menu owns, or the on-screen fallback for a rootless one.
local function menuButton(id: string): GuiButton?
	for _, root in MenuManager.rootsOf(id) do
		local b = firstButton(root)
		if b then
			return b
		end
	end
	return onScreenButton()
end

local function cursorOn(): boolean
	return GamepadService.GamepadCursorEnabled
end

local function select(id: string)
	-- The cursor and the selection are two ways to point at the same button; running both leaves a
	-- highlight parked somewhere the player is not looking, and the D-pad fighting the pointer.
	if cursorOn() then
		return
	end
	local b = menuButton(id)
	-- Re-checked here, not just when it was found: a panel can animate shut in the frame between, and
	-- the engine rejects a selection whose ancestors have gone invisible ("invalid GuiObject").
	if b and b.Parent and onScreen(b) then
		GuiService.SelectedObject = b
	end
end

local function clearSelection()
	if GuiService.SelectedObject then
		GuiService.SelectedObject = nil
	end
end

-- Where the pointer should appear. The engine takes a GuiObject to start from, so it lands ON the panel
-- the player is looking at rather than wherever it was last left (or dead centre over the world).
local function cursorAnchor(): GuiObject?
	local selected = GuiService.SelectedObject
	if selected then
		return selected
	end
	local top = MenuManager.topOpen()
	return if top then menuButton(top) else onScreenButton()
end

local function setCursor(on: boolean, anchorOverride: GuiObject?)
	if on then
		-- No early-out on the enable side: Enable also REPOSITIONS an already-shown cursor, which is how
		-- opening a second panel over the first moves the pointer onto the one now in front.
		clearSelection()
		-- The argument is required -- calling it bare throws "Argument 1 missing or nil" -- but an explicit
		-- nil is accepted and just leaves the pointer where it was. pcall'd anyway: this is the one call
		-- that must never take the lobby down.
		local anchor = anchorOverride or cursorAnchor()
		-- Re-checked here, not just where it was found: the engine REFUSES an anchor whose parents are
		-- not all visible, and a refused call leaves the player with NO pointer rather than a badly
		-- placed one. Dropping to nil keeps the cursor wherever it was, which always beats not appearing.
		if anchor and not (anchor.Parent and onScreen(anchor)) then
			anchor = nil
		end
		pcall(function()
			GamepadService:EnableGamepadCursor(anchor)
		end)
	elseif cursorOn() then
		pcall(function()
			GamepadService:DisableGamepadCursor()
		end)
		-- Hand the player back to whatever the cursor took over from, so dismissing it does not leave a
		-- panel that can no longer be driven by either pointer.
		local top = MenuManager.topOpen()
		if top then
			select(top)
		end
	end
end

-- PUBLIC — for a full-screen picker that is NOT a MenuManager panel (the post-vote Selection screen
-- drives GridSelector directly), so it can raise the pointer the same way a panel does.
--
-- The claim is what makes it stick: Selection runs inside the match zone, so the "driving takes the
-- cursor away" rule below would otherwise pull the pointer out from under the picker, and the manual
-- toggle would refuse to bring it back.
local pointerClaimed = false

function GamepadNavController.claimPointer(anchor: GuiObject?)
	pointerClaimed = true
	if InputMode.isGamepad() then
		setCursor(true, anchor)
	end
end

-- Unconditional on purpose. Early-returning when `pointerClaimed` was already false meant a pointer
-- raised down any OTHER path -- a panel that was up when the picker opened, the manual toggle, a claim
-- lost to an error -- survived the picker closing, and the player went into the race with the stick
-- still driving a cursor instead of the kart. Releasing something nobody claimed costs nothing;
-- failing to release it strands the controller.
function GamepadNavController.releasePointer()
	pointerClaimed = false
	setCursor(false)
end

-- How long to keep looking for something to anchor the pointer on after a panel opens.
local ANCHOR_WAIT = 0.6

-- ONE deferred frame is not enough. Panels do not arrive laid out: the Play picker staggers its cards
-- in over many frames, and until a card has landed it is either hidden or zero-sized, so the anchor
-- search finds nothing and Enable is called with nil. A nil anchor is accepted but does not reliably
-- raise the pointer -- which is exactly the "first open is dead, second open works" bug: the second
-- open finds the panel already laid out.
--
-- So poll for a REAL anchor instead of enabling into nothing, and give up into a bare enable only after
-- the entrance has had its time (a pointer with no anchor still beats no pointer at all).
local function claimAfterEntrance(id: string)
	task.spawn(function()
		local deadline = os.clock() + ANCHOR_WAIT
		while os.clock() < deadline do
			if not MenuManager.isOpen(id) then
				return -- closed again while we waited; enabling now would strand a pointer
			end
			local b = menuButton(id)
			if b and b.Parent and onScreen(b) then
				setCursor(true, b)
				return
			end
			task.wait()
		end
		if MenuManager.isOpen(id) then
			setCursor(true)
		end
	end)
end

function GamepadNavController:Init()
	-- We choose the selection ourselves off MenuManager; Roblox's auto-select would otherwise grab
	-- whatever appeared last, which in a lobby full of always-on chrome is never the panel just opened.
	GuiService.AutoSelectGuiEnabled = false

	-- TopbarPlus ships its own gamepad grab, and it takes two things we need. Its `highlightKey`
	-- defaults to D-pad UP: pressing it anywhere puts GuiService.SelectedObject on a topbar icon (so the
	-- press never reaches the screen the player is actually looking at — the garage's Customize toggle
	-- was dead for exactly this reason) AND, if the virtual cursor is up, it waits 0.2s and DISABLES it.
	-- That last part is the pointer "sometimes" vanishing a beat after you raise it. We own gamepad
	-- navigation for this game, so the library's shortcut is off; its icons stay reachable with the
	-- cursor and with selection navigation like every other button.
	Icon.highlightKey = false

	MenuManager.observe(function(id: string, open: boolean)
		if not InputMode.isGamepad() then
			return
		end
		if open then
			claimAfterEntrance(id)
		elseif not MenuManager.anyOpen() then
			-- Out of the menus entirely: the pointer goes with them, or it is left floating over a lobby
			-- where the stick is meant to be walking you around.
			setCursor(false)
			clearSelection()
		else
			setCursor(true) -- re-anchor onto the panel underneath
		end
	end)

	-- A player who puts the pad down should not be left with a virtual pointer their mouse can't shake
	-- off; one who picks it up mid-panel should get the cursor without closing and reopening anything.
	InputMode.changed(function()
		if not InputMode.isGamepad() then
			setCursor(false)
			clearSelection()
			return
		end
		if MenuManager.anyOpen() or pointerClaimed then
			setCursor(true)
		end
	end)

	-- The trip back from the invite panel to the mode picker. Deliberately NOT inside the gamepad-gated
	-- observer above: a player who swaps device while the invite panel is up still has to be handed back.
	--
	-- Every guard here is load-bearing. Re-opening a MODAL panel is not a harmless retry: it raises the
	-- world blur and drops the lobby chrome, so firing it once at the wrong moment reads as "the UI is
	-- gone". The claim is abandoned the instant the flow moves on for ANY other reason -- queueing into
	-- a match, another panel taking over, leaving the lobby -- and only ever redeemed straight back into
	-- a plain idle lobby.
	MenuManager.observe(function(id: string, open: boolean)
		if returnTo == nil then
			return
		end
		if open then
			-- Something else opened while the invite panel was up: that IS the player moving on, so the
			-- trip back is no longer wanted.
			if id ~= INVITE_MENU then
				returnTo = nil
			end
			return
		end
		if id ~= INVITE_MENU then
			return
		end
		local back = returnTo
		returnTo = nil
		-- Deferred: this fires from inside the close, and reopening a grouped peer has to happen after
		-- MenuManager has finished unwinding this one.
		task.defer(function()
			-- Zone.Lobby exactly, NOT isLobby() -- that one is true in the Queue and the Garage too, and
			-- popping the mode picker back up over a match you have already queued for is precisely the
			-- case this must never hit.
			if back
				and PlayerState.get() == PlayerState.Zone.Lobby
				and not MenuManager.anyOpen()
			then
				MenuManager.open(back)
			end
		end)
	end)

	-- Leaving the lobby at all abandons the trip back, even if the invite panel never closed cleanly.
	PlayerState.Changed:Connect(function()
		if PlayerState.get() ~= PlayerState.Zone.Lobby then
			returnTo = nil
		end
	end)

	-- A pointer floating over a race is junk you cannot dismiss while steering, so driving takes it away
	-- — unless a picker has claimed it (Selection happens inside the match zone).
	PlayerState.Changed:Connect(function()
		if PlayerState.isKarting() and not pointerClaimed then
			setCursor(false)
		end
	end)

	-- The engine dismisses the cursor on its own in places (a CoreGui menu, a context switch). Watching
	-- the property rather than trusting our own toggle is what keeps `select` from staying suppressed
	-- against a cursor that is no longer there.
	GamepadService:GetPropertyChangedSignal("GamepadCursorEnabled"):Connect(function()
		if not cursorOn() then
			local top = MenuManager.topOpen()
			if top and InputMode.isGamepad() then
				select(top)
			end
		end
	end)

	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		-- NOT gated on gameProcessed: the cursor toggle has to work while the pointer is sitting over a
		-- button (which is most of the time it is on), and that press reads as processed.
		if input.KeyCode == CURSOR_KEY then
			-- Off the EVENT, not the remembered device (see InputMode.isGamepadEvent): reaching for the pad
			-- to point at a panel you opened with the mouse IS the first press, and gating it on a mode that
			-- had not flipped yet is what made the cursor toggle "do nothing" until you pressed twice.
			if InputMode.isGamepadEvent(input) and (pointerClaimed or not PlayerState.isKarting()) then
				-- One press, one flip. A pad can enumerate TWICE (measured: a DualSense over DS4Windows /
				-- Steam Input arrives as BOTH Gamepad1 and Gamepad2), so this fires once per device and the
				-- plain toggle raised the cursor and dropped it again in the same frame — which reads as the
				-- button doing nothing at all. No human presses it twice inside this window.
				if os.clock() - lastToggleAt >= TOGGLE_DEBOUNCE then
					lastToggleAt = os.clock()
					setCursor(not cursorOn())
				end
			end
			return
		end
		if gameProcessed then
			return
		end
		local id = SHORTCUT_MENUS[input.KeyCode]
		if not id then
			return
		end
		if PlayerState.isKarting() then
			return
		end
		-- Filling out a party is part of picking a team mode (2v2 and up need one), so Triangle reaches the
		-- invite panel from INSIDE the mode picker, not just from the bare lobby.
		if id == INVITE_MENU and MenuManager.isOpen(PLAY_MENU) then
			returnTo = PLAY_MENU
			MenuManager.open(INVITE_MENU)
			return
		end
		-- Otherwise lobby-side and never over an open panel: once one is up the D-pad belongs to that
		-- panel's own navigation and the face buttons to the cursor.
		if MenuManager.anyOpen() then
			return
		end
		MenuManager.toggle(id)
	end)
end

function GamepadNavController:Start() end

return GamepadNavController
