--!strict
--@title: LeakGuard
--[[@description:
	On-join backstop for catalogue giveaways, judged by AdminCommands.leakVerdict: a non-staff
	profile loading with the COMPLETE catalogue it could not have paid for is stripped back to
	starters on the spot and stamped (LeakRepair). One that owns everything but plausibly earned it
	is only reported. Catches profiles the /purgescan sweep missed, and any future leak, the moment
	they next play.

	Strip, not rollback: a rollback overwrite ends the live session (a kick right after joining), and
	this runs while they play. The thorough repair stays with /purgescan and /rollback.
]]

local ServerScriptService = game:GetService("ServerScriptService")

local Import = require(script:FindFirstAncestor("Services").Import)
-- KartService's command module, for the shared strip + verdict; plain module, no lifecycle.
local AdminCommands = require(ServerScriptService.Services.KartService.Admin.AdminCommands)

local LeakGuard = {}

-- Same store /purgescan checkpoints to, its own key: userId -> one review row. UpdateAsync merge,
-- first sighting wins, so a suspect rejoining every day is one entry rather than a growing log.
local SUSPECT_STORE = "PurgeScan_v1"
local SUSPECT_KEY = "suspects"

local function recordSuspect(player: Player)
	local DataService = Import("DataService")
	local row = string.format("%s (%d) volts=%s robux=%s races=%s wins=%s at=%d",
		player.Name, player.UserId,
		tostring(DataService:Get(player, "Coins")), tostring(DataService:Get(player, "RobuxSpent")),
		tostring(DataService:Get(player, "Races")), tostring(DataService:Get(player, "Wins")), os.time())
	task.spawn(function()
		pcall(function()
			game:GetService("DataStoreService"):GetDataStore(SUSPECT_STORE):UpdateAsync(SUSPECT_KEY, function(old)
				local map = if type(old) == "table" then old else {}
				if map[tostring(player.UserId)] then
					return nil -- already on the list; no write
				end
				map[tostring(player.UserId)] = row
				return map
			end)
		end)
	end)
end

local function inspect(player: Player)
	local DataService = Import("DataService")
	if Import("AdminAuth").isAdmin(player) then
		return
	end
	local profile = DataService:GetProfile(player)
	local verdict = if profile then AdminCommands.leakVerdict(profile.Data, player.UserId) else "clean"
	if verdict == "leaked" then
		warn(`[LeakGuard] {player.Name} ({player.UserId}) joined owning the complete unaffordable catalogue — stripping to starters`)
		AdminCommands.stripCatalogue({ DataService = DataService } :: any, player, true)
		DataService:Set(player, "LeakRepair", { at = os.time(), kind = "guard-strip" })
	elseif verdict == "suspect" then
		-- Owns everything but could in theory have paid for it: never auto-stripped — recorded on the
		-- shared review list (/purgescan status prints it) for a human call.
		warn(`[LeakGuard] {player.Name} ({player.UserId}) owns the complete catalogue and might have earned it — flagged for review`)
		recordSuspect(player)
	end
end

function LeakGuard:Init() end

function LeakGuard:Start()
	local DataService = Import("DataService")
	-- Deferred past the load burst: the (admin-gated) starter grants run on the same signal, and the
	-- verdict should read the settled profile.
	DataService.ProfileLoaded:Connect(function(player: Player)
		task.delay(3, function()
			if player.Parent and DataService:GetProfile(player) then
				inspect(player)
			end
		end)
	end)
end

return LeakGuard
