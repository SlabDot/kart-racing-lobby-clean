--!strict
--@title: StreakRecoverService
--[[@description:
	Buys back the biggest win streak a loss has wiped. Match.payout parks it in `LostStreak`, where it
	survives later races; this charges the rung for it (PriceConfig.StreakRecover in Volts,
	PriceConfig.StreakRecoverProducts in Robux, both priced off `StreakRecoverRung` -- every buy-back
	paid for, less one per run of wins earned back since; see PriceConfig.streakRefundsRung, applied in
	Match.payout) and puts it back on `WinStreak`. The offer expires only by being bought or rebuilt.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local Log = require(Shared.Log)
local PriceConfig = require(ReplicatedStorage.Config.PriceConfig)
local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)
local Import = require(script:FindFirstAncestor("Services").Import)

local StreakRecoverService = {}

local REQUEST_RATE = 2

local function reply(player: Player, ok: boolean, reason: string?)
	Network:FireClient("StreakRecoverResult", player, ok, reason or "")
end

local function refuse(player: Player, reason: string, detail: string?)
	Log.printf("[StreakRecover] %s refused: %s%s", player.Name, reason, if detail then ` — {detail}` else "")
	reply(player, false, reason)
end

-- What the offer is worth right now, or nil with the reason it is off. Both buy paths ask this, and
-- the Robux one asks it twice: once to open the prompt and again when the receipt lands.
local function offered(player: Player): (number?, string)
	local DataService = Import("DataService")
	if not DataService:GetProfile(player) then
		return nil, "no-profile"
	end
	local lost = tonumber(DataService:Get(player, "LostStreak")) or 0
	local current = tonumber(DataService:Get(player, "WinStreak")) or 0
	-- <= current, not == 0: a player who already won again holds a live streak worth more than the
	-- dead one, and "recovering" would overwrite it downward.
	if lost <= 0 or lost <= current then
		return nil, "nothing-to-recover"
	end
	return lost, ""
end

local function rungOf(player: Player): number
	return tonumber(Import("DataService"):Get(player, "StreakRecoverRung")) or 0
end

local function award(player: Player, lost: number)
	local DataService = Import("DataService")
	DataService:Increment(player, "StreakRecoverRung", 1)
	DataService:Set(player, "WinStreak", lost)
	DataService:Set(player, "LostStreak", 0)
	reply(player, true)
end

local function recover(player: Player)
	local lost, reason = offered(player)
	if not lost then
		return refuse(player, reason)
	end
	local DataService = Import("DataService")
	local done = rungOf(player)
	local cost = PriceConfig.streakRecoverCost(done)
	local volts = tonumber(DataService:Get(player, "Coins")) or 0
	if volts < cost then
		return refuse(player, "not-enough-volts", `has {volts}, needs {cost}`)
	end
	DataService:Increment(player, "Coins", -cost)
	award(player, lost)
	Import("Analytics").spentVolts(player, cost, AnalyticsConfig.Transaction.ShopPurchase, "streak_recover")
	Log.printf("[StreakRecover] %s bought back a %d streak for %d Volts (rung %d)", player.Name, lost, cost, done + 1)
end

local function promptRobux(player: Player)
	local lost, reason = offered(player)
	if not lost then
		return refuse(player, reason)
	end
	local productId = PriceConfig.streakRecoverProduct(rungOf(player))
	if not Import("MonetizationService"):PromptProductId(player, productId) then
		refuse(player, "no-product", `rung {rungOf(player)} -> {productId}`)
	end
end

-- The receipt half of the Robux path (ProductHandlers pins the five product ids here). The offer is
-- re-asked because a receipt can land after a race that already rebuilt the streak; there is nothing
-- to hand over then, so the Robux is paid back in Volts rather than kept.
function StreakRecoverService.grantPaid(player: Player, receipt: any)
	local lost, reason = offered(player)
	if lost then
		award(player, lost)
		Log.printf("[StreakRecover] %s bought back a %d streak for Robux (rung %d)", player.Name, lost, rungOf(player))
		return
	end
	local refund = math.max(0, math.floor((receipt.CurrencySpent or 0) * PriceConfig.Conversion.VoltsPerRobux))
	if refund > 0 then
		Import("DataService"):Increment(player, "Coins", refund)
		Import("Analytics").earnedVolts(player, refund, AnalyticsConfig.Transaction.DuplicateRefund, "streak_recover")
	end
	reply(player, false, "refunded")
	warn(`[StreakRecover] {player.Name} had nothing to recover ({reason}); refunded {refund} Volts`)
end

function StreakRecoverService:Init() end

function StreakRecoverService:Start()
	local limit = RateLimit.New(REQUEST_RATE)
	Network.OnServerEvent("StreakRecoverRequest"):Connect(function(player, mode)
		if not limit:CheckRate(player) then
			return
		end
		if mode == "robux" then
			promptRobux(player)
		else
			recover(player)
		end
	end)
end

return StreakRecoverService
