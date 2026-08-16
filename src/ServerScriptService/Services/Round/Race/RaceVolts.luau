--!strict
--@title: RaceVolts
--[[@description:
	The Volts paid DURING a race — a lap banked, surviving into sudden death, an ability landing on
	somebody. One door, so every in-race payout is capped and logged the same way, and so the client's
	fly-to-wallet cue fires once per event instead of on one lump at the finish.

	Ability hits ride ActionFeed.onHit (the same per-victim signal the stat sheet uses), which only
	names real players — so nothing is paid for farming a training dummy or a bot. Both ends must also
	be on the SAME match layer as each other, which is what keeps training and the lobby unpaid. They
	are capped per race; counters clear when the racer's match starts.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)
local Rewards = require(ReplicatedStorage.Config.Rewards)
local ActionFeed = require(ReplicatedStorage.Scripts.ActionFeed)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local Karts = require(ReplicatedStorage.Scripts.Abilities.Util.Karts)
local Import = require(script:FindFirstAncestor("Services").Import)

local RaceVolts = {}

local hitsPaid: { [number]: number } = {}
-- Which mode each racer is in, so a hit reported through ActionFeed (which knows only two user ids)
-- is paid at that match's rate. Cleared with the hit counter at the start of every race.
local modeOf: { [number]: string } = {}

-- The match layer this racer is on RIGHT NOW, or nil if they are not in one. Training and the lobby
-- are layers too, and `modeOf` outlives the race that set it, so neither is enough on its own to say
-- a hit happened in a match.
local function matchLayerOf(userId: number): string?
	local layer = Karts.layer(Karts.findByOwner(userId))
	return if MatchLayer.isMatch(layer) then layer else nil
end

local function rates(userId: number): { [string]: number }
	return Rewards.forMode(modeOf[userId])
end

local function award(player: Player, amount: number, transaction: string)
	if amount <= 0 then
		return
	end
	local DataService = Import("DataService")
	if not DataService:GetProfile(player) then
		return
	end
	DataService:Increment(player, "Coins", amount)
	Import("Analytics").earnedVolts(player, amount, transaction)
end

-- Called once per racer as their race starts: the hit cap is per race, not per session, and the mode
-- decides every rate below.
function RaceVolts.beginRace(userId: number, modeId: string?)
	hitsPaid[userId] = 0
	modeOf[userId] = modeId or ""
end

function RaceVolts.lap(player: Player, laps: number)
	local rate = rates(player.UserId).perLap or 0
	award(player, math.floor(rate * math.max(laps, 0)), AnalyticsConfig.Transaction.LapReward)
end

function RaceVolts.overtime(player: Player)
	award(player, math.floor(rates(player.UserId).overtime or 0), AnalyticsConfig.Transaction.OvertimeReward)
end

function RaceVolts:Init() end

function RaceVolts:Start()
	ActionFeed.onHit(function(casterId: number, victimId: number)
		local caster = Players:GetPlayerByUserId(casterId)
		if not caster or Players:GetPlayerByUserId(victimId) == nil then
			return
		end
		local layer = matchLayerOf(casterId)
		if not layer or matchLayerOf(victimId) ~= layer then
			return
		end
		local paid = hitsPaid[casterId] or 0
		if paid >= (Rewards.AbilityHitsPaidPerRace or 0) then
			return
		end
		hitsPaid[casterId] = paid + 1
		award(caster, math.floor(rates(casterId).abilityHit or 0), AnalyticsConfig.Transaction.AbilityHitReward)
	end)

	Players.PlayerRemoving:Connect(function(player)
		hitsPaid[player.UserId] = nil
		modeOf[player.UserId] = nil
	end)
end

return RaceVolts
