--@title: QuestsController
--[[@description: Quest-completion toast. The daily-task viewer lives in the authored lobby UI
	(LobbyUIController drives SharedUI.TasksFrame); this controller only announces a finished quest
	when QuestService fires QuestCompleted. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local Format = require(ReplicatedStorage.Scripts.Format)
local ItemConfig = require(ReplicatedStorage.Config.ItemConfig)
local IconConfig = require(ReplicatedStorage.Config.IconConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local Notice = require(Controllers:WaitForChild("Shared"):WaitForChild("Notice"))

local QuestsController = {}

-- A ladder step can pay Volts, a spray and a wheel at once, and the item half is the news — a toast
-- that says only "+1,200 Volts" for the step that handed over a gold wheel loses the wheel entirely.
local function rewardLine(data): string
	local parts = {}
	local volts = tonumber(data.reward) or 0
	if volts > 0 then
		table.insert(parts, `+{Format.comma(volts)} Volts`)
	end
	if type(data.spray) == "string" then
		table.insert(parts, `{data.spray} spray`)
	end
	local crate = if type(data.crate) == "string" then ItemConfig.get(data.crate) else nil
	if crate then
		local qty = math.max(1, tonumber(data.crateQty) or 1)
		table.insert(parts, if qty > 1 then `×{qty} {crate.name}` else crate.name)
	end
	return table.concat(parts, " · ")
end

function QuestsController:Init() end

function QuestsController:Start()
	Network.OnClientEvent("QuestCompleted"):Connect(function(data)
		if type(data) ~= "table" then
			return
		end
		local title = if type(data.title) == "string" then data.title else "Quest"
		-- A LIFETIME step says so. Both tiers arrive on this one remote, and announcing them in the same
		-- words sent players to the daily block looking for a task that was never there: a ladder row
		-- shows only its NEXT step, so the one that just completed has already been replaced by a bigger
		-- number. "Milestone" names the thing that actually happened, and the title carries the target.
		if data.achievement then
			Notice.ok(`Milestone: {title}`, rewardLine(data), { icon = IconConfig.QUEST })
		else
			Notice.ok(`{title} complete!`, rewardLine(data), { icon = IconConfig.QUEST })
		end
	end)
end

return QuestsController
