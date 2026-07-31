--@title: CurrencyHudController
--[[@description: Binds the authored lobby Volts pill (LobbyUI.CurrencyHUD.VoltPill) to the player's
	Coins balance: the amount rolls to each new value and the pill punches when it goes up. The pill's
	+ opens the shop on the Volts packs shelf. UI.luau owns whether the pill is on screen (chrome);
	this only fills and wires it. ]]

local RunService = game:GetService("RunService")

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers:WaitForChild("DataController"))
local Import = require(Controllers:WaitForChild("Shared"):WaitForChild("Import"))
local UI = Import("UI")
local UIAnim = Import("UIAnim")

local CurrencyHudController = {}

local ROLL_TIME = 0.35
local PACKS_TAB = "Volts"

local pill: Frame?
local amount: TextLabel?

local shown = 0
local rolling: thread?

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

	local plus = pill:FindFirstChild("Plus")
	if plus and plus:IsA("GuiButton") then
		UIAnim.bindButton(plus)
		plus.Activated:Connect(function()
			-- Lazy: the shop requires the garage's read helpers, which pull half the lobby in at Init.
			Import("ShopController").openTab(PACKS_TAB)
		end)
	end

	paint(false)
end

function CurrencyHudController:Start()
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
