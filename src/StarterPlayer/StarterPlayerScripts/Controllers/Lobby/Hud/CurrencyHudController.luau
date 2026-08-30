--@title: CurrencyHudController
--[[@description: Binds the authored lobby Volts pill (LobbyUI.CurrencyHUD.VoltPill) to the player's
	Coins balance: the amount rolls to each new value and the pill punches when it goes up. The pill's
	+ opens the shop on the Volts packs shelf. UI.luau owns whether the pill is on screen (chrome);
	this fills it and wires it. The LOBBY layout is the authored one and is never written to; the pill
	is the only wallet in the game, so it slides right over the garage and back. ]]

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers:WaitForChild("DataController"))
local Import = require(Controllers:WaitForChild("Shared"):WaitForChild("Import"))
local UI = Import("UI")
local UIAnim = Import("UIAnim")
local VoltFly = Import("VoltFly")
local Money = Import("Money")
local CountUp = Import("CountUp")
local Notice = Import("Notice")
local Network = Import("Scripts/Network")

local CurrencyHudController = {}

local ROLL_TIME = 0.35
-- A PAYOFF rolls at the win screen's pace instead, with its tick and its coin: a reveal has spent
-- several seconds building up to this number, and the balance quietly catching up in a third of a
-- second is not an answer to that. Ordinary gains keep the short roll -- every Volt picked up on a lap
-- would otherwise tick for three quarters of a second.
local PAYOFF_ROLL = CountUp.REWARD_TIME
local PACKS_TAB = "Volts"

-- PARKING. NEVER write a pixel Offset into this pill — the authored layout is pure Scale and an
-- offset breaks it on every aspect ratio it wasn't measured on (docs/responsive-ui.md). The LOBBY
-- home is the authored one, captured at Init and restored verbatim; the garage is the only dock that
-- moves it, and only along X — the height stays whatever Studio says.
-- 0.90 rather than the edge: the corner past it is the garage's own X (authored at 0.95–0.99), so the
-- pill lands in the slot the design already reserved for a wallet.
local GARAGE_RIGHT = 0.90

-- RACE. Under the standings, right-aligned with them. The top-LEFT corner this used to take is where
-- the ability action feed writes, so a payout flashing there covered the line telling you what had just
-- hit you. Below MiniLeaderboard is the free space, but the height cannot be authored: the board draws
-- one row per racer and hides the rest, so its bottom edge moves with the size of the field. So it is
-- MEASURED off the last visible row and written back as pure scale — still no pixel Offset on the pill
-- (docs/responsive-ui.md), just a scale derived from where the board actually ended up.
local RACE_GAP = 0.018 -- of the screen height, between the board's last row and the pill
-- Where it goes when the board cannot be measured: training has no standings at all, and on the first
-- payout of a race it may not have laid out yet. NEVER the authored home -- that is top-CENTRE, the
-- strip the lap/timer block owns, so the wallet used to appear on top of the race readouts.
local RACE_FALLBACK = UDim2.fromScale(0.985, 0.2)

-- TRANSIENT MODE. In the lobby and the garage the pill is a wallet: always up, and its + is a button.
-- In a race or in training it is a NOTIFICATION — down until Volts land, up for the flight and the roll,
-- then gone. A permanent wallet over a race is clutter; the whole point of the cue is that it only
-- appears when it has something to say.
local TRANSIENT_CONTEXTS = { match = true, training = true }
-- Long enough to cover the flight, the stagger and the count-up, plus a beat to actually read it.
local TRANSIENT_HOLD = 2.6
local FADE = 0.22
-- Over the race HUD for those few seconds. LobbyUI is authored below MatchUI, and everything else in
-- the container is already hidden in these contexts, so lifting the whole ScreenGui costs nothing and
-- is put straight back. Notice does the same thing to guarantee a toast is never buried.
local RAISED_ORDER = 140

local hud: Frame?
local pill: Frame?
local amount: TextLabel?
local docked: string? = nil
local homePosition: UDim2? = nil
local homeAnchor: Vector2? = nil

-- /volthud holds the payout window open. A real one is TRANSIENT_HOLD long and only happens when
-- Volts actually land, which is not something you can arrange while watching where the pill lands.
local pinned = false

local shown = 0
local rolling: thread?
local transient = false
local revealed = false
local revealToken = 0
local homeOrder: number? = nil

-- The standings board's right edge and the bottom of its LAST VISIBLE row, in absolute pixels. Nil when
-- the board isn't up — training has no leaderboard, and the pill is transient there too.
-- The rows are what's measured rather than the frame: the frame is a fixed-size box sized for a full
-- field, so in a 2-player race its bottom edge is most of a screen below the last name on it.
local function boardEdges(): (number?, number?)
	local board = UI.get("MiniLeaderboard")
	if not (board and board:IsA("GuiObject") and board.Visible and board.AbsoluteSize.Y > 0) then
		return nil, nil
	end
	local content = board:FindFirstChild("Content")
	local bottom: number? = nil
	if content then
		for _, row in content:GetChildren() do
			if row:IsA("GuiObject") and row.Visible then
				local edge = row.AbsolutePosition.Y + row.AbsoluteSize.Y
				if not bottom or edge > bottom then
					bottom = edge
				end
			end
		end
	end
	return board.AbsolutePosition.X + board.AbsoluteSize.X, bottom or (board.AbsolutePosition.Y + board.AbsoluteSize.Y)
end

-- Re-measured on every reveal rather than once on entering the race: racers finish and drop off the
-- board mid-race, so the row the pill hangs under is not the same one it was a lap ago.
local function applyRaceDock(): boolean
	local p = pill
	local parent = p and p.Parent
	if not (p and parent and parent:IsA("GuiObject")) then
		return false
	end
	local box = (parent :: GuiObject)
	if box.AbsoluteSize.X <= 0 or box.AbsoluteSize.Y <= 0 then
		return false
	end
	local right, bottom = boardEdges()
	if not (right and bottom) then
		return false
	end
	p.AnchorPoint = Vector2.new(1, 0)
	p.Position = UDim2.fromScale(
		(right - box.AbsolutePosition.X) / box.AbsoluteSize.X,
		(bottom - box.AbsolutePosition.Y) / box.AbsoluteSize.Y + RACE_GAP)
	return true
end

-- The garage takes the right, where the middle of the screen is the showroom and the left is the info
-- card. Anything else is the authored home, put back exactly as found.
local function dock(where: string)
	if not (pill and homePosition and homeAnchor) or docked == where then
		return
	end
	docked = where
	if where == "garage" then
		pill.AnchorPoint = Vector2.new(1, homeAnchor.Y)
		pill.Position = UDim2.fromScale(GARAGE_RIGHT, homePosition.Y.Scale)
	elseif where == "race" then
		-- The board may not have laid out yet (this fires on the context flip, the HUD sections cascade
		-- in after it); the first reveal re-measures.
		if not applyRaceDock() then
			pill.AnchorPoint = Vector2.new(1, 0)
			pill.Position = RACE_FALLBACK
		end
	else
		pill.AnchorPoint = homeAnchor
		pill.Position = homePosition
	end
end

-- The GARAGE ships its own authored pill (KartsGarage.VoltPill), so the lobby one is no longer dragged
-- across to stand in for it. The balance follows whichever pill is currently on screen instead: one
-- owner for the roll and the punch, two places it can be drawn.
--
-- dock("garage") stays as the fallback for a build whose garage has no pill of its own — deleting it
-- would leave that case with the wallet sitting over the info card.
local lobbyPill: Frame? = nil
local garagePill: Frame? = nil

-- Assigned by Init once `paint` exists; a swap has to REDRAW, or the pill just handed the balance
-- sits on whatever number its art was authored with until the next payout happens to arrive.
local repaint: (() -> ())? = nil
-- Each pill's + is wired once, the first time that pill is bound. Wiring it in Init only ever reached
-- the lobby one, which is why the garage's + did nothing.
local plusWired: { [GuiObject]: boolean } = {}

local function bindPill(target: Frame?)
	if not target or target == pill then
		return
	end
	pill = target
	-- The fly-to-wallet cue aims at whichever pill is up, or the bolts land on the hidden lobby one
	-- while the garage's is the one the balance is rolling on.
	VoltFly.setPill(target)
	local label = target:FindFirstChild("Amount")
	amount = if label and label:IsA("TextLabel") then label else nil
	if not amount then
		warn(`[CurrencyHud] {target:GetFullName()} has no Amount label — the balance will not draw on it`)
	end
	-- Both authored shapes: the lobby pill draws + AS the button, the garage's wraps an ImageLabel
	-- around a transparent TextButton. Asking only for a child button is how the lobby + went dead the
	-- moment its art was redrawn -- and a dead + is invisible from the outside, hence the warning.
	local plus = target:FindFirstChild("Plus") :: GuiObject?
	local plusButton = if plus and plus:IsA("GuiButton")
		then plus :: GuiButton
		else (plus and plus:FindFirstChildWhichIsA("GuiButton")) :: GuiButton?
	if plus and not plusButton then
		warn(`[CurrencyHud] {plus:GetFullName()} is not a button and holds none — the + does nothing`)
	end
	if plus and plusButton and not plusWired[plusButton] then
		plusWired[plusButton] = true
		UIAnim.bindButton(plusButton, { target = plus })
		plusButton.Activated:Connect(function()
			-- Lazy: the shop requires the garage's read helpers, which pull half the lobby in at Init.
			-- OpenTo, not ShopController.openTab: the old panel stands down wherever the fullscreen art
			-- ships, so its tab write went nowhere and the + landed on the shop's default shelf.
			Import("ExclusiveShopController").OpenTo(PACKS_TAB)
		end)
	end
	if repaint then
		repaint()
	end
end

local function screenOf(): ScreenGui?
	local node = hud and hud:FindFirstAncestorWhichIsA("ScreenGui")
	return node
end

-- Above the race HUD while the cue plays, back where it was authored the moment it is done.
-- Also ENABLES the container: an exclusive pass or an unraised context can leave the whole
-- ScreenGui off, and a payout drawn on a frame inside a disabled screen is bolts with no wallet.
-- Enabled is never put back from here -- the next UI policy pass owns it, exactly like Notice.
local function raise(on: boolean)
	local screen = screenOf()
	if not screen then
		return
	end
	if on then
		if not screen.Enabled then
			screen.Enabled = true
		end
		if homeOrder == nil then
			homeOrder = screen.DisplayOrder
		end
		if screen.DisplayOrder < RAISED_ORDER then
			screen.DisplayOrder = RAISED_ORDER
		end
	elseif homeOrder ~= nil then
		screen.DisplayOrder = homeOrder
		homeOrder = nil
	end
end

-- An announcement is across the top of the screen and this pill is docked top-right, under it. Held
-- down for as long as one is up: the message is the thing that has to be read, and it is on screen for
-- seconds, while the wallet is permanent chrome nobody is looking at in that moment.
--
-- A LIVE GAIN still wins it back, which is this file's existing rule (see the reveal path). Being paid
-- is not chrome, and a payout that lands during an announcement would otherwise fly into an invisible
-- wallet -- the exact failure the reveal path was already written to prevent.
local announceHold = false

-- A MenuManager `modal` panel has taken the screen. The pill's own "lobby" policy already blanks it
-- there, but that pass only re-runs on a context flip, so anything written afterwards -- an announcement
-- ending, a payout landing -- stands unopposed until the panel closes. SharedUI sits above every lobby
-- panel in DisplayOrder, so what stands is the wallet over the panel.
local function panelOwnsScreen(): boolean
	return UI.contextActive("modal")
end

local function wanted(): boolean
	if panelOwnsScreen() then
		return false
	end
	if announceHold and not revealed then
		return false
	end
	return not transient or revealed
end

local function applyVisibility(animate: boolean?)
	local frame = hud
	if not frame then
		return
	end
	local show = wanted()
	raise(revealed)
	if not animate then
		frame.Visible = show
		UIAnim.fadeTree(frame, 0, 0)
		return
	end
	if show then
		-- MOTION FIRST, FADE SECOND. popIn bumps `_uiAnimGen`, and fadeTree aborts the moment that
		-- changes — popping after the fade parked this whole tree at alpha 1 and the wallet never
		-- appeared at all. See docs / the same trap in WinStatsController.
		UIAnim.popIn(frame)
		UIAnim.fadeTree(frame, 1, 0)
		UIAnim.fadeTree(frame, 0, FADE)
	else
		UIAnim.fadeTree(frame, 1, FADE, function()
			if not wanted() then
				frame.Visible = false
				UIAnim.fadeTree(frame, 0, 0)
				raise(false)
			end
		end)
	end
end

-- Volts that have already LANDED but that the wallet is deliberately not reacting to yet.
--
-- A crate refund is paid the instant the crate is opened -- a payout must never wait on an animation
-- the player can walk away from -- but the CUE for it belongs at the end of the reveal, when the prize
-- reaches you. So the money is banked silently and the wheel releases the bolts when it is done.
-- Only the amount that is held is affected: anything else earned meanwhile flies as it always did.
local held = 0
-- The arming window (see `expect`): while `os.clock()` is under this, an unexplained gain is banked
-- rather than shown, because a reveal is on its way to claim it. Generation-stamped so a release
-- retires the failsafe that would otherwise pay the same pot out twice.
local armedUntil = 0
local armGen = 0
local ARM_LIFE = 12 -- covers a ten-open's stagger; a request that dies must not freeze the wallet

-- The BOUND pill as the player sees it: its own Visible, every ancestor's, up to an enabled screen.
-- Asked of the pill rather than of `hud`, because the garage draws the balance on a pill of its own --
-- so a gain there read the hidden lobby container, called itself obscured, and raised the lobby wallet
-- over the showroom while the pill the number was rolling on was already on screen.
local function pillOnScreen(): boolean
	local node: Instance? = pill
	while node do
		if node:IsA("ScreenGui") then
			return node.Enabled
		end
		if node:IsA("GuiObject") and not node.Visible then
			return false
		end
		node = node.Parent
	end
	return false
end

-- Volts just landed: in a race the wallet comes up for them and goes away again. Restarted by every
-- gain, so a burst of pickups holds it open rather than flickering it once per bolt.
-- Returns whether the wallet is (or is about to be) on screen, so the caller knows if there is
-- anything for the bolts to fly to.
local function reveal(): boolean
	local up = pillOnScreen()
	if up and not transient then
		return true -- wallet mode with the wallet up: the roll on it IS the cue
	end
	if not up and (UI.exclusiveActive() or panelOwnsScreen()) then
		-- A screen the registry has cleared down to a whitelist owns the display, and it re-hides
		-- anything that lights up under it. Raising the wallet into that is a fight it loses on the
		-- next frame: the win screen's payout used to pop the pill, lose it, and pay out as a +N chip
		-- in the corner. The balance still rolls -- see applyGain -- it just does it quietly.
		-- A modal panel makes the same claim and does NOT re-hide, so the wallet stayed up over it.
		return false
	end
	-- Before it is shown, never after: the pill pops in at the position it is given, and re-seating it a
	-- frame later would slide it across the screen in front of the player.
	if docked == "race" then
		applyRaceDock()
	end
	if not revealed then
		revealed = true
		applyVisibility(true)
	elseif hud and not hud.Visible then
		-- A chrome pass hid the pill UNDER a live reveal window (CurrencyHUD is "lobby" chrome, and
		-- any context flip mid-race re-hides it). `revealed` still said true, so every pickup for the
		-- rest of the window landed on an invisible wallet. A gain must win the pill back.
		applyVisibility(true)
	end
	revealToken += 1
	local token = revealToken
	task.delay(TRANSIENT_HOLD, function()
		if token ~= revealToken or pinned then
			return
		end
		revealed = false
		if transient then
			applyVisibility(true)
		else
			-- A forced wallet-mode reveal (see the not-transient branch above): put the DisplayOrder
			-- back and hand visibility to the policy passes; the wallet itself may stay up.
			raise(false)
		end
	end)
	return true
end

-- "You can't afford that": the balance is what's wrong, so the balance is what reacts. Public because
-- the pill is the only wallet on screen — the garage used to flash a currency widget of its own.
local DENY_TINT = Color3.fromRGB(255, 96, 96)
local GAIN_TINT = Color3.fromRGB(255, 226, 96)
local amountRest: Color3? = nil

function CurrencyHudController.deny()
	if pill then
		UIAnim.punch(pill, 1.12)
	end
	local label = amount
	if label then
		amountRest = amountRest or label.TextColor3
		label.TextColor3 = DENY_TINT
		UIAnim.springTo(label, { TextColor3 = amountRest })
	end
end

local withCommas = Money.comma

local function coins(): number
	return tonumber(DataController:Get("Coins")) or 0
end

-- Rolls rather than snaps, so a payout reads as one. Anything already rolling is dropped: two live
-- rolls would fight over the same label and land on whichever finished last, not on the balance.
-- `punchPill` is for the callers that are the ONLY feedback: when the fly-to-wallet cue plays, VoltFly
-- owns the pill's reaction (a swell held through the flight, then a hard kick per landing) and a punch
-- from here lands a frame later and flattens it back to 1.08.
local function paint(animate: boolean?, punchPill: boolean?, payoff: boolean?)
	local label = amount
	if not label then
		return
	end
	if rolling then
		task.cancel(rolling)
		rolling = nil
	end
	local target = coins()
	local from = shown
	shown = target
	if not animate or from == target or UIAnim.isReduced() then
		label.Text = withCommas(target)
		return
	end
	if target > from then
		if punchPill and pill then
			UIAnim.punch(pill, 1.14)
		end
		-- The number itself goes Volt-gold and cools back, the same shape as deny()'s red — a rising
		-- balance is worth as much of an answer as a refused one.
		amountRest = amountRest or label.TextColor3
		label.TextColor3 = GAIN_TINT
		UIAnim.springTo(label, { TextColor3 = amountRest })
	end
	-- Only a GAIN can be a payoff. A payoff that counted a purchase down would tick and land on a coin
	-- for money leaving the wallet.
	local celebrate = payoff == true and target > from
	rolling = CountUp.run(label, from, target, {
		duration = if celebrate then PAYOFF_ROLL else ROLL_TIME,
		format = withCommas,
		silent = not celebrate,
		onDone = function()
			rolling = nil
			if not celebrate then
				return
			end
			-- The landing, mirroring the flash the win screen puts on its reward row. A number that has
			-- been climbing for three quarters of a second has to ARRIVE at something; the gold above
			-- was tuned to cool over a roll half this long and is long gone by now. Late enough that
			-- VoltFly's own per-bolt kicks are finished, so this is not flattening one of them.
			if pill then
				UIAnim.punch(pill, 1.18)
			end
			label.TextColor3 = GAIN_TINT
			UIAnim.springTo(label, { TextColor3 = amountRest })
		end,
	})
end

-- A gain flies in before it counts: the bolts leave the thing that paid them and the number only
-- starts rolling as the first one lands, so the payout reads as one event instead of two. A loss (a
-- purchase) has nothing to fly and rolls immediately.
-- The delta is measured against what the LABEL currently shows, not against the change listener's
-- `old` argument -- `shown` is the one value guaranteed to be the last thing the player actually saw,
-- whatever the replica hands us and however many changes landed mid-roll.
-- `payoff`: these Volts are the end of something the player watched -- a wheel's prize or the refund
-- for a duplicate. Set by releaseHeld, because being HELD is what makes a payout a payoff: a reveal
-- banked it up front precisely so the wallet would not answer before the reveal did.
local function applyGain(payoff: boolean?)
	local gained = coins() - shown - held
	-- Armed: something the player set in motion is about to explain these Volts, so bank them and let
	-- it pay them out. Without this the gain is spent HERE, on the frame the balance replicated, which
	-- for a crate is before the wheel has even been thrown.
	if gained > 0 and os.clock() < armedUntil then
		held += gained
		return
	end
	if gained > 0 then
		-- Before the burst, so the wallet is on screen (and measurable) by the time the bolts are
		-- looking for somewhere to land. A wallet that cannot be shown gets no flight at all: bolts
		-- aimed at a hidden pill degrade into the +N chip, over the very screen that blanked it.
		if reveal() and VoltFly.burst(gained, function()
			paint(true, false, payoff)
		end) then
			return
		end
	end
	if held > 0 then
		return -- the wallet has not been told about these yet; rolling the number would give them away
	end
	paint(true, true, payoff)
end

-- Bank `amount` silently: it is in the profile already, but the wallet will not fly or count it until
-- `releaseHeld`. For a payout whose cue belongs later than its payment (the wheel's duplicate refund).
function CurrencyHudController.hold(amount: number)
	held += math.max(0, math.floor(amount))
end

-- ARM the wallet for a payout it cannot yet size. hold() alone can never catch a crate: the balance
-- reaches the client BEFORE the remote that explains it -- DataService:Increment replicates inline and
-- the reply is fired after it, on a different remote -- so by the time a reveal has been told what it
-- won, the wallet has already flown the Volts in and set `shown` to the new balance. The release then
-- computes a gain of zero and paints nothing, which is a refund landing with no animation at all.
-- The client does not need to be told, though: it knows it asked to open the crate. So it arms the
-- wallet at the REQUEST, and every gain that lands while armed is banked instead of shown.
function CurrencyHudController.expect(seconds: number?)
	local life = math.max(seconds or ARM_LIFE, 0.1)
	armedUntil = os.clock() + life
	armGen += 1
	local mine = armGen
	-- Nothing ever came to claim it: the request was refused, or the reveal could not play. These are
	-- Volts the player owns and they must never be left sitting invisible behind the counter.
	task.delay(life, function()
		if armGen == mine then
			armedUntil = 0
			CurrencyHudController.releaseHeld()
		end
	end)
end

-- Let the held Volts land. Releases ALL of them, not a matching amount: a caller that never gets to
-- release (a reveal torn down by a zone change) must not be able to strand Volts the player owns
-- behind a counter that only the next hold would clear.
function CurrencyHudController.releaseHeld()
	-- Disarm FIRST, or applyGain below banks the very gain it was called to pay out. Bumping the
	-- generation also retires the pending expect() failsafe, which would otherwise fire later and
	-- release a pot this call has already spent.
	armedUntil = 0
	armGen += 1
	if held <= 0 then
		return
	end
	held = 0
	applyGain(true)
end

function CurrencyHudController:Init()
	hud = UI.wait("CurrencyHUD", 10) :: Frame?
	pill = hud and hud:FindFirstChild("VoltPill") :: Frame?
	if not pill then
		warn("[CurrencyHud] CurrencyHUD.VoltPill missing — the Volts balance is NOT bound")
		return
	end

	homePosition, homeAnchor = pill.Position, pill.AnchorPoint

	-- Handed to bindPill so a swap can redraw; `paint` is a local defined above this function.
	repaint = function()
		paint(false)
	end

	-- The lobby pill is remembered as the one to hand back to, then bound through the SAME path the
	-- garage's goes through — one place wires the Amount label and the + button, so neither pill can
	-- end up with only half of it. (The + used to be wired here and here only, which is exactly why
	-- the garage's did nothing.)
	lobbyPill = pill
	pill = nil -- force bindPill to treat it as a change rather than a no-op
	bindPill(lobbyPill)
end

function CurrencyHudController:Start()
	-- Down while an announcement is up. Notice owns "is a global message on screen" and says so; what
	-- that means for this pill is decided here, so Notice never has to know the lobby chrome exists.
	Notice.onGlobals("CurrencyHud", function(up)
		if announceHold == up then
			return
		end
		announceHold = up
		applyVisibility(true)
	end)

	-- Re-docked off the CONTEXT rather than the garage's own open/close: UI.onChanged fires on every
	-- context flip, and `showcase` is exactly "the garage is up" however it was opened (lobby or
	-- training). Cheap — dock() returns immediately unless the home actually changed, so in a session
	-- that never opens the garage the pill is never written to at all.
	-- The policy blanks CurrencyHUD for match/training, so it starts those contexts DOWN with no flash;
	-- raising it for a payout is this controller's job and nothing re-applies policy mid-race. UI.own is
	-- what stops the exclusive restore pass reading "hidden" as "something hid this, put it back".
	if hud then
		UI.own(hud, wanted)
	end

	-- Garage first: it is reachable FROM training, so both contexts are up at once there and the
	-- showroom is the one the pill has to clear.
	UI.onChanged(function()
		local racing = false
		for context in TRANSIENT_CONTEXTS do
			racing = racing or UI.contextActive(context)
		end
		if UI.contextActive("showcase") then
			-- Resolved on first use, not at Init: the garage's ScreenGui is reparented into CarFrame by
			-- GarageHud.build, which has not run when this controller starts.
			if garagePill == nil or garagePill.Parent == nil then
				local kg = UI.get("KartsGarage")
				local found = kg and kg:FindFirstChild("VoltPill", true)
				garagePill = (if found and found:IsA("Frame") then found else nil) :: Frame?
			end
			if garagePill then
				bindPill(garagePill)
			else
				bindPill(lobbyPill)
				dock("garage")
			end
		elseif racing then
			bindPill(lobbyPill)
			dock("race")
		else
			bindPill(lobbyPill)
			dock("lobby")
		end
		-- The garage is reachable from training, and there the pill is a WALLET again — you are shopping.
		local nowTransient = racing and not UI.contextActive("showcase")
		if nowTransient ~= transient then
			transient = nowTransient
			revealed = false
			revealToken += 1 -- drop any hide still pending from the context we just left
			applyVisibility(false)
		end
	end)

	-- /volthud [amount|off], from AdminCommands. The real reveal, in whatever context the caller is
	-- standing in, held open until they say off -- so where the pill docks and what the bolts fly into
	-- can be looked at rather than caught in a 2.6 second window.
	Network.onClient("VoltHudPreview", function(payload)
		local body = if type(payload) == "table" then payload else {}
		pinned = body.on == true
		if not pinned then
			revealed = false
			revealToken += 1
			applyVisibility(true)
			return
		end
		local up = reveal()
		local amount = if type(body.amount) == "number" then math.floor(body.amount) else 0
		if up and amount > 0 then
			VoltFly.burst(amount) -- no hint: with none fresh the bolts burst from mid-screen
		end
		print(`[VoltHud] pinned | up={up} transient={transient} docked={tostring(docked)} exclusive={UI.exclusiveActive()}`)
	end)

	if not amount then
		return
	end
	DataController:OnReady(function()
		paint(false)
		-- A gain flies in before it counts: the bolts leave the thing that paid them and the number only
		-- starts rolling as the first one lands, so the payout reads as one event instead of two. A loss
		-- (a purchase) has nothing to fly and rolls immediately.
		-- The delta is measured against what the LABEL currently shows, not against the listener's `old`
		-- argument — `shown` is the one value guaranteed to be the last thing the player actually saw,
		-- whatever the replica hands us and however many changes landed mid-roll.
		-- Wrapped, NOT passed straight: OnChange hands the callback the new balance, which would arrive
		-- as `payoff` and make every ordinary gain celebrate itself.
		DataController:OnChange("Coins", function()
			applyGain()
		end)
	end)
end

return CurrencyHudController
