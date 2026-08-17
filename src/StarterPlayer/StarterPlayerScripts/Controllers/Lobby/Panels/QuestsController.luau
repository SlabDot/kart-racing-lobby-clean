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
local Notice = require(Controllers:WaitForChild("Shared"):WaitForChild("Notice"))

local QuestsController = {}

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
