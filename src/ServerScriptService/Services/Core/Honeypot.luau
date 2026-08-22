--!strict

--@title: Honeypot
--[[@description:
	Decoy remotes. Every name below is wired to nothing and fired by no legitimate client — the game's
	own code never touches them — so a call is not evidence of exploiting, it IS exploiting. They live
	in ReplicatedStorage.Events beside the real remotes and are named to match, because the tool being
	caught is someone dumping that folder and firing whatever looks rewarding.

	A hit records the user id, which trap, and how many times, to the ExploitFlags store. It does NOT
	punish by default: read the flags, then decide. See docs/economy-security.md.
]]

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Honeypot = {}

local STORE_NAME = "ExploitFlags_v1"
local MAX_RECORDS = 40
-- What a hit does. "log" writes the flag and nothing else; "kick" also removes them. Deliberately not
-- a ban: a trap can be tripped by a scanner someone ran once, and an automatic permanent punishment on
-- a signal you can't appeal is how you lose a real player to a bad afternoon.
local ACTION_ATTR = "HoneypotAction"

-- Chosen to read like the rest of ReplicatedStorage.Events and to be the first things a remote dump
-- would try. None may collide with a real remote — assertNoCollision below enforces that, because a
-- name that IS real would flag every honest player instead.
local TRAPS: { string } = {
	"AdminGrantRequest",
	"SetCoinsRequest",
	"UnlockAllRequest",
	"DevProductGrant",
	"PlayerDataWrite",
}
-- One RemoteFunction, because a dump that finds only events looks thin. Returns a plausible, entirely
-- inert answer: the point is a caller who believes it worked and keeps going, not one who stops.
local TRAP_FUNCTION = "GetAdminKey"

local store: DataStore? = nil
-- One DURABLE write per user per server. Without this a script firing a trap in a loop turns the
-- honeypot into a DataStore write-budget attack on ourselves — which is a worse bug than the one it
-- catches. The in-memory counters keep counting, so the admin view still shows the real volume.
-- Keyed per user PER TAG so a pose flag doesn't swallow the durable record of a later trap hit.
local writtenThisSession: { [number]: { [string]: true } } = {}
local hits: { [number]: { [string]: number } } = {}

local function getStore(): DataStore?
	if store then
		return store
	end
	local ok, result = pcall(function()
		return DataStoreService:GetDataStore(STORE_NAME)
	end)
	if not ok then
		warn(`[Honeypot] DataStore unavailable: {result}`)
		return nil
	end
	store = result
	return store
end

-- THE TALLY, and it exists to be read against us rather than against players. A per-user record answers
-- "is this person cheating"; only a running total answers "are WE flagging too much" -- and an
-- anti-cheat with no way to ask that quietly turns into the thing that empties your game. A tag whose
-- count runs away is a threshold to loosen, not a wave of exploiters.
--
-- One key, updated on exactly the same guarded path as the per-user write (once per user per tag per
-- server), so it adds no DataStore budget beyond what a flag already costs.
local TOTALS_KEY = "totals"

local function bumpTotals(trap: string)
	local s = getStore()
	if not s then
		return
	end
	pcall(function()
		s:UpdateAsync(TOTALS_KEY, function(current)
			-- `any`: a DataStore value is whatever was last written, and the shape is asserted field by
			-- field below rather than trusted.
			local t: any = if type(current) == "table" then current else {}
			t.byTag = if type(t.byTag) == "table" then t.byTag else {}
			t.byTag[trap] = (tonumber(t.byTag[trap]) or 0) + 1
			t.total = (tonumber(t.total) or 0) + 1
			t.firstAt = tonumber(t.firstAt) or os.time()
			t.lastAt = os.time()
			return t
		end)
	end)
end

local function record(player: Player, trap: string)
	-- Traps never arm in Studio, but Honeypot.flag is reachable there through the anti-cheat gates,
	-- and a solo playtest would only ever record the developer (loudly, since Studio DataStore access
	-- is usually off).
	if RunService:IsStudio() then
		return
	end
	local s = getStore()
	if not s then
		return
	end
	local userId = player.UserId
	pcall(function()
		s:UpdateAsync(`u{userId}`, function(current)
			local list = if type(current) == "table" then current else {}
			table.insert(list, {
				at = os.time(),
				trap = trap,
				placeId = game.PlaceId,
				name = player.Name,
			})
			while #list > MAX_RECORDS do
				table.remove(list, 1)
			end
			return list
		end)
	end)
	bumpTotals(trap)
end

-- Count a flag against a user and durably record the first of its kind this session. Never punishes:
-- that decision belongs to whoever reads the flags.
local function count(player: Player, tag: string, note: string)
	local userId = player.UserId
	local perUser = hits[userId]
	if not perUser then
		perUser = {}
		hits[userId] = perUser
	end
	perUser[tag] = (perUser[tag] or 0) + 1

	local written = writtenThisSession[userId]
	if not written then
		written = {}
		writtenThisSession[userId] = written
	end
	if not written[tag] then
		written[tag] = true
		warn(`[Honeypot] {player.Name} ({userId}) {note} — flagged`)
		task.spawn(record, player, tag)
	end
end

-- Public flag sink for the anti-cheat gates (see docs/anticheat.md), which reach a suspicion by
-- accumulating evidence rather than by catching a call that is exploiting on its face. Deliberately
-- NOT subject to HoneypotAction="kick": a decoy remote hit can only be a cheat, but a pose gate can
-- be tripped by a bad afternoon on someone's wifi.
function Honeypot.flag(player: Player, tag: string, detail: string?)
	count(player, tag, `tripped anti-cheat "{tag}"{if detail then ": " .. detail else ""}`)
end

local function onTripped(player: Player, trap: string)
	count(player, trap, `fired decoy remote "{trap}"`)

	if workspace:GetAttribute(ACTION_ATTR) == "kick" then
		player:Kick("Disconnected.")
	end
end

-- A trap that shares a name with a real remote would flag everyone, so refuse to arm it rather than
-- quietly poison the data. Reached only if someone adds a real remote using one of these names later.
local function armTrap(events: Folder, name: string, className: "RemoteEvent" | "RemoteFunction"): boolean
	if events:FindFirstChild(name) then
		warn(`[Honeypot] "{name}" already exists as a real remote — NOT arming it as a decoy`)
		return false
	end
	local remote = Instance.new(className)
	remote.Name = name
	remote.Parent = events
	return true
end

-- Everything a live flag view needs, without a DataStore read: who has tripped what, this server.
function Honeypot.sessionFlags(): { { userId: number, name: string, traps: { [string]: number } } }
	local out = {}
	for userId, perUser in hits do
		local player = Players:GetPlayerByUserId(userId)
		table.insert(out, {
			userId = userId,
			name = if player then player.Name else tostring(userId),
			traps = perUser,
		})
	end
	return out
end

-- Every flag ever written for a user id, for an admin looking someone up. YIELDS.
function Honeypot.historyAsync(userId: number): { any }
	local s = getStore()
	if not s then
		return {}
	end
	local ok, current = pcall(function()
		return s:GetAsync(`u{userId}`)
	end)
	if not ok then
		warn(`[Honeypot] history read for {userId} failed: {current}`)
		return {}
	end
	return if type(current) == "table" then current else {}
end

-- The running tally across every server, so "are we flagging too much" is a question with an answer.
-- YIELDS. Returns nil when the store is unreachable, which is not the same as zero.
function Honeypot.totalsAsync(): { total: number, byTag: { [string]: number }, firstAt: number?, lastAt: number? }?
	local s = getStore()
	if not s then
		return nil
	end
	local ok, current = pcall(function()
		return s:GetAsync(TOTALS_KEY)
	end)
	if not ok then
		warn(`[Honeypot] totals read failed: {current}`)
		return nil
	end
	if type(current) ~= "table" then
		return { total = 0, byTag = {} }
	end
	return {
		total = tonumber(current.total) or 0,
		byTag = if type(current.byTag) == "table" then current.byTag else {},
		firstAt = tonumber(current.firstAt),
		lastAt = tonumber(current.lastAt),
	}
end

function Honeypot:Init()
	if workspace:GetAttribute(ACTION_ATTR) == nil then
		workspace:SetAttribute(ACTION_ATTR, "log")
	end
end

function Honeypot:Start()
	-- Studio fires nothing at these and a solo test session would only ever flag the developer.
	if RunService:IsStudio() then
		return
	end

	local events = ReplicatedStorage:FindFirstChild("Events")
	if not events or not events:IsA("Folder") then
		warn("[Honeypot] ReplicatedStorage.Events missing; decoys not armed")
		return
	end

	for _, name in TRAPS do
		if armTrap(events, name, "RemoteEvent") then
			local remote = events[name] :: RemoteEvent
			remote.OnServerEvent:Connect(function(player)
				onTripped(player, name)
			end)
		end
	end

	if armTrap(events, TRAP_FUNCTION, "RemoteFunction") then
		local fn = events[TRAP_FUNCTION] :: RemoteFunction
		fn.OnServerInvoke = function(player)
			onTripped(player, TRAP_FUNCTION)
			-- Shaped like a real answer and worth exactly nothing.
			return { ok = true, key = string.rep("0", 32), expires = os.time() + 3600 }
		end
	end

	Players.PlayerRemoving:Connect(function(player)
		hits[player.UserId] = nil
		writtenThisSession[player.UserId] = nil
	end)
end

return Honeypot
