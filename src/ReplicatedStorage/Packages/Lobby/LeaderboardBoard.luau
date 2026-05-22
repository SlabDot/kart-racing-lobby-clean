--!nonstrict
-- Lobby/LeaderboardBoard: persisted top-N leaderboard with periodic refresh.
-- Backed by an OrderedDataStore. World-board rendering is the caller's job:
-- subscribe to LeaderboardBoard.entries[name] and update SurfaceGui rows.
--
-- LeaderboardBoard.create("CashAllTime", {
--   storeName    = "lb_cash",
--   topN         = 50,
--   refreshSecs  = 60,
--   maxOnly      = true,            -- only overwrite if value > existing (recommended)
-- })
-- LeaderboardBoard.report(player, "CashAllTime", 12345)
-- LeaderboardBoard.destroy("CashAllTime")
-- LeaderboardBoard.Updated:Connect(function(name, entries)
--   for i, e in ipairs(entries) do ... e.userId, e.value ... end
-- end)

local DataStoreService  = game:GetService("DataStoreService")
local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Packages = ReplicatedStorage:WaitForChild("Packages")
local Signal   = require(Packages.Signal)

local LeaderboardBoard = {}
LeaderboardBoard.Updated = Signal.new()
LeaderboardBoard.entries = {}

local boards = {}    -- [name] = { store, topN, refreshSecs }

function LeaderboardBoard.create(name: string, opts)
	boards[name] = {
		store       = DataStoreService:GetOrderedDataStore(opts.storeName),
		topN        = opts.topN or 50,
		refreshSecs = opts.refreshSecs or 60,
		maxOnly     = opts.maxOnly ~= false,  -- default true
		alive       = true,
	}
	task.spawn(function()
		while boards[name] and boards[name].alive do
			LeaderboardBoard.refresh(name)
			task.wait(boards[name].refreshSecs)
		end
	end)
end

function LeaderboardBoard.report(player: Player, name: string, value: number)
	local b = boards[name]; if not b then return end
	local key = tostring(player.UserId)
	if b.maxOnly then
		-- UpdateAsync keeps the higher value; safe against out-of-order writes.
		pcall(function()
			b.store:UpdateAsync(key, function(prev)
				if prev and prev >= value then return nil end
				return value
			end)
		end)
	else
		pcall(function() b.store:SetAsync(key, value) end)
	end
end

function LeaderboardBoard.destroy(name: string)
	local b = boards[name]; if not b then return end
	b.alive = false
	boards[name] = nil
end

function LeaderboardBoard.refresh(name: string)
	local b = boards[name]; if not b then return end
	local ok, page = pcall(function()
		local pages = b.store:GetSortedAsync(false, b.topN)
		return pages:GetCurrentPage()
	end)
	if not ok then warn("[Leaderboard] refresh " .. name .. " failed"); return end
	local entries = {}
	for i, e in ipairs(page) do
		table.insert(entries, { rank = i, userId = tonumber(e.key), value = e.value })
	end
	LeaderboardBoard.entries[name] = entries
	LeaderboardBoard.Updated:Fire(name, entries)
end

return LeaderboardBoard
