--!strict
--@title: LeavePenalty
--[[@description:
	What walking out of a live match costs. In ranked it is trophies (RankService.settleLeave); in a
	casual race it is the win streak the quitter was carrying — the same thing losing would have cost,
	since losing is what the race was about to be. Only the quitter pays: a match called off before the
	lights never reaches payout, so nobody who stayed settles anything either way.

	The profile is usually already closed by the time we hear about the departure — DataService ends
	the session on the same PlayerRemoving — so the charge is queued on the profile and applied on
	their next session instead.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local RankConfig = require(ReplicatedStorage.Config.RankConfig)
local Import = require(script:FindFirstAncestor("Services").Import)

local LeavePenalty = {}

local MESSAGE_KIND = "MatchForfeit"

-- A server going down is not a forfeit. BindToClose fires before the players it is about to drop, so
-- a shutdown mid-race charges nobody.
local closing = false

local function charge(player: Player, modeId: string?)
	local DataService = Import("DataService")
	DataService:Increment(player, "Forfeits", 1)
	if RankConfig.isRanked(modeId) then
		Import("RankService").settleLeave(player, modeId)
		return
	end
	-- The offer holds the BIGGEST streak lost, not the newest — same rule Match.payout writes it by.
	local wiped = tonumber(DataService:Get(player, "WinStreak")) or 0
	local parked = tonumber(DataService:Get(player, "LostStreak")) or 0
	DataService:Set(player, "LostStreak", math.max(parked, wiped))
	DataService:Set(player, "WinStreak", 0)
end

-- `player` is on their way out: their Player object is still valid, their profile may not be.
function LeavePenalty.forfeit(player: Player, modeId: string?)
	if closing then
		return
	end
	local DataService = Import("DataService")
	local profile = DataService:GetProfile(player)
	if profile and profile:IsActive() then
		charge(player, modeId)
		return
	end
	local userId, name = player.UserId, player.Name
	task.spawn(function()
		if not DataService:SendMessage(userId, { kind = MESSAGE_KIND, modeId = modeId }) then
			warn(string.format("[LeavePenalty] %s (%d) forfeited %s and the charge could not be queued",
				name, userId, tostring(modeId)))
		end
	end)
end

function LeavePenalty:Init()
	Import("DataService"):OnMessage(MESSAGE_KIND, function(player, message)
		charge(player, if type(message) == "table" and type(message.modeId) == "string" then message.modeId else nil)
	end)
	game:BindToClose(function()
		closing = true
	end)
end

function LeavePenalty:Start() end

return LeavePenalty
