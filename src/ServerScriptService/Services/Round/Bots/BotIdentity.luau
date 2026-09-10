--@title: BotIdentity
--[[@description:
	A pool of REAL Roblox identities for race bots to wear — a username, display name, userId and the
	appearance bits taken off that account. A real userId is what unlocks the two things a generated
	name can't have: an avatar headshot on the scoreboard / win screen (rbxthumb needs a real id) and a
	driver in the kart wearing that account's actual outfit.

	Three sources. take() hands them out in THIS order regardless of which filled first:
	  • RANDOM accounts, resolved from sampled userIds. Most ids miss; the rest are discarded.
	  • FRIENDS of the players in this server (BotConfig.UseFriends). Names you recognise on the grid.
	  • STAFF (Config/RoleConfig.Staff), the last resort — six ids that always resolve, fetched only
	    once a refill pass has ended short (the sizing row's staffFloor). There are only six, so a
	    generated name is still what a grid falls back to past that.

	Alongside them, a small OWNER pool (BotConfig.Owners): the three dev accounts, each carrying the
	kart + admin skin that belongs to it. takeOwner() is what BotPersona rolls its 1% cameo out of.

	EVERYTHING HERE IS PREFETCHED. Web calls yield and fail, and a bot spawns on the frame the grid is
	built — so the pool is filled in the background and `take()` never yields, never errors, and
	returns nil the moment it is empty. A nil is not a failure: BotPersona falls back to a generated
	name, which is why an offline / rate-limited / friendless server still gets a full grid.

	The DRIVER is that account's real avatar, built the way the RocketLauncher "Wingman" skin builds
	its friend-gunner: Players:CreateHumanoidModelFromDescription(desc, R15). That is the one call that
	returns a JOINTED rig — CreateHumanoidModelFromUserId hands back loose parts that load an animation
	and pose nothing (see DummyRider's header), and ApplyDescription over an authored rig rebuilds its
	body parts under the joints. Built here in the background, because each one yields and is heavy;
	the grid then just clones a ready template.

	Only `warmAvatars` of those rigs are held BUILT at a time -- a rig is ~300 instances, and a whole
	pool of them parks ~15k in server memory to seat a grid of eight. The rest keep their
	HumanoidDescription (one instance) and are built by the next refill pass as the warm set drains; a
	bot that takes a cold identity wears the Assets.Rigs template.

	Every size here comes from BotConfig.IdentityPools, picked by server kind at load: a reserved match
	server and a private server race ONE grid, and have no use for the hub's depth.

	Pure helper: no Init/Start. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserService = game:GetService("UserService")

local BotConfig = require(ReplicatedStorage.Config.BotConfig)
-- Lazy service reach (scanLeaderboard): BotIdentity is a pure helper and must not hard-require a
-- lifecycle service at load.
local Import = require(script:FindFirstAncestor("Services").Import)
local RoleConfig = require(ReplicatedStorage.Config.RoleConfig)

local BotIdentity = {}

-- How deep this server pools (BotConfig.IdentityPools). Only a PUBLIC hub earns the deep row: it runs
-- several arena matches at once and lives for hours. Anything holding a PrivateServerId races one grid
-- at a time -- a reserved match server empties when its race ends, and a player's private server has a
-- handful of people in it -- and would otherwise pay the hub's web calls and rig memory for cover it
-- never hands out. Studio counts as the hub: matches are exercised in-lobby there (see MatchService),
-- so bot work is tested at full size. Read once -- PrivateServerId cannot change under a live server.
local sizing = if RunService:IsStudio() or game.PrivateServerId == ""
	then BotConfig.IdentityPools.hub
	else BotConfig.IdentityPools.private

export type Source = "random" | "friend" | "staff" | "owner" | "leaderboard"

export type Identity = {
	userId: number,
	user: string,
	display: string,
	source: Source,
	look: { skinTone: Color3?, shirt: string?, pants: string? }?,
	-- That account's real avatar, jointed and ready to seat. nil = the fetch failed, or this identity
	-- is outside the warm set (sizing.warmAvatars) and the driver falls back to an Assets.Rigs
	-- template until a refill pass builds it. Parent = nil until a bot clones it.
	rig: Model?,
	-- What rig is built FROM, kept so a cold identity can be warmed without a second web call.
	desc: HumanoidDescription?,
}

-- An owner cameo: the identity plus the kart + skin that account actually owns (BotConfig.Owners).
export type Owner = {
	userId: number,
	kartId: string,
	skin: string?,
	identity: Identity,
}

local pool: { Identity } = {}
local staffPool: { Identity } = {} -- the last resort, filled only when a refill pass ends short
local ownerPool: { Owner } = {} -- prefetched cameos, at most one per BotConfig.Owners row
local used: { [number]: boolean } = {} -- ids currently on a kart, so one server never doubles a face
local refilling = false
local friendsScanned: { [number]: boolean } = {} -- one GetFriendsAsync per player per server

-- Roblox ids are dense in the low billions and sparse above; sampling bands rather than one flat
-- range keeps the hit rate up without pretending to know the real distribution.
local ID_BANDS = {
	NumberRange.new(1_000_000, 90_000_000),
	NumberRange.new(90_000_000, 900_000_000),
	NumberRange.new(900_000_000, 3_500_000_000),
}

-- Scaled off math.random()'s float rather than the two-argument form: modern Roblox ids run past
-- 2^31, and math.random(a, b) errors outright on a range that wide ("interval is empty").
local function randomId(): number
	local band = ID_BANDS[math.random(1, #ID_BANDS)]
	return math.floor(band.Min + math.random() * (band.Max - band.Min))
end

-- The account's skin tone, or nil if the fetch failed.
--
-- Deliberately ONLY the tone. The description also carries Shirt / Pants ids, but those are CLOTHING
-- asset ids and a Shirt wants a template IMAGE id — an id that doesn't resolve renders as a blank
-- white torso, which is worse than the outfit the rig shipped with, and there is no way to find out
-- from here whether it resolved. Body colour has no such failure mode. Curated outfits go in
-- BotConfig.Outfits, where the ids are known-good.
-- The avatar web calls are rate limited and a pool warms many at once, so a refusal is ORDINARY. It
-- used to be permanent: nothing re-fetched a nil description, and that identity raced faceless for the
-- life of the server.
local WEB_ATTEMPTS = 3

local function webCall<T>(label: string, fn: () -> T): T?
	for attempt = 1, WEB_ATTEMPTS do
		local ok, result = pcall(fn)
		if ok and result then
			return result
		end
		if attempt == WEB_ATTEMPTS then
			warn(string.format("[BotIdentity] %s failed %d times: %s", label, attempt, tostring(result)))
		else
			task.wait(0.4 * attempt)
		end
	end
	return nil
end

local function appearanceOf(userId: number): ({ skinTone: Color3?, shirt: string?, pants: string? }?, HumanoidDescription?)
	local desc = webCall("description for " .. userId, function()
		return Players:GetHumanoidDescriptionFromUserId(userId)
	end)
	if not desc then
		return nil, nil
	end
	local skin = desc.HeadColor
	local look = if typeof(skin) == "Color3" then { skinTone = skin } else nil
	return look, desc
end

-- The Wingman route (Abilities/Util/RocketLauncher): the ONLY call that returns a real avatar with
-- joints, so the kart's Idle clip actually poses it. R15 is forced because every driver clip in this
-- game is R15. Yields, and costs ~300 instances a rig -- see warmRigs.
local function buildRig(desc: HumanoidDescription?): Model?
	if not (desc and BotConfig.UseRealAvatars) then
		return nil
	end
	local built = webCall("rig build", function()
		return Players:CreateHumanoidModelFromDescription(desc, Enum.HumanoidRigType.R15)
	end)
	if built and built:IsA("Model") and built:FindFirstChild("HumanoidRootPart") then
		built.Name = "_BotAvatar"
		return built
	elseif built then
		(built :: Instance):Destroy() -- built something unusable; don't leak it
	end
	return nil
end

local function warmRigs(): number
	local n = 0
	for _, id in pool do
		n += if id.rig then 1 else 0
	end
	for _, id in staffPool do
		n += if id.rig then 1 else 0
	end
	return n
end

-- Build rigs for pooled identities that have none, up to the warm count. Walked back to front, the
-- order takeFrom hands them out in, so the warm set is the identities about to race rather than the
-- oldest ones in the pool. Yields per build, so it only ever runs on the refill thread.
local function topUpRigs()
	if not BotConfig.UseRealAvatars then
		return
	end
	local warm = warmRigs()
	for i = #pool, 1, -1 do
		if warm >= sizing.warmAvatars then
			return
		end
		local id = pool[i]
		if not id.rig then
			if not id.desc then
				id.look, id.desc = appearanceOf(id.userId) -- a refusal when it was pooled is not permanent
			end
			if id.desc then
				id.rig = buildRig(id.desc)
				warm += if id.rig then 1 else 0
			end
		end
	end
end

local function alreadyHave(userId: number): boolean
	if used[userId] then
		return true
	end
	for _, id in pool do
		if id.userId == userId then
			return true
		end
	end
	for _, id in staffPool do
		if id.userId == userId then
			return true
		end
	end
	-- An owner waiting on its 1% cameo is spoken for: handing the same account out as an ordinary
	-- name now means the cameo, when it fires, is a second kart wearing that face.
	for _, o in ownerPool do
		if o.userId == userId then
			return true
		end
	end
	return false
end

local function addIdentity(userId: number, user: string, display: string?, source: Source)
	if alreadyHave(userId) or #user == 0 then
		return
	end
	local look, desc = appearanceOf(userId)
	table.insert(if source == "staff" then staffPool else pool, {
		userId = userId,
		user = user,
		display = if display and #display > 0 then display else user,
		source = source,
		look = look,
		desc = desc,
		rig = if warmRigs() < sizing.warmAvatars then buildRig(desc) else nil,
	})
end

-- Username + display name for a known id. UserService carries both in one call; GetNameFromUserIdAsync
-- is the fallback and only knows the handle, which is a fine cameo name on its own.
local function nameOf(userId: number): (string?, string)
	local ok, infos = pcall(function()
		return UserService:GetUserInfosByUserIdsAsync({ userId })
	end)
	local info = if ok and infos then infos[1] else nil
	if info and typeof(info.Username) == "string" and #info.Username > 0 then
		local display = info.DisplayName
		return info.Username, if typeof(display) == "string" and #display > 0 then display else info.Username
	end
	local okName, name = pcall(function()
		return Players:GetNameFromUserIdAsync(userId)
	end)
	if okName and typeof(name) == "string" and #name > 0 then
		return name, name
	end
	return nil, ""
end

-- The owner cameos, built the same way any other identity is. At most three accounts and each is built
-- once per server (rebuilt only after the cameo that used it is released), so this is nothing next to
-- the random-id sampling it runs in front of.
local function scanOwners()
	for _, row in BotConfig.Owners do
		local held = used[row.userId]
		for _, o in ownerPool do
			held = held or o.userId == row.userId
		end
		if not held then
			local user, display = nameOf(row.userId)
			if user then
				local look, desc = appearanceOf(row.userId)
				table.insert(ownerPool, {
					userId = row.userId,
					kartId = row.kartId,
					skin = row.skin,
					identity = {
						userId = row.userId,
						user = user,
						display = display,
						source = "owner",
						look = look,
						desc = desc,
						-- Cameos always carry theirs: three accounts at most, and the whole point of the
						-- 1% roll is that the face is ready the frame it fires.
						rig = buildRig(desc),
					},
				})
			end
		end
	end
end

-- One page of one player's friends. A page is plenty — a grid is at most a handful of bots, and
-- walking every page of a 200-friend account is a long chain of web calls for names nobody sees.
local function scanFriends(player: Player)
	if friendsScanned[player.UserId] then
		return
	end
	friendsScanned[player.UserId] = true
	local ok, pages = pcall(function()
		return Players:GetFriendsAsync(player.UserId)
	end)
	if not ok or not pages then
		return
	end
	local okPage, items = pcall(function()
		return pages:GetCurrentPage()
	end)
	if not okPage or not items then
		return
	end
	for _, f in items do
		if #pool >= sizing.size then
			return
		end
		if typeof(f.Id) == "number" and typeof(f.Username) == "string" then
			addIdentity(f.Id, f.Username, f.DisplayName, "friend")
		end
	end
end

-- The world leaderboard's accounts: every id certainly exists and belongs to somebody who actually
-- plays this game. Shuffled so every server does not field the same dozen famous names; anyone
-- currently IN the server is skipped -- racing "against" a player stood in the lobby is a glitch
-- report waiting to happen.
local function scanLeaderboard()
	local ok, LeaderboardService = pcall(Import, "LeaderboardService")
	if not ok or not LeaderboardService or not LeaderboardService.topUserIds then
		return
	end
	local ids: { number } = LeaderboardService.topUserIds(sizing.size * 3)
	for i = #ids, 2, -1 do
		local j = math.random(i)
		ids[i], ids[j] = ids[j], ids[i]
	end
	for _, userId in ids do
		if #pool >= sizing.size then
			return
		end
		if not Players:GetPlayerByUserId(userId) and not alreadyHave(userId) then
			local user, display = nameOf(userId)
			if user then
				addIdentity(userId, user, display, "leaderboard")
			end
			task.wait(BotConfig.IdentityFetchGap)
		end
	end
end

local function scanRandom()
	for _ = 1, sizing.randomTries do
		if #pool >= sizing.size then
			return
		end
		local id = randomId()
		local ok, name = pcall(function()
			return Players:GetNameFromUserIdAsync(id)
		end)
		-- A miss is the common case (a free id, a deleted account) and costs nothing but the call.
		if ok and typeof(name) == "string" then
			addIdentity(id, name, nil, "random")
		end
		task.wait(BotConfig.IdentityFetchGap)
	end
end

-- The staff accounts, fetched only once the pass above has ended short. Known-good ids, so unlike the
-- random sample this either fills or the web is down entirely.
local function scanStaff()
	for userId in RoleConfig.Staff do
		if #pool + #staffPool >= sizing.staffFloor then
			return
		end
		if not alreadyHave(userId) then
			local user, display = nameOf(userId)
			if user then
				addIdentity(userId, user, display, "staff")
			end
			task.wait(BotConfig.IdentityFetchGap)
		end
	end
end

-- Top the pool up in the background. Safe to call from anywhere, any number of times: it never
-- yields the caller and never runs twice at once.
function BotIdentity.refill()
	local ownersWanted = BotConfig.OwnerChance > 0 and #ownerPool < #BotConfig.Owners
	local rigsWanted = BotConfig.UseRealAvatars and warmRigs() < sizing.warmAvatars
	if refilling or (#pool >= sizing.size and not ownersWanted and not rigsWanted) then
		return
	end
	refilling = true
	task.spawn(function()
		local okAll, err = pcall(function()
			-- Cameos first: three known ids, and a dry random sample must never be what decides whether
			-- the rare one is ready.
			if BotConfig.OwnerChance > 0 then
				scanOwners()
			end
			if BotConfig.UseLeaderboard then
				scanLeaderboard()
				if #pool >= sizing.size then
					return
				end
			end
			if BotConfig.UseFriends then
				for _, p in Players:GetPlayers() do
					scanFriends(p)
					if #pool >= sizing.size then
						return
					end
				end
			end
			if BotConfig.UseRandomAccounts then
				scanRandom()
			end
			if #pool < sizing.staffFloor then
				scanStaff()
			end
		end)
		if not okAll then
			warn("[BotIdentity] refill failed: " .. tostring(err))
		end
		-- After the names, never before: a warm rig is worth nothing on an identity that does not exist,
		-- and every early return above skips straight to here.
		local okRigs, rigErr = pcall(topUpRigs)
		if not okRigs then
			warn("[BotIdentity] rig top-up failed: " .. tostring(rigErr))
		end
		refilling = false
	end)
end

-- One identity of this source, preferring a warm one: a rig-less identity races the authored template
-- body, so handing out a built face first is free and keeps the warm set from silting up at the head
-- of the pool where nothing ever reaches it.
local function takeFrom(source: Source): Identity?
	local fallback: number? = nil
	for i = #pool, 1, -1 do
		if pool[i].source == source then
			if pool[i].rig then
				return table.remove(pool, i)
			end
			fallback = fallback or i
		end
	end
	return if fallback then table.remove(pool, fallback) else nil
end

-- One identity, or nil if every pool is dry. NEVER yields — a bot spawns on the frame the grid is
-- built, and a web call there would hitch the match start.
function BotIdentity.take(): Identity?
	local id = takeFrom("leaderboard") or takeFrom("friend") or takeFrom("random") or table.remove(staffPool)
	if id then
		used[id.userId] = true
	end
	BotIdentity.refill() -- keep it topped up for the next grid
	return id
end

-- An owner cameo, or nil if none is prefetched (a cold server, a failed fetch) — in which case the
-- caller just rolls an ordinary bot. Same no-yield contract as take().
function BotIdentity.takeOwner(): Owner?
	if #ownerPool == 0 then
		BotIdentity.refill()
		return nil
	end
	local owner = table.remove(ownerPool, math.random(1, #ownerPool))
	if owner then
		used[owner.userId] = true
	end
	BotIdentity.refill()
	return owner
end

-- Hands the account back and drops its avatar template. Templates are single-use by design: they are
-- built per identity, and holding every one a server ever raced would grow without bound.
function BotIdentity.release(identity: Identity?)
	if identity then
		used[identity.userId] = nil
		-- The published body goes with the template, or the account's rig outlives every bot that ever
		-- wore it in a folder that replicates to everyone and never streams out.
		Import("DummyRider").unpublish(identity.userId)
		if identity.rig then
			identity.rig:Destroy()
			identity.rig = nil
		end
		if identity.desc then
			identity.desc:Destroy()
			identity.desc = nil
		end
	end
end

function BotIdentity.poolSize(): number
	return #pool + #staffPool
end

-- Pooled / how many hold a description / how many hold a BUILT rig. The third is the one that decides
-- whether a bot wears a real face, and it is capped at sizing.warmAvatars by design.
function BotIdentity.avatarStats(): (number, number, number)
	local pooled, described, built = 0, 0, 0
	for _, list in { pool, staffPool } do
		for _, id in list do
			pooled += 1
			described += if id.desc then 1 else 0
			built += if id.rig then 1 else 0
		end
	end
	return pooled, described, built
end

return BotIdentity
