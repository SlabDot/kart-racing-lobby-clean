--!strict
--@title: RaceVolts
--[[@description:
	The Volts paid DURING a race — surviving into sudden death, a bolt swept off the road. One door, so every in-race payout is capped and logged the same way, and so the client's
	fly-to-wallet cue fires once per event instead of on one lump at the finish.

	Track pickups share ONE allowance per racer per race (Rewards.TrackVoltsPerRace). It is spent, not
	clamped per bolt: past it `pickup` pays nothing and returns 0, which VoltDropService reads as "not
	collected" and leaves the bolt on the road for somebody who can still bank it. Counters clear when
	the racer's match starts.

	A lap pays nothing: it is the one thing a racer does whatever happens, so paying for it was pay for
	turning up. The finish bonus and the placement payout cover finishing.

	Landing an ability pays nothing. It was capped per race and still made the reliable earn "hit the
	softest target eight times"; the finale drop is the replacement, and it has to be driven for.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)
local VoltDropConfig = require(ReplicatedStorage.Config.VoltDropConfig)
local Rewards = require(ReplicatedStorage.Config.Rewards)
local Import = require(script:FindFirstAncestor("Services").Import)

local RaceVolts = {}

local trackPaid: { [number]: number } = {}
-- Everything this door has paid a racer since their race began, so the win screen can show what the
-- round was actually worth instead of only the end-of-race payout.
local raceEarned: { [number]: number } = {}
-- Which mode each racer is in, so a payout lands at that match's rate. Cleared at the start of every
-- race alongside the track allowance.
local modeOf: { [number]: string } = {}

local function rates(userId: number): { [string]: number }
	return Rewards.forMode(modeOf[userId])
end

local function award(player: Player, amount: number, transaction: string): boolean
	if amount <= 0 then
		return false
	end
	local DataService = Import("DataService")
	if not DataService:GetProfile(player) then
		return false
	end
	DataService:Increment(player, "Coins", amount)
	raceEarned[player.UserId] = (raceEarned[player.UserId] or 0) + amount
	Import("Analytics").earnedVolts(player, amount, transaction)
	return true
end

local function publishLeft(userId: number)
	local player = Players:GetPlayerByUserId(userId)
	if player then
		player:SetAttribute(VoltDropConfig.LeftAttr, RaceVolts.left(userId))
	end
end

-- Volts this racer can still bank off the road this race. The client hides what it reads here, and
-- the finale stops laying bolts for a racer with none left.
function RaceVolts.left(userId: number): number
	return math.max((Rewards.TrackVoltsPerRace or 0) - (trackPaid[userId] or 0), 0)
end

-- Called once per racer as their race starts: the track allowance is per race, not per session, and
-- the mode decides every rate below.
function RaceVolts.beginRace(userId: number, modeId: string?)
	trackPaid[userId] = 0
	raceEarned[userId] = 0
	modeOf[userId] = modeId or ""
	publishLeft(userId)
end

-- Volts paid to this racer DURING the race so far: overtime and bolts swept off the road.
function RaceVolts.earned(userId: number): number
	return raceEarned[userId] or 0
end

function RaceVolts.overtime(player: Player)
	award(player, math.floor(rates(player.UserId).overtime or 0), AnalyticsConfig.Transaction.OvertimeReward)
end

-- A bolt swept up on a match layer, trimmed to what is left of this race's allowance. Returns what
-- was actually paid; 0 means the pickup was not taken.
function RaceVolts.pickup(player: Player, amount: number): number
	local give = math.min(math.floor(amount), RaceVolts.left(player.UserId))
	if not award(player, give, AnalyticsConfig.Transaction.VoltPickup) then
		return 0
	end
	trackPaid[player.UserId] = (trackPaid[player.UserId] or 0) + give
	publishLeft(player.UserId)
	return give
end

function RaceVolts:Init() end

function RaceVolts:Start()
	Players.PlayerRemoving:Connect(function(player)
		trackPaid[player.UserId] = nil
		raceEarned[player.UserId] = nil
		modeOf[player.UserId] = nil
	end)
end

return RaceVolts
