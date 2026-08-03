--@title: CurrencyHudController
--[[@description: Binds the authored lobby Volts pill (LobbyUI.CurrencyHUD.VoltPill) to the player's
	Coins balance: the amount rolls to each new value and the pill punches when it goes up. The pill's
	+ opens the shop on the Volts packs shelf. UI.luau owns whether the pill is on screen (chrome);
	this fills it, wires it, and PARKS it — the pill is the only wallet in the game now, so it follows
	the screen it is on: top-centre in the lobby, top-right over the garage. ]]

local GuiService = game:GetService("GuiService")
local RunService = game:GetService("RunService")

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers:WaitForChild("DataController"))
local Import = require(Controllers:WaitForChild("Shared"):WaitForChild("Import"))
local UI = Import("UI")
local UIAnim = Import("UIAnim")

local CurrencyHudController = {}

local ROLL_TIME = 0.35
local PACKS_TAB = "Volts"

-- PARKING. The authored pill sits hard in the top-right corner, which is where the Roblox topbar puts
-- the settings gear — LobbyUI ignores the GUI inset, so the pill's y=0 is the real top of the display
-- and the two were drawn on top of each other. Everything here hangs BELOW the inset instead.
local TOP_GAP = 10 -- px under the topbar
-- The garage dock stops at 0.90 of the width rather than at the edge: the corner past it is the
-- garage's own X (authored at 0.95–0.99), and 0.90 is exactly where the retired CurrencyDisplay ended
-- — so the pill lands in the slot the design already reserved for a wallet. Scale, not pixels, because
-- the X it has to clear is scale-positioned too.
local GARAGE_RIGHT = 0.90

local pill: Frame?
local amount: TextLabel?
local docked: string? = nil
local dockedTop: number? = nil

local shown = 0
local rolling: thread?

-- The inset is only ours to add when the screen opted out of it; a screen that honours it already
-- starts below the topbar and adding it again would double the gap.
local function topOffset(): number
	local screen = pill and pill:FindFirstAncestorWhichIsA("ScreenGui")
	local ignores = screen ~= nil and screen.IgnoreGuiInset
	return (if ignores then GuiService:GetGuiInset().Y else 0) + TOP_GAP
end

-- Two homes, one rule: clear of the topbar. The lobby gives it the CENTRE (nothing else is up there and
-- the corner is the gear's); the garage takes the right, where the middle of the screen is the showroom
-- and the left is the info card.
-- The inset is re-read every call, not captured: it can still be 0 at Init (the topbar is not
-- necessarily up yet), and a stale one would park the pill back over the gear.
local function dock(where: string)
	if not pill then
		return
	end
	local top = topOffset()
	if docked == where and dockedTop == top then
		return
	end
	docked, dockedTop = where, top
	if where == "garage" then
		pill.AnchorPoint = Vector2.new(1, 0)
		pill.Position = UDim2.new(GARAGE_RIGHT, 0, 0, top)
	else
		pill.AnchorPoint = Vector2.new(0.5, 0)
		pill.Position = UDim2.new(0.5, 0, 0, top)
	end
end

-- "You can't afford that": the balance is what's wrong, so the balance is what reacts. Public because
-- the pill is the only wallet on screen — the garage used to flash a currency widget of its own.
local DENY_TINT = Color3.fromRGB(255, 96, 96)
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
local function paint(animate: boolean?)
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
	if target > from and pill then
		UIAnim.punch(pill, 1.08)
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
	local hud = UI.wait("CurrencyHUD", 10)
	pill = hud and hud:FindFirstChild("VoltPill") :: Frame?
	if not pill then
		warn("[CurrencyHud] CurrencyHUD.VoltPill missing — the Volts balance is NOT bound")
		return
	end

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

	dock("lobby")
	paint(false)
end

function CurrencyHudController:Start()
	-- Re-docked off the CONTEXT rather than the garage's own open/close: UI.onChanged fires on every
	-- context flip, and `showcase` is exactly "the garage is up" however it was opened (lobby or
	-- training). Cheap — dock() returns immediately unless the home actually changed.
	local function redock()
		dock(if UI.contextActive("showcase") then "garage" else "lobby")
	end
	UI.onChanged(redock)
	-- Once more after boot: Init can run before the topbar exists, when GetGuiInset still answers 0.
	task.delay(2, redock)

	if not amount then
		return
	end
	DataController:OnReady(function()
		paint(false)
		DataController:OnChange("Coins", function()
			paint(true)
		end)
	end)
end

return CurrencyHudController
