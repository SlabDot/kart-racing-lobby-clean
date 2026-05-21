--!nonstrict
-- Mech/Cooldown: per-key cooldown manager built on os.clock() snapshots.
-- No timers / task.delay — a single Heartbeat connection (shared per-instance)
-- scans pending keys and fires Ready as each one elapses. The connection only
-- runs while keys are pending: it spins up on the first :start and tears
-- itself down once all keys are ready, so idle instances cost zero per-frame.
--
-- local cd = Cooldown.new()
-- cd:start("dash", 1.5)              -- begin a 1.5s cooldown
-- cd:ready("dash")                    -- bool
-- cd:remaining("dash")                -- seconds (0 if ready)
-- cd:reset("dash")                    -- clear without firing Ready
-- cd.Ready:Connect(function(key) end) -- fires when a key elapses
-- cd:Destroy()

local RunService = game:GetService("RunService")

local Signal = require(script.Parent.Parent.Signal)

local Cooldown = {}
Cooldown.__index = Cooldown

function Cooldown.new()
	return setmetatable({
		_ends = {},          -- [key] = endTime (os.clock seconds)
		_pending = 0,        -- how many keys are still cooling
		_conn = nil,
		Ready = Signal.new(),
	}, Cooldown)
end

local function startLoop(self)
	if self._conn then return end
	self._conn = RunService.Heartbeat:Connect(function()
		if self._pending <= 0 then return end
		local now = os.clock()
		for key, endTime in pairs(self._ends) do
			if now >= endTime then
				self._ends[key] = nil
				self._pending -= 1
				self.Ready:Fire(key)
			end
		end
		if self._pending <= 0 and self._conn then
			self._conn:Disconnect()
			self._conn = nil
		end
	end)
end

function Cooldown:start(key: string, seconds: number)
	if seconds <= 0 then
		self._ends[key] = nil
		self.Ready:Fire(key)
		return
	end
	local existing = self._ends[key]
	self._ends[key] = os.clock() + seconds
	if not existing then self._pending += 1 end
	startLoop(self)
end

function Cooldown:ready(key: string): boolean
	local endTime = self._ends[key]
	return endTime == nil or os.clock() >= endTime
end

function Cooldown:remaining(key: string): number
	local endTime = self._ends[key]
	if not endTime then return 0 end
	local r = endTime - os.clock()
	return r > 0 and r or 0
end

function Cooldown:reset(key: string)
	if self._ends[key] ~= nil then
		self._ends[key] = nil
		self._pending -= 1
		if self._pending <= 0 and self._conn then
			self._conn:Disconnect()
			self._conn = nil
		end
	end
end

function Cooldown:resetAll()
	self._ends = {}
	self._pending = 0
	if self._conn then
		self._conn:Disconnect()
		self._conn = nil
	end
end

function Cooldown:keys(): { string }
	local out = {}
	for k in pairs(self._ends) do table.insert(out, k) end
	return out
end

function Cooldown:Destroy()
	self:resetAll()
	self.Ready:DisconnectAll()
end

return Cooldown
