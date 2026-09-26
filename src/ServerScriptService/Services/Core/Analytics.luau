--!strict
--@title: Analytics
--[[@description:
	Funnel / economy / custom telemetry. Sink-agnostic: call sites name a funnel and a step, this
	module decides where it goes (today: Roblox AnalyticsService). Steps and their numbers live in
	Config/AnalyticsConfig. See docs/analytics.md.

	API:
		Analytics.beginSession(player, funnel, id?): string  -- id given = adopt one from TeleportData
		Analytics.funnel(player, funnel, stepName, fields?)
		Analytics.onboarding(player, stepName, fields?)      -- self-gating, one-time per profile
		Analytics.economy(player, flow, currency, amount, endingBalance, transaction, sku?, fields?)
		Analytics.reward(player, kind, id, source)           -- a grant with no currency in it
		Analytics.resource(player, kind, id, delta, source)  -- ...and the holdings it moved
		Analytics.levelUp(player, scope, level, id?)         -- account or per-kart
		Analytics.custom(player, eventName, value?, fields?)
		Analytics.markTeleport(player)                      -- a departure that is a teleport, not a quit
		Analytics.matchPlayed(player)                       -- one race finished, counted per session

	Remotes:
		Telemetry (C->S) funnel, stepName, fields  -- UI-only steps, allowlisted by AnalyticsConfig
]]

local AnalyticsService = game:GetService("AnalyticsService")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config

local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local Zones = require(Shared.Zones)
local AnalyticsConfig = require(Config.AnalyticsConfig)
local CatalogKinds = require(Config.CatalogKinds)
local Log = require(ReplicatedStorage.Scripts.Log)
local Import = require(script:FindFirstAncestor("Services").Import)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)

-- Roblox only charts breakdowns on these keys, and only the first three exist. Read off the enum
-- rather than hardcoded so a rename upstream doesn't silently drop every custom field.
local FIELD_KEYS: { string } = {}
do
	local items = Enum.AnalyticsCustomFieldKeys:GetEnumItems()
	table.sort(items, function(a, b)
		return a.Value < b.Value
	end)
	for _, item in items do
		table.insert(FIELD_KEYS, item.Name)
	end
end

-- Events are rejected outside a published server, so sending is pointless in Studio. Printing keeps
-- the step order verifiable during development, which is the only place it CAN be verified.
local LIVE = not RunService:IsStudio()

local Analytics = {}

local DataService: any = nil
local ZoneService: any = nil

local sessions: { [Player]: { [string]: string } } = {}
local seen: { [Player]: { [string]: true } } = {}

-- Per-connection state behind the Session funnel + the SessionEnd event, all cleared on
-- PlayerRemoving. `stage` is the furthest Session step reached; it is what makes a departure
-- readable, since "left at CharacterSpawned" and "left after ScreenLifted" are opposite problems.
local joinedAt: { [Player]: number } = {}
local stage: { [Player]: string } = {}
local stageStep: { [Player]: number } = {}
local matchesPlayed: { [Player]: number } = {}
local teleporting: { [Player]: true } = {}

local function funnelOf(name: string): AnalyticsConfig.Funnel
	local funnel = AnalyticsConfig.Funnels[name]
	if not funnel then
		error(`[Analytics] no funnel named "{name}" in AnalyticsConfig`)
	end
	return funnel
end

local function stepOf(funnelName: string, stepName: string): number
	local step = AnalyticsConfig.stepNumber(funnelName, stepName)
	if not step then
		error(`[Analytics] funnel "{funnelName}" has no step named "{stepName}"`)
	end
	return step
end

-- Ordered values onto the CustomField0N keys Roblox charts on. Values are stringified and
-- length-capped: the 8000-unique-combination budget is experience-wide, so an unbounded value
-- (a score, a userId, a timestamp) burns it in a day.
local function packList(values: { any }, label: string): { [string]: string }?
	local packed: { [string]: string } = {}
	local any = false
	for index, value in values do
		local key = FIELD_KEYS[index]
		if key == nil or value == nil then
			continue
		end
		local text = tostring(value)
		if #text > AnalyticsConfig.MaxFieldLength then
			warn(`[Analytics] dropped custom field {index} on {label}: value too long to be a dimension`)
			continue
		end
		packed[key] = text
		any = true
	end
	return if any then packed else nil
end

-- Funnel fields are named at the call site and ordered by AnalyticsConfig.Fields, so a funnel's
-- breakdown axes stay stable no matter which call site supplied them.
local function pack(funnelName: string, fields: { [string]: any }?): { [string]: string }?
	if not fields then
		return nil
	end
	local order = AnalyticsConfig.Fields[funnelName]
	if not order then
		return nil
	end
	local values = {}
	for index, fieldName in order do
		values[index] = fields[fieldName]
	end
	return packList(values, funnelName)
end

local function markSeen(player: Player, key: string): boolean
	local set = seen[player]
	if not set then
		set = {}
		seen[player] = set
	end
	if set[key] then
		return false
	end
	set[key] = true
	return true
end

function Analytics.beginSession(player: Player, funnelName: string, id: string?): string
	funnelOf(funnelName)
	local sessionId = id or HttpService:GenerateGUID(false)
	local perPlayer = sessions[player]
	if not perPlayer then
		perPlayer = {}
		sessions[player] = perPlayer
	end
	perPlayer[funnelName] = sessionId
	return sessionId
end

function Analytics.sessionId(player: Player, funnelName: string): string?
	local perPlayer = sessions[player]
	return if perPlayer then perPlayer[funnelName] else nil
end

-- A recurring funnel step. Step 1 opens a session implicitly; a later step with no session is
-- dropped, because without one Roblox would fold it into whatever session came before.
function Analytics.funnel(player: Player, funnelName: string, stepName: string, fields: { [string]: any }?)
	local funnel = funnelOf(funnelName)
	if funnel.kind == "onboarding" then
		error(`[Analytics] "{funnelName}" is a one-time funnel -- use Analytics.onboarding`)
	end
	local step = stepOf(funnelName, stepName)

	-- The Session ladder's high-water mark is recorded HERE and not at the call sites, because one of
	-- its steps (ScreenLifted) arrives over the client remote and lands in this function only.
	if funnelName == "Session" and step > (stageStep[player] or 0) then
		stageStep[player], stage[player] = step, stepName
	end

	local sessionId = Analytics.sessionId(player, funnelName)
	if step == 1 then
		sessionId = Analytics.beginSession(player, funnelName)
	elseif not sessionId then
		return
	end

	-- Roblox discards a repeated step but still charges it against the rate limit.
	if not markSeen(player, `{funnelName}|{sessionId}|{step}`) then
		return
	end

	local packed = pack(funnelName, fields)
	if not LIVE then
		Log.print(`[Analytics] {funnelName} {step}/{#funnel.steps} {stepName} ({player.Name})`)
		return
	end
	pcall(function()
		AnalyticsService:LogFunnelStepEvent(player, funnelName, sessionId :: string, step, stepName, packed)
	end)
end

-- One-time funnel. Gated on the profile's high-water mark so a returning player's every join does
-- not re-send six steps Roblox is only going to discard.
function Analytics.onboarding(player: Player, stepName: string, fields: { [string]: any }?)
	local step = stepOf("Onboarding", stepName)
	-- No profile yet means no high-water mark to write, so the step would re-send on every future
	-- join. Dropping it costs nothing: Roblox auto-completes earlier steps when a later one lands.
	if not DataService or not DataService:GetProfile(player) then
		return
	end
	local reached = tonumber(DataService:Get(player, { "Onboarding", "Step" })) or 0
	if reached >= step then
		return
	end
	DataService:Set(player, { "Onboarding", "Step" }, step)

	local packed = pack("Onboarding", fields)
	if not LIVE then
		Log.print(`[Analytics] Onboarding {step} {stepName} ({player.Name})`)
		return
	end
	pcall(function()
		AnalyticsService:LogOnboardingFunnelStepEvent(player, step, stepName, packed)
	end)
end

-- Standing on a pad or holding a Play ticket: the same step either way, and it opens the Match session.
function Analytics.queued(player: Player)
	Analytics.onboarding(player, "FirstQueue")
	Analytics.funnel(player, "Match", "Queued", { device = deviceOf(player) })
end

function Analytics.economy(
	player: Player,
	flow: string,
	currency: string,
	amount: number,
	endingBalance: number,
	transaction: string,
	sku: string?,
	fields: { any }?
)
	if amount == 0 then
		return
	end
	local flowType = if flow == AnalyticsConfig.Flow.Sink
		then Enum.AnalyticsEconomyFlowType.Sink
		else Enum.AnalyticsEconomyFlowType.Source

	if not LIVE then
		Log.print(`[Analytics] economy {flow} {math.abs(amount)} {currency} {transaction} ({player.Name})`)
		return
	end
	local packed = if fields then packList(fields, transaction) else nil
	pcall(function()
		AnalyticsService:LogEconomyEvent(
			player,
			flowType,
			currency,
			math.abs(amount),
			math.max(0, endingBalance),
			transaction,
			sku or transaction,
			packed
		)
	end)
end

function Analytics.custom(player: Player, eventName: string, value: number?, fields: { any }?)
	if not LIVE then
		Log.print(`[Analytics] custom {eventName}={value or 1} ({player.Name})`)
		return
	end
	local packed = if fields then packList(fields, eventName) else nil
	pcall(function()
		AnalyticsService:LogCustomEvent(player, eventName, value or 1, packed)
	end)
end

-- Convenience for the Volts sinks: they all read the balance, deduct, then want to log the new one.
-- Every sink funnels through here, which also makes it the one honest place to credit the "spend"
-- daily quest — a hook at each buy path would silently miss the next sink someone adds. Required
-- lazily because QuestService requires this module at the top.
function Analytics.spentVolts(player: Player, amount: number, transaction: string, sku: string?, fields: { any }?)
	if amount > 0 and not AnalyticsConfig.UncreditedTransactions[transaction] then
		Import("QuestService").AddProgress(player, "spend", amount)
	end
	local balance = if DataService then tonumber(DataService:Get(player, "Coins")) or 0 else 0
	Analytics.economy(player, AnalyticsConfig.Flow.Sink, AnalyticsConfig.CURRENCY_SOFT, amount, balance, transaction, sku, fields)
end

-- Same deal for the sources and the "earn" quest, minus AnalyticsConfig.UncreditedTransactions --
-- Volts the player didn't work for must not move a daily.
function Analytics.earnedVolts(player: Player, amount: number, transaction: string, sku: string?, fields: { any }?)
	if amount > 0 and not AnalyticsConfig.UncreditedTransactions[transaction] then
		Import("QuestService").AddProgress(player, "earn", amount)
	end
	local balance = if DataService then tonumber(DataService:Get(player, "Coins")) or 0 else 0
	Analytics.economy(player, AnalyticsConfig.Flow.Source, AnalyticsConfig.CURRENCY_SOFT, amount, balance, transaction, sku, fields)
end

-- A grant that moves no currency: crate drops, admin grants, and the item half of a purchase (the
-- Volts half is already an economy event). Kind and source come from AnalyticsConfig's closed sets.
--
-- Also reports the HOLDINGS it moved, because this is the one call every grant path already makes.
-- Hooking it here rather than at each call site is deliberate: the grant functions are spread over
-- three services and the doc's own warning is that a new path forgets things -- a path that forgets
-- this one would go on selling an item that never appears in the economy.
--
-- EVERY CALLER MUST FIRE THIS AFTER THE OWNERSHIP WRITE, since the balance is read back off the
-- profile. The three Volts buy paths in KartShopService used to log before theirs and were moved.
function Analytics.reward(player: Player, kind: string, id: string, source: string)
	Analytics.custom(player, "Reward", 1, { kind, id, source })
	Analytics.resource(player, kind, id, 1, source)
end

-- The same grant as HOLDINGS. `reward` above counts the event; this reports the stock it moved, so
-- the Economy dashboard's average-balance chart answers "how many karts does a player own, payers
-- vs non-payers" and its sources-and-sinks table ranks the individual ids against each other.
--
-- The resource is the KIND's, not the item's -- Roblox charts five currencies-or-resources, so a
-- kart and its skins report as one and an ability and its skins as another (CatalogKinds.Resource).
-- The item id rides as the SKU, which is where the per-item breakdown actually lives.
--
-- `source` doubles as the transaction type: it is already the closed "where did this come from"
-- vocabulary (RewardSource), and a custom transaction name is charted the same as a built-in one.
-- A negative delta is a revoke, which must log a Sink or every later balance reads high.
function Analytics.resource(player: Player, kind: string, id: string, delta: number, source: string)
	local resource = CatalogKinds.Resource[kind]
	if not resource or delta == 0 then
		return
	end
	local DataService = Import("DataService")
	if not (DataService and DataService:GetProfile(player)) then
		return
	end
	local held = 0
	for _, field in CatalogKinds.resourceFields(resource) do
		local owned = DataService:Get(player, field)
		held += if type(owned) == "table" then #owned else 0
	end
	local flow = if delta > 0 then AnalyticsConfig.Flow.Source else AnalyticsConfig.Flow.Sink
	Analytics.economy(player, flow, resource, delta, held, source, id)
end

-- Logged on every level gained, not only the ones that pay Volts -- the payout is configurable and
-- one payout path doesn't have it, so progression would otherwise be invisible there. The two scopes
-- are separate events and separate quest stats: an account level and a kart level cost different work
-- and one chart summing both is what made "level 7" read as 14.
function Analytics.levelUp(player: Player, scope: string, level: number, id: string?)
	local kart = scope == AnalyticsConfig.LevelScope.Kart
	Import("QuestService").AddProgress(player, if kart then "levels" else "playerlevels", 1)
	Analytics.custom(player, if kart then "KartLevelUp" else "LevelUp", level, { scope, id } :: { any })
end

local function onClientStep(player: Player, funnelName: any, stepName: any, fields: any)
	if typeof(funnelName) ~= "string" or typeof(stepName) ~= "string" then
		return
	end
	local allowed = AnalyticsConfig.ClientSteps[funnelName]
	if not allowed or not allowed[stepName] then
		return
	end

	local clean: { [string]: any }? = nil
	if typeof(fields) == "table" then
		clean = {}
		for key, value in fields do
			if typeof(key) == "string" and (typeof(value) == "string" or typeof(value) == "number") then
				(clean :: any)[key] = value
			end
		end
	end
	Analytics.funnel(player, funnelName, stepName, clean)
end

local function deviceOf(player: Player): string
	local device = player:GetAttribute("DeviceType")
	return if typeof(device) == "string" then device else "unknown"
end

-- A player the server is SENDING somewhere — a match server, the tutorial hub, back home from one.
-- They have not left the experience, so their departure must not be counted as one: without this the
-- queue reads as the biggest exit in the game. Called at every server-issued teleport.
function Analytics.markTeleport(player: Player)
	teleporting[player] = true
end

-- The mark has to be undone when the teleport FAILS, or a player who stayed put keeps it for the rest
-- of the session and their real quit is silently dropped — the one departure most worth seeing, since
-- a failed teleport is a good reason to leave.
function Analytics.clearTeleport(player: Player)
	teleporting[player] = nil
end

-- Bumped next to the Races increment in Match.payout. Per SESSION on purpose: the profile already
-- holds the lifetime count, and the thing no lifetime counter can answer is how many races a single
-- sitting is worth.
function Analytics.matchPlayed(player: Player)
	matchesPlayed[player] = (matchesPlayed[player] or 0) + 1
end

-- The last Session step: reaching it means the boot is done and `stage` is saturated from here on.
local BOOTED = AnalyticsConfig.Funnels.Session.steps[#AnalyticsConfig.Funnels.Session.steps]

-- WHERE they were when they went, for a player already through the boot. Read at PlayerRemoving off
-- state other services own -- the zone attribute and, in a match, that match's live phase -- so this
-- needs no call site anywhere and cannot fall behind the thing it reports.
--
-- Public because WatchDog prints the same answer on its leave line, and two surfaces describing one
-- departure must not be able to disagree about it. It reads live player state and no table of ours, so
-- a caller on another PlayerRemoving handler gets the right answer whichever of us runs first.
function Analytics.leavePlace(player: Player): string
	local zone = player:GetAttribute(Zones.ATTR)
	local phase: string? = nil
	if zone == Zones.Zone.Match then
		-- A match this server has already torn down is not an error, it is just a player with no phase.
		local ok, match = pcall(function()
			return Import("MatchManager"):MatchOf(player)
		end)
		if ok and type(match) == "table" and type(match.phase) == "string" then
			phase = match.phase
		end
	end
	return AnalyticsConfig.leavePlace(if typeof(zone) == "string" then zone else nil, phase)
end

-- Leaving is an EVENT, not a Session step, and it cannot be one: Roblox auto-completes every earlier
-- step when a later one lands, so a "Left" step would backfill the whole boot ladder for exactly the
-- players who quit DURING the boot — erasing the drop-off the funnel exists to measure. The stage
-- they got to says the same thing without lying about the steps.
-- Value is whole minutes connected, so the dashboard's average IS the average session length.
local function logSessionEnd(player: Player)
	if teleporting[player] then
		return
	end
	local started = joinedAt[player]
	local minutes = if started then math.floor((os.clock() - started) / 60) else 0
	local reached = stage[player] or AnalyticsConfig.SESSION_STAGE_NONE
	Analytics.custom(player, "SessionEnd", minutes, {
		if reached == BOOTED then Analytics.leavePlace(player) else reached,
		AnalyticsConfig.countBucket(matchesPlayed[player] or 0),
		deviceOf(player),
	})
end

-- The steps that fall straight out of state this service can already see, hooked here rather than
-- sprinkled through the services that own that state -- none of them would otherwise mention
-- analytics at all.
local function bindLifecycle(player: Player)
	joinedAt[player] = os.clock()
	Analytics.funnel(player, "Session", "Joined")

	PlayerConns.track(player, player.CharacterAdded:Connect(function()
		Analytics.onboarding(player, "LobbySpawn")
		Analytics.funnel(player, "Session", "CharacterSpawned")
	end))
	if player.Character then
		Analytics.onboarding(player, "LobbySpawn")
		Analytics.funnel(player, "Session", "CharacterSpawned")
	end

	-- The showroom, not the zone: the garage is also reachable from training, where Training
	-- outranks Garage and the zone never changes (docs/zones-and-transitions.md).
	PlayerConns.track(player, player:GetAttributeChangedSignal(Zones.GARAGE_ATTR):Connect(function()
		if player:GetAttribute(Zones.GARAGE_ATTR) == true then
			Analytics.funnel(player, "Garage", "GarageOpened")
			-- The garage IS a shop: without this its kart / skin / ability buys land on step 3 of a
			-- Purchase funnel that never opened, and get dropped for having no session.
			Analytics.funnel(player, "Purchase", "ShopOpened")
		end
	end))
end

function Analytics:Init()
	DataService = Import("DataService")
	ZoneService = Import("ZoneService")
	Network.getRemoteEvent("Telemetry")
end

function Analytics:Start()
	local clientLimit = RateLimit.New(AnalyticsConfig.ClientReportRate)
	Network.OnServerEvent("Telemetry"):Connect(function(player, funnelName, stepName, fields)
		if not clientLimit:CheckRate(player) then
			return
		end
		onClientStep(player, funnelName, stepName, fields)
	end)

	for _, p in Players:GetPlayers() do
		bindLifecycle(p)
	end
	Players.PlayerAdded:Connect(bindLifecycle)

	-- Both here: "Joined" is only reportable once there is a profile to record it on, and that is
	-- exactly what ProfileLoaded means.
	DataService.ProfileLoaded:Connect(function(player: Player)
		Analytics.onboarding(player, "Joined", { device = deviceOf(player) })
		Analytics.onboarding(player, "ProfileLoaded")
		Analytics.funnel(player, "Session", "ProfileLoaded")
	end)

	ZoneService.Changed:Connect(function(player: Player, zone: string)
		if zone == Zones.Zone.Queue then
			Analytics.queued(player)
		elseif zone == Zones.Zone.Match then
			-- The tutorial race is the first match; the first one after it is the second.
			local secondRace = DataService:Get(player, { "Tutorial", "Completed" }) == true
			Analytics.onboarding(player, if secondRace then "SecondMatchJoin" else "FirstMatchJoin")
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		logSessionEnd(player) -- before the clear: it reads every table below
		sessions[player] = nil
		seen[player] = nil
		joinedAt[player] = nil
		stage[player] = nil
		stageStep[player] = nil
		matchesPlayed[player] = nil
		teleporting[player] = nil
	end)
end

return Analytics
