--!strict
--[[
MAD STUDIO

-[RateLimit]---------------------------------------
	Can be used to prevent RemoteEvent spamming; Player references are automatically removed as they leave
	
	Functions:
	
		RateLimit.New(rate, is_full_wait) --> [RateLimit]
			rate           [number] -- Events per second allowed; Excessive events are dropped
			is_full_wait   [bool] -- (Optional) If set to true, allows the next event to happen after the full rate period has passed
			
	Methods [RateLimit]:
	
		RateLimit:CheckRate(source) --> is_to_be_processed [bool] -- Whether event should be processed
			source   [any]
			
		RateLimit:CleanSource(source) -- Forgets about the source - must be called for any object that
			has been passed to RateLimit:CheckRate() after that object is no longer going to be used;
			Does not have to be called for Player instances!
			
		RateLimit:Cleanup() -- Forgets all sources
		
		RateLimit:Destroy() -- Make the RateLimit module forget about this RateLimit object
	
--]]

----- Private -----

local Players = game:GetService("Players")

local PlayerReference: { [Player]: true } = {}
local RateLimits: { [any]: true } = {}

----- Public -----

local RateLimit = {}
RateLimit.__index = RateLimit

type State = {
	sources: { [any]: number },
	rate_period: number,
	is_full_wait: boolean,
	label: string,
	rate: number,
	drops: { [any]: number },
	next_report: number,
}

export type RateLimit = {
	CheckRate: (self: RateLimit, source: any) -> boolean,
	CleanSource: (self: RateLimit, source: any) -> (),
	Cleanup: (self: RateLimit) -> (),
	Destroy: (self: RateLimit) -> (),
}

-- A drop is silent by design -- the remote handler just returns -- so a limiter set too tight reads
-- exactly like a broken feature: the button does nothing, no error, no line in Output. Report drops,
-- but AGGREGATED: the whole point of a limiter is that it fires a lot, and one warn per drop would be
-- the spam it exists to stop. `label` names the limiter in that report; it defaults to the script that
-- created it, which is usually enough to find the row.
local DROP_REPORT_PERIOD = 10

function RateLimit.New(rate: number, is_full_wait: boolean?, label: string?): RateLimit
	if rate <= 0 then
		error("[RateLimit]: Invalid rate")
	end

	local state: State = {
		sources = {},
		rate_period = 1 / rate,
		is_full_wait = is_full_wait == true,
		label = label or debug.info(2, "s") or "?",
		rate = rate,
		drops = {}, -- [source] = count since the last report
		next_report = 0,
	}
	setmetatable(state, RateLimit)
	RateLimits[state] = true
	return (state :: any) :: RateLimit
end

local function reportDrop(self: State, source: any)
	local drops = self.drops
	drops[source] = (drops[source] or 0) + 1
	local now = os.clock()
	if now < self.next_report then
		return
	end
	self.next_report = now + DROP_REPORT_PERIOD
	for src, n in drops do
		local who = if typeof(src) == "Instance" then src.Name else tostring(src)
		warn(`[RateLimit] {self.label} ({self.rate}/s): dropped {n} call(s) from {who} in the last {DROP_REPORT_PERIOD}s`)
	end
	table.clear(drops)
end

function RateLimit.CheckRate(self: State, source: any): boolean --> is_to_be_processed [bool] -- Whether event should be processed
	
	local sources = self.sources
	local os_clock = os.clock()
	
	local key: any = if source == nil then "nil" else source
	
	local rate_time: number? = sources[key]
	
	if rate_time ~= nil then
		if self.is_full_wait ~= true then
			rate_time = math.max(os_clock, rate_time + self.rate_period)
			if rate_time - os_clock < 1 then
				sources[key] = rate_time
				return true
			else
				reportDrop(self, key)
				return false
			end
		else
			if rate_time <= os_clock then
				sources[key] = os_clock + self.rate_period
				return true
			else
				reportDrop(self, key)
				return false
			end
		end
	else
		-- Preventing from remembering players that already left:
		local player: Player? = if typeof(key) == "Instance" and (key :: Instance):IsA("Player") then key :: any else nil
		if player and PlayerReference[player] == nil then
			-- A player still in the game but missing from PlayerReference is rejected here on EVERY
			-- gated remote, permanently — a total input blackhole that used to produce no output at all.
			if player.Parent ~= nil then
				warn(`[RateLimit] {player.Name} is not in PlayerReference — every rate-limited remote from them is being dropped`)
			end
			return false
		end
		sources[key] = os_clock + self.rate_period
		return true
	end
	
end

function RateLimit.CleanSource(self: State, source: any) -- Forgets about the source - must be called for any object that
	self.sources[source] = nil
end

function RateLimit.Cleanup(self: State) -- Forgets all sources
	self.sources = {}
end

function RateLimit.Destroy(self: State) -- Make the RateLimit module forget about this RateLimit object
	RateLimits[self] = nil
end

----- Init -----

for _, player in ipairs(Players:GetPlayers()) do
	PlayerReference[player] = true
end

Players.PlayerAdded:Connect(function(player)
	PlayerReference[player] = true
end)

Players.PlayerRemoving:Connect(function(player)
	PlayerReference[player] = nil
	-- Automatic player reference cleanup:
	for rate_limit in pairs(RateLimits) do
		rate_limit.sources[player] = nil
	end
end)

return RateLimit