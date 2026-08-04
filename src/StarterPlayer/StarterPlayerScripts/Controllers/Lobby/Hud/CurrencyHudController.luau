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

local pill: Frame?
local amount: TextLabel?
local docked: string? = nil
local homePosition: UDim2? = nil
local homeAnchor: Vector2? = nil

local shown = 0
local rolling: thread?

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
	else
		pill.AnchorPoint = homeAnchor
		pill.Position = homePosition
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
	UI.onChanged(function()
		dock(if UI.contextActive("showcase") then "garage" else "lobby")
	end)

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
