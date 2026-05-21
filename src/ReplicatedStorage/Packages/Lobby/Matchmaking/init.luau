--!nonstrict
-- Lobby/Matchmaking: pad-based teleport. Stand on pad N seconds → reserve a
-- server → teleport everyone on the pad together.
--
-- Matchmaking.attach(padPart, {
--   placeId        = 0,                -- target Roblox place
--   countdownSecs  = 5,
--   minPlayers     = 1,
--   maxPlayers     = 8,
--   onCountdownTick = function(secsLeft, playersOnPad) ... end,
--   onTeleportStart = function(players) ... end,
-- })

local TeleportService = game:GetService("TeleportService")

local Zone   = require(script.Parent.Parent.Mech.Zone)
local Signal = require(script.Parent.Parent.Signal)

local Matchmaking = {}

function Matchmaking.attach(pad: BasePart, cfg)
	assert(cfg.placeId, "Matchmaking.attach: placeId required")
	local zone = Zone.new({ pad }, { pollHz = 4 })
	local state = {
		countdown = nil,    -- nil if not counting, else seconds left
		started = false,
	}
	local Started = Signal.new()

	local function reset() state.countdown = nil end

	local function tick()
		while state.countdown and state.countdown > 0 do
			local players = zone:players()
			if #players < (cfg.minPlayers or 1) then reset(); return end
			if cfg.onCountdownTick then cfg.onCountdownTick(state.countdown, players) end
			task.wait(1)
			if state.countdown then state.countdown -= 1 end
		end
		if not state.countdown then return end
		state.started = true
		local players = zone:players()
		if cfg.onTeleportStart then cfg.onTeleportStart(players) end
		local ok, code = pcall(function() return TeleportService:ReserveServer(cfg.placeId) end)
		if not ok then warn("[Matchmaking] reserve failed: " .. tostring(code)); reset(); state.started = false; return end
		local options = Instance.new("TeleportOptions")
		options.ReservedServerAccessCode = code
		TeleportService:TeleportAsync(cfg.placeId, players, options)
		Started:Fire(players)
		state.started = false
		reset()
	end

	zone.entered:Connect(function()
		if state.countdown == nil and not state.started then
			state.countdown = cfg.countdownSecs or 5
			task.spawn(tick)
		end
	end)
	zone.exited:Connect(function()
		if #zone:players() < (cfg.minPlayers or 1) then reset() end
	end)

	return { zone = zone, Started = Started, Destroy = function() zone:Destroy() end }
end

return Matchmaking
