--@title: QuestsController
--[[@description: Quest-completion toast. The daily-task viewer lives in the authored lobby UI
	(LobbyUIController drives SharedUI.TasksFrame); this controller only announces a finished quest
	when QuestService fires QuestCompleted. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local Format = require(ReplicatedStorage.Scripts.Format)
local CatalogKinds = require(ReplicatedStorage.Config.CatalogKinds)
local NoticeConfig = require(ReplicatedStorage.Config.NoticeConfig)
local ItemConfig = require(ReplicatedStorage.Config.ItemConfig)
local IconConfig = require(ReplicatedStorage.Config.IconConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local Shared = Controllers:WaitForChild("Shared")
local Notice = require(Shared:WaitForChild("Notice"))
local UIAnim = require(Shared:WaitForChild("UIAnim"))

local QuestsController = {}

-- The authored card in StarterGui.Shared.Notice.Toasts: the quest's own row, drawn part-filled, with a
-- COMPLETED cover stacked on top of it. Both states ship in the one frame (docs: two-state authored
-- art) and this only decides which is up.
local CARD = "QuestDone" -- the authored Notice.ToastTemplates card, not the remote of the same idea

-- The card lands, THEN the bar runs: a fill that starts on the same frame as the fade reads as the
-- card's own entrance rather than as progress being earned.
local SETTLE = 0.2
local BAR = TweenInfo.new(0.5, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
local STAMP = 1.2 -- the COMPLETED text drops in over-size and springs back
local HOLD = 2.2

-- A step pays ONE thing (QuestConfig, "one reward per step"), but the line is still built from all
-- three fields: an item step reports volts = 0, and a config that ever pays two names both.
local function rewardLine(data): string
	local parts = {}
	local volts = tonumber(data.reward) or 0
	if volts > 0 then
		table.insert(parts, `+{Format.comma(volts)} Volts`)
	end
	if type(data.spray) == "string" then
		table.insert(parts, CatalogKinds.look({ kind = "Paints", id = data.spray }).name)
	end
	local crate = if type(data.crate) == "string" then ItemConfig.get(data.crate) else nil
	if crate then
		local qty = math.max(1, tonumber(data.crateQty) or 1)
		table.insert(parts, if qty > 1 then `×{qty} {crate.name}` else crate.name)
	end
	-- A rental names the ability it ROLLED plus its clock: the step promised a tier, and the answer to
	-- "which one did I get" is the whole reward.
	if type(data.rental) == "string" then
		local minutes = tonumber(data.rentalMinutes) or 0
		local name = CatalogKinds.look({ kind = "Abilities", id = data.rental }).name
		table.insert(parts, if minutes > 0 then `{name} ({minutes} MIN)` else name)
	end
	return table.concat(parts, " · ")
end

-- The chip beside the bar: one mark and one number, in the order a step actually pays. The wheel and
-- the spray are the rarer half, so they win the slot when a step carries one.
local function rewardChip(data): (string?, string)
	if type(data.crate) == "string" then
		local qty = math.max(1, tonumber(data.crateQty) or 1)
		return IconConfig.CRATE, if qty > 1 then `×{qty}` else ""
	end
	if type(data.spray) == "string" then
		return IconConfig.KART, ""
	end
	if type(data.rental) == "string" then
		return IconConfig.ABILITY, ""
	end
	local volts = tonumber(data.reward) or 0
	if volts > 0 then
		return IconConfig.VOLTS, `+{Format.comma(volts)}`
	end
	return nil, ""
end

local function fill(bar: Instance?, alpha: number, done: (() -> ())?)
	local node = bar
	if not (node and node:IsA("GuiObject")) then
		if done then
			done()
		end
		return
	end
	local size = UDim2.new(alpha, 0, node.Size.Y.Scale, node.Size.Y.Offset)
	-- Not UIAnim.fillBar: a spring has no moment it is finished, and the COMPLETED stamp has to land ON
	-- the bar reaching the end. Left-anchored (measured off the art), so only the width is progress.
	UIAnim.tween(node, BAR, { Size = size }, done)
end

-- Draw the card and run it: bar to the end, stamp, hold, gone. Returns false when the art is missing,
-- so the caller can fall back to the plain line.
local function showCard(data, title: string): boolean
	local card, dismiss = Notice.card(CARD)
	if not card then
		return false
	end

	local target = math.max(1, tonumber(data.target) or 1)
	local before = math.clamp(tonumber(data.before) or 0, 0, target)

	local label = card:FindFirstChild("Title")
	if label and label:IsA("TextLabel") then
		label.Text = title
	end
	local counter = card:FindFirstChild("Progress")
	if counter and counter:IsA("TextLabel") then
		counter.Text = `{Format.comma(before)}/{Format.comma(target)}`
	end

	local rewards = card:FindFirstChild("Rewards")
	local mark, amount = rewardChip(data)
	if rewards and rewards:IsA("GuiObject") then
		local icon = rewards:FindFirstChild("AbilityIcon", true)
		local qty = rewards:FindFirstChild("Chance", true)
		if mark and icon and icon:IsA("ImageLabel") then
			icon.Image = mark
		end
		if qty and qty:IsA("TextLabel") then
			qty.Text = amount
			qty.Visible = amount ~= ""
		end
		rewards.Visible = mark ~= nil
	end

	local stamp = card:FindFirstChild("Completed")
	if stamp and stamp:IsA("GuiObject") then
		stamp.Visible = false
	end

	local bar = card:FindFirstChild("ProgressBar")
	local start = before / target
	for _, name in { "Filler", "FillerGlowHolder" } do
		local node = bar and bar:FindFirstChild(name)
		if node and node:IsA("GuiObject") then
			node.Size = UDim2.new(start, 0, node.Size.Y.Scale, node.Size.Y.Offset)
		end
	end

	task.delay(SETTLE, function()
		if not card.Parent then
			return
		end
		fill(bar and bar:FindFirstChild("FillerGlowHolder"), 1)
		fill(bar and bar:FindFirstChild("Filler"), 1, function()
			if not card.Parent then
				return
			end
			if counter and counter:IsA("TextLabel") then
				counter.Text = `{Format.comma(target)}/{Format.comma(target)}`
			end
			if stamp and stamp:IsA("GuiObject") then
				stamp.Visible = true
				local word = stamp:FindFirstChild("Title")
				if word and word:IsA("GuiObject") then
					UIAnim.punch(word, STAMP)
				end
			end
			task.delay(HOLD, dismiss)
		end)
	end)
	return true
end

function QuestsController:Init() end

function QuestsController:Start()
	Network.onClient("QuestCompleted", function(data)
		if type(data) ~= "table" then
			return
		end
		local title = if type(data.title) == "string" then data.title else "Quest"
		if showCard(data, title) then
			return
		end
		-- A LIFETIME step says so. Both tiers arrive on this one remote, and announcing them in the same
		-- words sent players to the daily block looking for a task that was never there: a ladder row
		-- shows only its NEXT step, so the one that just completed has already been replaced by a bigger
		-- number. "achieved" names the thing that actually happened, against the daily block's "complete".
		-- The reward rides in the same sentence rather than under it: a toast is one message, and the
		-- payout is the half a player reads it for.
		local done = NoticeConfig.fill(
			if data.achievement then NoticeConfig.Say.QuestAchieved else NoticeConfig.Say.QuestDone,
			{ name = title })
		local reward = rewardLine(data)
		local line = if reward ~= ""
			then NoticeConfig.fill(NoticeConfig.Say.QuestWithReward, { done = done, reward = reward })
			else done
		Notice.ok(line, { icon = IconConfig.QUEST })
	end)
end

return QuestsController
