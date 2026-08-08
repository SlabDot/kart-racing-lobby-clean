--@title: CurrencyHudController
--[[@description: Binds the authored lobby Volts pill (LobbyUI.CurrencyHUD.VoltPill) to the player's
	Coins balance: the amount rolls to each new value and the pill punches when it goes up. The pill's
	+ opens the shop on the Volts packs shelf. UI.luau owns whether the pill is on screen (chrome);
	this fills it and wires it. The LOBBY layout is the authored one and is never written to; the pill
	is the only wallet in the game, so it slides right over the garage and back. ]]

local RunService = game:GetService("RunService")

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers:WaitForChild("DataController"))
local Import = require(Controllers:WaitForChild("Shared"):WaitForChild("Import"))
local UI = Import("UI")
local UIAnim = Import("UIAnim")
local VoltFly = Import("VoltFly")

local CurrencyHudController = {}

local ROLL_TIME = 0.35
local PACKS_TAB = "Volts"

-- PARKING. NEVER write a pixel Offset into this pill — the authored layout is pure Scale and an
-- offset breaks it on every aspect ratio it wasn't measured on (docs/responsive-ui.md). The LOBBY
-- home is the authored one, captured at Init and restored verbatim; the garage is the only dock that
-- moves it, and only along X — the height stays whatever Studio says.
-- 0.90 rather than the edge: the corner past it is the garage's own X (authored at 0.95–0.99), so the
-- pill lands in the slot the design already reserved for a wallet.
local GARAGE_RIGHT = 0.90

-- RACE. The authored home is top-right, which is exactly where MiniLeaderboard is anchored (1, 0) for
-- the whole race — so the wallet moves to the free top-left corner instead of sitting under the
-- standings. Scale only, and the authored height is kept, like every other dock here.
local RACE_LEFT = 0.008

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

local shown = 0
local rolling: thread?
local transient = false
local revealed = false
local revealToken = 0
local homeOrder: number? = nil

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
		pill.AnchorPoint = Vector2.new(0, homeAnchor.Y)
		pill.Position = UDim2.fromScale(RACE_LEFT, homePosition.Y.Scale)
	else
		pill.AnchorPoint = homeAnchor
		pill.Position = homePosition
	end
end

local function screenOf(): ScreenGui?
	local node = hud and hud:FindFirstAncestorWhichIsA("ScreenGui")
	return node
end

-- Above the race HUD while the cue plays, back where it was authored the moment it is done.
local function raise(on: boolean)
	local screen = screenOf()
	if not screen then
		return
	end
	if on then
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

local function wanted(): boolean
	return not transient or revealed
end

local function applyVisibility(animate: boolean?)
	local frame = hud
	if not frame then
		return
	end
	local show = wanted()
	raise(transient and revealed)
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

-- Volts just landed: in a race the wallet comes up for them and goes away again. Restarted by every
-- gain, so a burst of pickups holds it open rather than flickering it once per bolt.
local function reveal()
	if not transient then
		return
	end
	if not revealed then
		revealed = true
		applyVisibility(true)
	end
	revealToken += 1
	local token = revealToken
	task.delay(TRANSIENT_HOLD, function()
		if token ~= revealToken or not transient then
			return
		end
		revealed = false
		applyVisibility(true)
	end)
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

local function withCommas(n: number): string
	local text = tostring(n)
	local grouped, count = text, 0
	repeat
		grouped, count = string.gsub(grouped, "^(-?%d+)(%d%d%d)", "%1,%2")
	until count == 0
	return grouped
end

local function coins(): number
	return tonumber(DataController:Get("Coins")) or 0
end

-- Rolls rather than snaps, so a payout reads as one. Anything already rolling is dropped: two live
-- rolls would fight over the same label and land on whichever finished last, not on the balance.
-- `punchPill` is for the callers that are the ONLY feedback: when the fly-to-wallet cue plays, VoltFly
-- owns the pill's reaction (a swell held through the flight, then a hard kick per landing) and a punch
-- from here lands a frame later and flattens it back to 1.08.
local function paint(animate: boolean?, punchPill: boolean?)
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
	rolling = task.spawn(function()
		local started = os.clock()
		while true do
			local alpha = math.min((os.clock() - started) / ROLL_TIME, 1)
			label.Text = withCommas(math.floor(from + (target - from) * alpha + 0.5))
			if alpha >= 1 then
				break
			end
			RunService.RenderStepped:Wait()
		end
		rolling = nil
	end)
end

function CurrencyHudController:Init()
	hud = UI.wait("CurrencyHUD", 10) :: Frame?
	pill = hud and hud:FindFirstChild("VoltPill") :: Frame?
	if not pill then
		warn("[CurrencyHud] CurrencyHUD.VoltPill missing — the Volts balance is NOT bound")
		return
	end

	homePosition, homeAnchor = pill.Position, pill.AnchorPoint

	local label = pill:FindFirstChild("Amount")
	amount = if label and label:IsA("TextLabel") then label else nil
	if not amount then
		warn("[CurrencyHud] VoltPill.Amount missing — the Volts balance is NOT bound")
	end

	-- The authored + is an ImageLabel with the click target parented inside it.
	local plus = pill:FindFirstChild("Plus") :: GuiObject?
	local plusButton = (plus and plus:FindFirstChildWhichIsA("GuiButton")) :: GuiButton?
	if plus and plusButton then
		UIAnim.bindButton(plusButton, { target = plus })
		plusButton.Activated:Connect(function()
			-- Lazy: the shop requires the garage's read helpers, which pull half the lobby in at Init.
			Import("ShopController").openTab(PACKS_TAB)
		end)
	end

	paint(false)
end

function CurrencyHudController:Start()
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
			dock("garage")
		elseif racing then
			dock("race")
		else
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
		DataController:OnChange("Coins", function()
			local gained = coins() - shown
			if gained > 0 then
				-- Before the burst, so the wallet is on screen (and measurable) by the time the bolts are
				-- looking for somewhere to land.
				reveal()
			end
			if gained > 0 and VoltFly.burst(gained, function()
				paint(true, false)
			end) then
				return
			end
			paint(true, true)
		end)
	end)
end

return CurrencyHudController
