--!strict
--@title: CodeService
--[[@description:
	Redeems the codes in Config/CodeConfig. Server-authoritative end to end: the client sends a string
	and nothing else, and every decision -- does it exist, is it live, has this player had it, is the
	global cap spent -- is made here against data the client cannot touch.

	The live set is an EXPERIENCE CONFIG (ConfigService), so codes can be added or retired WITHOUT
	shipping a place update -- edit it on Creator Hub, in Studio's File -> Open Configs widget, or
	through the Open Cloud Configs API, and running servers pick it up with no restart. There is no
	polling: the snapshot's own UpdateAvailable signal says when to refresh. A fetch failure is never
	fatal -- the last good set stays in memory and the built-ins underneath it always work.

	Redemption is once per player per code, recorded on the profile (`RedeemedCodes`). The global
	`maxUses` counter is best-effort by design -- it uses UpdateAsync, so it is correct under normal
	load, but a code is a giveaway rather than an inventory and a few over the cap is not worth
	serialising every redemption through one key.
]]

local ConfigService = game:GetService("ConfigService")
local DataStoreService = game:GetService("DataStoreService")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)
local CodeConfig = require(ReplicatedStorage.Config.CodeConfig)
local Network = require(ReplicatedStorage.Scripts.Network)
local Import = require(script:FindFirstAncestor("Services").Import)

local CodeService = {}

local PROFILE_FIELD = "RedeemedCodes"

local live: { [string]: CodeConfig.Code } = {}
local lastAttempt: { [number]: number } = {}
local snapshot: any = nil
local store: DataStore? = nil

-- Only the maxUses tally; the codes themselves are a config, not a DataStore entry.
local function usesStore(): DataStore?
	if store then
		return store
	end
	local ok, result = pcall(function()
		return DataStoreService:GetDataStore(CodeConfig.UsesStore)
	end)
	if ok then
		store = result
	end
	return store
end

-- Accepts the entry as a JSON object OR as a JSON string containing one: Open Cloud writes raw JSON
-- and an in-game writer would naturally store a table, and both are reasonable things to find here.
local function decode(raw: any): { [string]: CodeConfig.Code }?
	local value = raw
	if type(value) == "string" then
		local ok, parsed = pcall(HttpService.JSONDecode, HttpService, value)
		if not ok then
			warn("[CodeService] live entry is a string but not valid JSON; keeping the previous set")
			return nil
		end
		value = parsed
	end
	if type(value) ~= "table" then
		return nil
	end
	local out: { [string]: CodeConfig.Code } = {}
	for name, body in value :: { [string]: any } do
		local key = CodeConfig.normalise(name)
		if key ~= "" and type(body) == "table" then
			out[key] = body
		end
	end
	return out
end

-- Built-ins first, live entry over the top, so a live row of the same name REPLACES the shipped one
-- (which is how a built-in gets retired without a place update).
local function rebuild(fetched: { [string]: CodeConfig.Code }?)
	local merged: { [string]: CodeConfig.Code } = {}
	for name, body in CodeConfig.BuiltIn do
		merged[CodeConfig.normalise(name)] = body
	end
	if fetched then
		for name, body in fetched do
			merged[name] = body
		end
	end
	live = merged
end

-- Re-reads the config key off the snapshot. Cheap: the snapshot is a local cache, and refreshing it is
-- what UpdateAvailable asks for -- there is no polling anywhere in this file.
function CodeService.refresh(): boolean
	if not snapshot then
		rebuild(nil)
		return false
	end
	local ok, raw = pcall(function()
		snapshot:Refresh()
		return snapshot:GetValue(CodeConfig.ConfigKey)
	end)
	if not ok then
		warn("[CodeService] config read failed; keeping the set already in memory:", raw)
		if next(live) == nil then
			rebuild(nil) -- first read failed, so at least stand the built-ins up
		end
		return false
	end
	rebuild(decode(raw))
	return true
end

-- Bumps the global counter and answers whether THIS redemption is within the cap. Returns true when
-- there is no cap, and on a DataStore failure (a giveaway that silently stops paying is worse than
-- one that overshoots).
local function claimUse(name: string, maxUses: number?): boolean
	if type(maxUses) ~= "number" or maxUses <= 0 then
		return true
	end
	local ds = usesStore()
	if not ds then
		return true
	end
	local allowed = true
	local ok = pcall(function()
		ds:UpdateAsync(CodeConfig.UsesKey, function(old)
			local counts = if type(old) == "table" then old else {}
			local used = tonumber(counts[name]) or 0
			if used >= maxUses then
				allowed = false
				return nil -- no write: the cap is already spent
			end
			counts[name] = used + 1
			return counts
		end)
	end)
	return if ok then allowed else true
end

local function alreadyRedeemed(player: Player, name: string): boolean
	local DataService = Import("DataService")
	local map = DataService:Get(player, PROFILE_FIELD)
	return type(map) == "table" and map[name] ~= nil
end

local function markRedeemed(player: Player, name: string, at: number?)
	local DataService = Import("DataService")
	DataService:Update(player, PROFILE_FIELD, function(old)
		local map = if type(old) == "table" then table.clone(old) else {}
		map[name] = at
		return map
	end)
end

export type Result = { ok: boolean, reason: string, volts: number?, given: number? }

-- The one door. `input` is raw player text and is treated as such.
function CodeService.redeem(player: Player, input: any): Result
	local DataService = Import("DataService")
	if not DataService:GetProfile(player) then
		return { ok = false, reason = "Your data is still loading — try again in a moment." }
	end

	local now = os.clock()
	local last = lastAttempt[player.UserId] or -math.huge
	if now - last < CodeConfig.RateSeconds then
		return { ok = false, reason = "Slow down a second." }
	end
	lastAttempt[player.UserId] = now

	local name = CodeConfig.normalise(input)
	if name == "" then
		return { ok = false, reason = "That is not a code." }
	end

	local code = live[name]
	-- Deliberately the SAME message for "no such code" and "expired": a different answer for each
	-- turns this into an oracle for guessing code names.
	if not code or not CodeConfig.isLive(code) then
		return { ok = false, reason = "Invalid or expired code." }
	end
	if alreadyRedeemed(player, name) then
		return { ok = false, reason = "You have already used that code." }
	end
	if not claimUse(name, code.maxUses) then
		return { ok = false, reason = "That code has run out." }
	end

	-- Marked BEFORE the grant: a yielding grant leaves a window in which a second attempt would pass
	-- the check above and pay twice, and paying once but recording nothing is the cheaper failure.
	markRedeemed(player, name, os.time())

	local Grants = Import("Grants")
	local report = Grants.apply(player, code :: any, "code:" .. name, AnalyticsConfig.Transaction.CodeReward)
	local given = #report.given
	if report.volts <= 0 and given == 0 then
		-- Nothing landed (every unlock in it was already owned), so the mark is released: burning a code
		-- that paid the player nothing is the one failure this flow must not leave behind.
		markRedeemed(player, name, nil)
		return { ok = false, reason = "That code has nothing left to give you." }
	end
	return { ok = true, reason = "Code redeemed", volts = report.volts, given = given }
end

-- For the admin command: the live set, newest source first, as readable lines.
function CodeService.list(): { string }
	local out: { string } = {}
	for name, code in live do
		local bits: { string } = {}
		if code.volts then
			table.insert(bits, tostring(code.volts) .. " Volts")
		end
		for _, field in { "paints", "karts", "abilities", "modelSkins", "abilitySkins" } do
			local list = (code :: any)[field]
			if type(list) == "table" and #list > 0 then
				table.insert(bits, field .. ": " .. table.concat(list, ", "))
			end
		end
		for _, rental in (code :: any).rentals or {} do
			table.insert(bits, `rental: {rental.rarity or "any"} {rental.minutes}m`)
		end
		table.insert(out, string.format(
			"%s -> %s%s%s",
			name,
			#bits > 0 and table.concat(bits, " + ") or "(nothing)",
			code.expires and ("  expires " .. code.expires) or "",
			CodeConfig.isLive(code) and "" or "  [EXPIRED]"
		))
	end
	table.sort(out)
	return out
end

-- The JSON to paste into the config, built from whatever is live right now. A running server CANNOT
-- write a config -- they are read-only to the game, by design -- so adding a code is: copy this, edit
-- it, paste it into the `codes` key on Creator Hub (or Studio's File -> Open Configs). This exists so
-- that round trip starts from the real current value instead of from memory.
function CodeService.exportJson(): string
	local ok, encoded = pcall(function()
		return HttpService:JSONEncode(live)
	end)
	return if ok then encoded else "{}"
end

function CodeService:Init() end

function CodeService:Start()
	if not RunService:IsServer() then
		return
	end

	-- The shop's Codes section invokes this. Everything it can send is one string, and redeem() does
	-- every check including the per-player rate limit -- so this is only a transport.
	Network.getRemoteFunction(CodeConfig.Remote).OnServerInvoke = function(player: Player, input: any)
		return CodeService.redeem(player, input)
	end

	-- ConfigService is server-only and yields, so the snapshot is taken off the Start thread. Until it
	-- lands the built-ins are already live, so a code typed in the first second still works.
	rebuild(nil)
	if CodeConfig.UseLiveConfig then
		task.spawn(function()
			local ok, snap = pcall(function()
				return ConfigService:GetConfigAsync()
			end)
			if not ok or not snap then
				warn("[CodeService] no config snapshot; running on the built-in codes only:", snap)
				return
			end
			snapshot = snap
			CodeService.refresh()
			-- Pushed, not polled: the snapshot tells us when it has gone stale.
			if snap.UpdateAvailable then
				snap.UpdateAvailable:Connect(function()
					CodeService.refresh()
				end)
			end
		end)
	end

	Players.PlayerRemoving:Connect(function(player)
		lastAttempt[player.UserId] = nil
	end)
end

return CodeService
