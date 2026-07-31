--!strict
--@title: KartWager
--[[@description:
	Personal karts change hands here, and nowhere else. A skin with an `Owners` list in
	KartSkinConfig is never sold, dropped or granted; the only way into anyone else's profile is to
	beat one of its owners in a 1v1 while they are DRIVING it.

	Settled from both payout paths (Match.payout + RoundService.scoreAndAward), which are the two
	places a finished result lands. Winning copies the skin -- the owner keeps theirs -- and a winner
	never becomes a target themselves, so every copy in circulation traces back to somebody beating a
	listed owner in person.

	`duelShape` is the gate both callers share: exactly two racers, one per team, no bots. Neither
	loop knows about MatchModes, and neither needs to -- a 1v1 is a shape, not a label.
]]

local Import = require(script:FindFirstAncestor("Services").Import)

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local KartSkinConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("KartSkinConfig"))
local Network = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Network"))
local Log = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Log"))

-- Client-side surface for the prize. Placeholder home: KartWonNotice routes it through the shared
-- Notice banner today, and re-points at the real notification system once that UI lands.
--
-- Created HERE, at load, and not on first fire: Network.getRemoteEvent WaitForChilds forever on the
-- client, so a remote that only appears when the first prize is awarded leaves every client still
-- waiting at the moment it is fired — and the first winner ever would be told nothing.
-- Guarded on IsRunning because Network.getRemoteEvent takes its CLIENT branch in Studio Edit
-- (RunService:IsClient() is true there) and that branch WaitForChilds with no timeout -- requiring
-- this module from the command bar or a plugin would hang Studio outright.
local NOTICE_REMOTE = "KartSkinWon"
if game:GetService("RunService"):IsRunning() then
	Network.getRemoteEvent(NOTICE_REMOTE)
end

local KartWager = {}

-- The model skin a player is actually RACING, which is the only thing that can be staked: an equip
-- row for a skin they no longer own spawns the base kart (see KartService Lifecycle/Spawn, which
-- gates on the same list), and losing a kart nobody saw them drive would be indefensible.
function KartWager.racedSkin(DataService: any, player: Player, kartId: string): string?
	local equipped = DataService:Get(player, "EquippedKartModelSkins")
	local skinId = if type(equipped) == "table" then equipped[kartId] else nil
	if type(skinId) ~= "string" or skinId == "" then
		return nil
	end
	local owned = DataService:Get(player, "OwnedKartModelSkins")
	return if type(owned) == "table" and table.find(owned, skinId) then skinId else nil
end

-- The skin `loser` was racing in, if it was a personal one they are innately entitled to. Anything
-- else -- no skin, a public skin, or a personal skin they themselves won off its dev -- returns nil
-- and no prize is awarded.
function KartWager.stakeOf(loserUserId: number, skinId: string?): string?
	if type(skinId) ~= "string" or skinId == "" or skinId == "Default" then
		return nil
	end
	local skin = KartSkinConfig.findSkin(skinId)
	if not skin or not KartSkinConfig.isPersonal(skin) then
		return nil
	end
	if not KartSkinConfig.isInnate(skin, loserUserId) then
		return nil -- they won it too; a trophy can't be won off a trophy holder
	end
	return skinId
end

-- A duel is two racers, one per team, with no bots padding the grid. A team match or a bot-filled
-- grid stakes nothing: you have to have beaten the owner yourself.
function KartWager.duelShape(racerCount: number, teamCount: number, teamSize: number, botCount: number): boolean
	return racerCount == 2 and teamCount == 2 and teamSize <= 1 and botCount == 0
end

-- Awards the loser's personal kart to the winner. Returns the skin id on a fresh grant, else nil
-- (no stake, or the winner already had it).
function KartWager.settle(winner: Player, loser: Player, loserSkinId: string?): string?
	local stake = KartWager.stakeOf(loser.UserId, loserSkinId)
	if not stake then
		return nil
	end
	local KartShopService = Import("KartShopService")
	if not KartShopService.GrantModelSkin(winner, stake, KartShopService.DUEL_SOURCE) then
		return nil
	end
	local skin = KartSkinConfig.findSkin(stake)
	Network:FireClient(NOTICE_REMOTE, winner, stake, if skin then skin.Name else stake, loser.Name)
	Log.printf("[KartWager] %s won %q off %s in a 1v1", winner.Name, stake, loser.Name)
	return stake
end

-- Both payout paths do the same three things once they know the shape: find the pair, check both are
-- still here, settle. Returns the skin won, or nil.
function KartWager.settleFromResults(results: { any }): string?
	local Players = game:GetService("Players")
	local winnerEntry, loserEntry = nil, nil
	for _, entry in results do
		if entry.won then
			winnerEntry = entry
		else
			loserEntry = entry
		end
	end
	if not winnerEntry or not loserEntry then
		return nil -- nobody scored, or both read as won: no prize
	end
	local winner = Players:GetPlayerByUserId(winnerEntry.userId)
	local loser = Players:GetPlayerByUserId(loserEntry.userId)
	if not winner or not loser then
		return nil
	end
	local won = KartWager.settle(winner, loser, loserEntry.racedModelSkin)
	winnerEntry.wonSkin = won
	return won
end

return KartWager
