--!nonstrict
-- Mech/AntiCheat: server-side Heartbeat poll of HumanoidRootPart positions.
-- Flags excessive speed, jump height, and teleports. Flags don't auto-kick —
-- caller decides via the Flagged Signal (treat flags as suggestions, log them,
-- escalate after N within a window, etc).
--
-- local AC = require(Packages.Mech.AntiCheat)
-- AC.start({
--   maxSpeed       = 30,
--   maxJumpHeight  = 20,
--   teleportDelta  = 50,
-- })
-- AC.Flagged:Connect(function(player, kind, evidence) end)
-- AC.whitelist(player, "speed", 60)     -- raise threshold per player
-- AC.kick(player, "speed hacks")        -- convenience
-- AC.stop()

local Players    = game:GetService("Players")
local RunService = game:GetService("RunService")

local Signal = require(script.Parent.Parent.Signal)
local Maid   = require(script.Parent.Parent.Maid)

local AntiCheat = {}

local _cfg = {
	maxSpeed       = 30,
	maxJumpHeight  = 20,
	teleportDelta  = 50,
}

local _maid
local _started   = false
local _last      = {}    -- [player] = { pos = Vector3, t = number, groundY = number }
local _whitelist = {}    -- [player] = { [kind] = override }

AntiCheat.Flagged = Signal.new()

local function thresholdFor(player, kind, default)
	local wl = _whitelist[player]
	if wl and wl[kind] then return wl[kind] end
	return default
end

local function getRoot(player)
	local char = player.Character
	return char and char:FindFirstChild("HumanoidRootPart")
end

local function step(dt)
	for _, player in ipairs(Players:GetPlayers()) do
		local root = getRoot(player)
		if not root then _last[player] = nil; continue end
		local pos = root.Position
		local now = os.clock()
		local prev = _last[player]
		if not prev then
			_last[player] = { pos = pos, t = now, groundY = pos.Y }
			continue
		end
		local elapsed = now - prev.t
		if elapsed > 0 then
			local delta = pos - prev.pos
			local horiz = Vector3.new(delta.X, 0, delta.Z).Magnitude
			local speed = horiz / elapsed

			-- teleport: single-tick jump in distance (any axis).
			local teleThresh = thresholdFor(player, "teleport", _cfg.teleportDelta)
			if delta.Magnitude > teleThresh then
				AntiCheat.Flagged:Fire(player, "teleport", { delta = delta.Magnitude, dt = elapsed })
			end

			-- speed: sustained horizontal velocity above threshold.
			local speedThresh = thresholdFor(player, "speed", _cfg.maxSpeed)
			if speed > speedThresh then
				AntiCheat.Flagged:Fire(player, "speed", { speed = speed, threshold = speedThresh })
			end

			-- jump height: Y above last grounded baseline.
			local jumpThresh = thresholdFor(player, "jump", _cfg.maxJumpHeight)
			local char = player.Character
			local hum = char and char:FindFirstChildWhichIsA("Humanoid")
			local state = hum and hum:GetState()
			if state == Enum.HumanoidStateType.Landed or state == Enum.HumanoidStateType.Running then
				prev.groundY = pos.Y
			elseif (pos.Y - prev.groundY) > jumpThresh then
				AntiCheat.Flagged:Fire(player, "jump", { height = pos.Y - prev.groundY, threshold = jumpThresh })
			end
		end
		prev.pos = pos
		prev.t   = now
	end
end

function AntiCheat.start(cfg)
	if _started then return end
	_started = true
	if cfg then for k, v in pairs(cfg) do _cfg[k] = v end end
	_maid = Maid.new()
	_maid:Give(RunService.Heartbeat:Connect(step))
	_maid:Give(Players.PlayerRemoving:Connect(function(p)
		_last[p]      = nil
		_whitelist[p] = nil
	end))
end

function AntiCheat.stop()
	if not _started then return end
	_started = false
	if _maid then _maid:Destroy(); _maid = nil end
	_last      = {}
	_whitelist = {}
end

function AntiCheat.whitelist(player: Player, kind: string, value: number)
	_whitelist[player] = _whitelist[player] or {}
	_whitelist[player][kind] = value
end

function AntiCheat.kick(player: Player, reason: string?)
	player:Kick(reason or "kicked by Mech/AntiCheat")
end

return AntiCheat
