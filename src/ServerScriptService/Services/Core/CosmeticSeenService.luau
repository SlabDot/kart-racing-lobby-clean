--@title: CosmeticSeenService
--[[@description: Persists which cosmetics the player has looked at, so the garage's "new" dot survives
	a rejoin. Owns two things: the one-time backfill that stops an existing wardrobe reading as new, and
	the remote the garage calls when a tile is actually clicked. What counts as an entry is
	Scripts.CosmeticNew's — this only stores them. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local Network = require(ReplicatedStorage.Scripts.Network)
local RateLimit = require(ReplicatedStorage.Scripts.RateLimit)
local CosmeticNew = require(ReplicatedStorage.Scripts.CosmeticNew)

local CosmeticSeenService = {}

-- Generous: opening a rail marks every tile the player can see in one call, and a player flicking
-- between the karts / sprays / skins strips does that several times in a few seconds.
local markLimit = RateLimit.New(6)

local function seenSet(player: Player): { [string]: boolean }
	local out: { [string]: boolean } = {}
	local list = DataService:Get(player, CosmeticNew.SEEN_KEY)
	if type(list) == "table" then
		for _, entry in list do
			if type(entry) == "string" then
				out[entry] = true
			end
		end
	end
	return out
end

local function add(player: Player, entries: { string })
	if #entries == 0 then
		return
	end
	DataService:Update(player, CosmeticNew.SEEN_KEY, function(list)
		local out = if type(list) == "table" then table.clone(list) else {}
		local have: { [string]: boolean } = {}
		for _, entry in out do
			if type(entry) == "string" then
				have[entry] = true
			end
		end
		for _, entry in entries do
			if not have[entry] then
				have[entry] = true
				table.insert(out, entry)
			end
		end
		return out
	end)
end

-- Everything already owned counts as read. Runs once per profile, ever: the flag is what separates
-- "this player predates the feature" from "this player has genuinely seen nothing", and without it
-- shipping the badge would light up every tile in the garage for the entire playerbase at once.
--
-- Deliberately NOT re-run on later joins. A cosmetic granted while the player was offline (a gift, a
-- code redeemed elsewhere) is exactly the case the badge exists for, and a re-seed would swallow it.
local function seed(player: Player)
	if DataService:Get(player, CosmeticNew.SEEDED_KEY) == true then
		return
	end
	local owned = CosmeticNew.ownedEntries(function(key)
		return DataService:Get(player, key)
	end)
	local entries: { string } = {}
	for entry in owned do
		table.insert(entries, entry)
	end
	add(player, entries)
	DataService:Set(player, CosmeticNew.SEEDED_KEY, true)
end

-- SEEN ONLY COUNTS WHILE YOU OWN IT. The list was append-only, so an entry outlived the ownership it
-- described: lose a cosmetic (a wipe, /take, /lock, a migration) and re-acquire it, and it arrives
-- ALREADY marked read — the one grant most worth announcing is the one that can never dot again.
--
-- Found in the wild as owned=17 seen=67: a profile carrying four times as many read-marks as it had
-- cosmetics, where every re-grant landed pre-seen and the badge could never fire.
--
-- Intersecting on load is enough to keep the invariant: an entry can only become stale by leaving the
-- owned list, and it has to survive a join to matter. Pruning also stops the list growing without
-- bound over a profile's lifetime.
local function prune(player: Player)
	local list = DataService:Get(player, CosmeticNew.SEEN_KEY)
	if type(list) ~= "table" or #list == 0 then
		return
	end
	local owned = CosmeticNew.ownedEntries(function(key)
		return DataService:Get(player, key)
	end)
	local kept: { string } = {}
	for _, entry in list do
		if type(entry) == "string" and owned[entry] then
			table.insert(kept, entry)
		end
	end
	if #kept ~= #list then
		DataService:Set(player, CosmeticNew.SEEN_KEY, kept)
	end
end

-- The profile is not there the instant the player is, so the backfill waits for it rather than
-- reading an empty wardrobe and sealing the flag over it — that would badge nothing, forever.
local function onPlayer(player: Player)
	task.spawn(function()
		local deadline = os.clock() + 30
		while player.Parent and os.clock() < deadline do
			if DataService:GetProfile(player) then
				seed(player) -- first, so a brand-new profile has something for prune to intersect against
				prune(player)
				return
			end
			task.wait(0.5)
		end
	end)
end

-- Forget every read-mark: each cosmetic the player owns becomes NEW again. For testing the badge, and
-- for repairing a profile whose seen list drifted out of step with its wardrobe (see prune).
-- SEEDED stays true — clearing it would let the next join re-seed the whole wardrobe as read and undo
-- this a second later.
function CosmeticSeenService.ResetSeen(player: Player): number
	local owned = CosmeticNew.ownedEntries(function(key)
		return DataService:Get(player, key)
	end)
	local n = 0
	for _ in owned do
		n += 1
	end
	DataService:Set(player, CosmeticNew.SEEN_KEY, {})
	DataService:Set(player, CosmeticNew.SEEDED_KEY, true)
	return n
end

function CosmeticSeenService:Init()
	Network.getRemoteEvent(CosmeticNew.REMOTE)
end

function CosmeticSeenService:Start()
	Network.OnServerEvent(CosmeticNew.REMOTE):Connect(function(player, list)
		if type(list) ~= "table" or not markLimit:CheckRate(player) then
			return
		end
		-- Filtered, capped and de-duped before it reaches the profile. Marking something seen can only
		-- ever HIDE a badge, so a malicious call costs the caller their own dots and nobody else's —
		-- but an unbounded list would still let them grow their own profile without limit.
		local clean: { string } = {}
		local have: { [string]: boolean } = {}
		local owned = CosmeticNew.ownedEntries(function(key)
			return DataService:Get(player, key)
		end)
		for _, entry in list do
			if #clean >= CosmeticNew.MAX_PER_CALL then
				break
			end
			-- Only what they actually own: seeing something you do not have is meaningless, and it stops
			-- the seen list being padded with ids that will never be matched against.
			if CosmeticNew.isEntry(entry) and owned[entry] and not have[entry] then
				have[entry] = true
				table.insert(clean, entry)
			end
		end
		add(player, clean)
	end)

	Players.PlayerAdded:Connect(onPlayer)
	for _, p in Players:GetPlayers() do
		onPlayer(p)
	end
	Players.PlayerRemoving:Connect(function(player)
		markLimit:CleanSource(player)
	end)
end

return CosmeticSeenService
