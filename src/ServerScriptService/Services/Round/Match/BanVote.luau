--@title: BanVote
--[[@description:
	The ranked ability ban, one instance per Match. Each side takes one ability out of the race before
	anyone opens the loadout picker; the first member of a side to press spends that side's vote.

	`run` holds until every side has banned or the window closes, then answers with the banned ids.
	Enforcement is elsewhere: AbilityService refuses a banned equip and repairs a rack holding one.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local RankConfig = require(ReplicatedStorage.Config.RankConfig)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local AbilitySlotConfig = require(ReplicatedStorage.Scripts.Abilities.Util.AbilitySlotConfig)
local Import = require(script:FindFirstAncestor("Services").Import)
local MatchLog = Import("MatchLog")

local BanVote = {}

type Side = { index: number, userIds: { number }, banned: string?, byName: string? }

local function playerOf(userId: number): Player?
	local p = Players:GetPlayerByUserId(userId)
	return if p and p.Parent == Players then p else nil
end

-- Everything anyone could bring. The whole roster on purpose: a ban you can only spend on what you
-- happen to own is a ban on yourself, and the thing worth taking away is usually the opponent's.
local function candidates(): { string }
	local out: { string } = {}
	for _, id in AbilityConfigs.playerIds() do
		if not AbilityConfigs.isDisabled(id) then
			table.insert(out, id)
		end
	end
	return out
end

local function ownedOf(player: Player): { string }
	local owned = Import("DataService"):Get(player, "OwnedAbilities")
	return if type(owned) == "table" then owned else {}
end

-- `sides` is one entry per team index, holding that side's HUMAN user ids -- a side with none is the
-- AI's, and votes for itself.
function BanVote.new(matchId: string, sides: { [number]: { number } })
	local self = {}

	local slots = AbilitySlotConfig.DEFAULT_SLOTS
	local pool = candidates()
	local order: { Side } = {}
	local sideOf: { [number]: Side } = {}
	for index, userIds in sides do
		local side: Side = { index = index, userIds = userIds }
		table.insert(order, side)
		for _, uid in userIds do
			sideOf[uid] = side
		end
	end

	local function bannedIds(): { string }
		local out: { string } = {}
		for _, side in order do
			if side.banned then
				table.insert(out, side.banned)
			end
		end
		return out
	end

	-- Already banned by anyone, or banning it would leave SOMEBODY in this race unable to fill a rack.
	-- Every racer, not just the presser's side: the ban that strands you is the opponent's, so a rule
	-- that only reads the voter's own team protects the half that was never in danger.
	--
	-- `reserve` is the votes still to come. Sides choose at the same time and cannot see each other, so
	-- until a side has spent its vote every rack has to survive that ban too -- and the ceiling drops on
	-- its own as bans land, which the re-deal pushes out.
	local function blockedFor(side: Side): { [string]: boolean }
		local blocked: { [string]: boolean } = {}
		local gone: { [string]: boolean } = {}
		local reserve = RankConfig.Ban.Headroom
		for _, other in order do
			if other.banned then
				blocked[other.banned] = true
				gone[other.banned] = true
			elseif other ~= side then
				reserve += 1
			end
		end

		local racks: { { string } } = {}
		for _, other in order do
			for _, uid in other.userIds do
				local p = playerOf(uid)
				if p then
					table.insert(racks, ownedOf(p))
				end
			end
		end

		for _, id in pool do
			if blocked[id] then
				continue
			end
			for _, owned in racks do
				if not table.find(owned, id) then
					continue
				end
				local left = 0
				for _, held in owned do
					if held ~= id and not gone[held] then
						left += 1
					end
				end
				if left < slots + reserve then
					blocked[id] = true
					break
				end
			end
		end
		return blocked
	end

	local deadline: number? = nil

	-- What is LEFT of the window. Every re-deal carries it rather than a 0: a client that had not
	-- opened yet reads 0 as "no clock at all", which is a locked grid with a blank timer sitting there
	-- until the vote closes on its own.
	local function remaining(): number
		return if deadline then math.max(0, deadline - os.clock()) else 0
	end

	-- `blocked` is one flat set and it holds two different refusals: an ability already BANNED, and one
	-- that would strand somebody's rack. They look identical to a client, and only the first is worth
	-- stamping the deny sign over -- so the bans travel separately rather than being inferred.
	local function open(side: Side, duration: number)
		local blocked = blockedFor(side)
		local gone = bannedIds()
		for _, uid in side.userIds do
			local p = playerOf(uid)
			if p then
				Network:FireClient(RankConfig.Ban.OpenRemote, p, {
					duration = duration,
					candidates = pool,
					blocked = blocked,
					banned = gone,
					taken = side.banned,
				})
			end
		end
	end

	local function cast(side: Side, abilityId: string, byName: string): boolean
		if side.banned or not table.find(pool, abilityId) or blockedFor(side)[abilityId] then
			return false
		end
		side.banned, side.byName = abilityId, byName
		MatchLog.event(matchId, "ban: team %d banned %s (%s)", side.index, abilityId, byName)
		-- Every OTHER side loses this card the moment it goes: two sides banning the same ability
		-- would spend two votes on one ability, which is the ban happening once.
		for _, other in order do
			if other ~= side and not other.banned then
				open(other, remaining())
			end
		end
		-- ...and this side's own members, who are still looking at a live grid. The vote belongs to the
		-- TEAM and it is spent: without this a teammate keeps picking into a server that answers by
		-- doing nothing, and their screen settles on an ability nobody banned. Sending the side its own
		-- ban is what turns that into TEAM BANNED IT. A no-op for the presser, already settled.
		open(side, remaining())
		return true
	end

	-- An AI side picks for itself, on a human beat rather than instantly: a ban that lands the frame
	-- the screen opens reads as the game deciding, not as an opponent.
	local function botsVote(duration: number)
		for _, side in order do
			if #side.userIds > 0 then
				continue
			end
			local low, high = RankConfig.Ban.BotDelay[1], RankConfig.Ban.BotDelay[2]
			local wait = math.min(duration * 0.6, low + math.random() * (high - low))
			task.delay(wait, function()
				if side.banned then
					return
				end
				local blocked = blockedFor(side)
				local free: { string } = {}
				for _, id in pool do
					if not blocked[id] then
						table.insert(free, id)
					end
				end
				if #free > 0 then
					cast(side, free[math.random(#free)], "AI")
				end
			end)
		end
	end

	-- Open every side's screen, hold until they have all spent their vote or the window runs out, then
	-- tell everyone what the match is missing. A side that never presses bans nothing -- drawing one
	-- for them would punish the player whose client was still loading.
	function self.run(duration: number, selectionTime: number): { string }
		deadline = os.clock() + duration
		for _, side in order do
			open(side, duration)
		end
		botsVote(duration)

		local conn = Network.OnServerEvent(RankConfig.Ban.PickRemote):Connect(function(player, abilityId)
			local side = sideOf[player.UserId]
			if side and type(abilityId) == "string" then
				cast(side, abilityId, player.DisplayName)
			end
		end)

		while os.clock() < (deadline or 0) do
			local pending = false
			for _, side in order do
				pending = pending or side.banned == nil
			end
			if not pending then
				break
			end
			task.wait(0.1)
		end
		conn:Disconnect()
		deadline = nil

		local banned = bannedIds()
		local bans = {}
		for _, side in order do
			if side.banned then
				table.insert(bans, { id = side.banned, team = side.index, by = side.byName })
			end
		end
		for _, side in order do
			for _, uid in side.userIds do
				local p = playerOf(uid)
				if p then
					Network:FireClient(RankConfig.Ban.StateRemote, p, {
						banned = banned,
						bans = bans,
						mine = side.banned,
						selectionTime = selectionTime,
					})
				end
			end
		end
		MatchLog.event(matchId, "ban vote closed: %s", if #banned > 0 then table.concat(banned, ", ") else "nothing banned")
		return banned
	end

	-- Re-deal one player's screen. The vote is broadcast once, so a client still on the join screen at
	-- that moment -- every teleported match server -- otherwise sits the whole window out.
	function self.reopenFor(player: Player)
		local side = sideOf[player.UserId]
		if not side or not deadline then
			return
		end
		local left = deadline - os.clock()
		if left <= 0 then
			return
		end
		Network:FireClient(RankConfig.Ban.OpenRemote, player, {
			duration = left,
			candidates = pool,
			blocked = blockedFor(side),
			banned = bannedIds(),
			taken = side.banned,
		})
	end

	function self.banned(): { string }
		return bannedIds()
	end

	return self
end

return BanVote
