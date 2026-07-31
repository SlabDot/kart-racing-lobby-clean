--@title: PlaytimeService
--[[@description: Credits each player's lifetime Playtime (seconds connected) into their profile, so
	the "Time Played" leaderboard and any profile readout just read the field. ]]

local Players = game:GetService("Players")

local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")

local PlaytimeService = {}

-- Credit in chunks rather than once at the end: the leaderboard pushes a player's stat to the
-- OrderedDataStore while they are still connected, so an uncredited session would rank them on
-- yesterday's total for the whole session.
local TICK = 30

-- Player -> os.clock() of the last credited instant. Seconds accrue here between credits.
local since: { [Player]: number } = {}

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
