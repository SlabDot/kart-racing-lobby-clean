--@title: PlaytimeService
--[[@description: Credits each player's lifetime Playtime (seconds connected) into their profile, so
	the "Time Played" leaderboard and any profile readout just read the field. Also feeds the
	"playtime" daily quest, in whole minutes. ]]

local Players = game:GetService("Players")

local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local QuestService = Import("QuestService")

local PlaytimeService = {}

-- Credit in chunks rather than once at the end: the leaderboard pushes a player's stat to the
-- OrderedDataStore while they are still connected, so an uncredited session would rank them on
-- yesterday's total for the whole session.
local TICK = 30

-- Player -> os.clock() of the last credited instant. Seconds accrue here between credits.
local since: { [Player]: number } = {}

-- Player -> seconds credited to Playtime but not yet worth a whole quest minute. The quest target is
-- in minutes, and its progress bar is drawn from integers, so partial minutes wait here.
local questSeconds: { [Player]: number } = {}

-- Whole seconds only, with the remainder left on the clock — flooring a fractional credit every
-- tick would quietly lose most of a second each time, which over a long session is minutes.
local function credit(player: Player)
	local mark = since[player]
	if not mark or not DataService:GetProfile(player) then
		return
	end
	local elapsed = math.floor(os.clock() - mark)
	if elapsed <= 0 then
		return
	end
	since[player] = mark + elapsed
	DataService:Increment(player, "Playtime", elapsed)

	local banked = (questSeconds[player] or 0) + elapsed
	local minutes = math.floor(banked / 60)
	questSeconds[player] = banked - minutes * 60
	if minutes > 0 then
		QuestService.AddProgress(player, "playtime", minutes)
	end
end

function PlaytimeService:Init() end

function PlaytimeService:Start()
	-- Hooked to the profile, not to PlayerRemoving: DataService loads at a higher LoaderPriority, so
	-- it connects PlayerRemoving first and ends the session before a listener here could run — the
	-- final credit would be written to a profile that had already saved. OnSave fires immediately
	-- BEFORE every save (autosave and the closing one alike), so the number that persists is exact,
	-- and OnSessionEnd fires after it, which is where the clock is safe to drop.
	DataService.ProfileLoaded:Connect(function(player: Player, profile)
		since[player] = os.clock()
		profile.OnSave:Connect(function()
			credit(player)
		end)
		profile.OnSessionEnd:Connect(function()
			since[player] = nil
			questSeconds[player] = nil
		end)
	end)

	task.spawn(function()
		while true do
			task.wait(TICK)
			for _, player in Players:GetPlayers() do
				credit(player)
			end
		end
	end)
end

return PlaytimeService
