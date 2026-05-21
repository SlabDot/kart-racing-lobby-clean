--!nonstrict
-- Motion: tween/spring/sequence/loop with automatic cancellation when the
-- target Instance is destroyed. Returns Promises so callers can chain naturally
-- instead of waiting on .Completed.
--
-- Motion.tween(inst, {Size = UDim2.fromScale(1,1)}, {0.3, "Quint", "Out"})
--   :andThen(function() ... end)
--
-- Motion.spring(inst, {Position = ...}, { damping = 1, frequency = 4 })
-- Motion.sequence({ a, b, c })   -- run in order
-- Motion.parallel({ a, b, c })   -- run together
-- Motion.loop(function(dt) ... end, { binding = "Heartbeat", parent = inst })
-- Motion.cancel(handle)           -- early stop

local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Promise = require(script.Parent.Promise)
local Spring  = require(script.Parent.Spring)

local Motion = {}

local function buildInfo(info): TweenInfo
	-- Accepts TweenInfo, number (duration only), or table {duration, style, direction, repeats, reverses, delay}
	if typeof(info) == "TweenInfo" then return info end
	if type(info) == "number" then return TweenInfo.new(info) end
	if type(info) == "table" then
		local duration   = info[1] or info.duration or 0.3
		local style      = Enum.EasingStyle[info[2] or info.style or "Quint"]
		local direction  = Enum.EasingDirection[info[3] or info.direction or "Out"]
		local repeats    = info[4] or info.repeats or 0
		local reverses   = info[5] or info.reverses or false
		local delaySecs  = info[6] or info.delay or 0
		return TweenInfo.new(duration, style, direction, repeats, reverses, delaySecs)
	end
	return TweenInfo.new(0.3)
end

local function linkLifetime(promise, inst: Instance, onCleanup: () -> ())
	local conn
	conn = inst.AncestryChanged:Connect(function(_, parent)
		if parent == nil then
			conn:Disconnect()
			pcall(onCleanup)
			promise:cancel()
		end
	end)
	promise:finally(function()
		if conn then conn:Disconnect() end
	end)
end

function Motion.tween(inst: Instance, props: { [string]: any }, info: any?)
	local tweenInfo = buildInfo(info)
	local tween = TweenService:Create(inst, tweenInfo, props)
	local p = Promise.new(function(resolve, reject)
		local conn
		conn = tween.Completed:Connect(function(state)
			conn:Disconnect()
			if state == Enum.PlaybackState.Completed then
				resolve(inst)
			else
				reject(state)
			end
		end)
		tween:Play()
	end)
	p:onCancel(function()
		tween:Cancel()
		tween:Destroy()
	end)
	linkLifetime(p, inst, function() tween:Cancel(); tween:Destroy() end)
	return p
end

function Motion.spring(inst: Instance, props: { [string]: number }, cfg)
	cfg = cfg or {}
	local damping   = cfg.damping or 1
	local frequency = cfg.frequency or 4
	local epsilon   = cfg.epsilon or 1e-3
	local binding   = cfg.binding or "Heartbeat"

	local springs = {}
	for k, target in pairs(props) do
		springs[k] = Spring.new({ p = inst[k], t = target, d = damping, f = frequency })
	end

	local conn
	local p = Promise.new(function(resolve)
		conn = RunService[binding]:Connect(function(dt)
			local allSettled = true
			for k, s in pairs(springs) do
				s:step(dt)
				inst[k] = s.p
				if not s:settled(epsilon) then allSettled = false end
			end
			if allSettled then
				for k, s in pairs(springs) do inst[k] = s.t end
				conn:Disconnect()
				resolve(inst)
			end
		end)
	end)
	p:onCancel(function() if conn then conn:Disconnect() end end)
	linkLifetime(p, inst, function() if conn then conn:Disconnect() end end)
	return p
end

function Motion.sequence(promises)
	return Promise.new(function(resolve, reject)
		local i = 0
		local function next()
			i += 1
			if i > #promises then resolve(); return end
			local item = promises[i]
			-- Items may be promises OR thunks returning promises (lazy).
			local p = type(item) == "function" and item() or item
			p:andThen(next, reject)
		end
		next()
	end)
end

function Motion.parallel(promises)
	return Promise.all(promises)
end

function Motion.delay(seconds: number) return Promise.delay(seconds) end

function Motion.loop(fn: (dt: number) -> (), opts)
	opts = opts or {}
	local binding = opts.binding or "Heartbeat"
	local parent  = opts.parent
	local conn
	conn = RunService[binding]:Connect(fn)
	if parent then
		parent.AncestryChanged:Connect(function(_, p)
			if p == nil and conn then conn:Disconnect(); conn = nil end
		end)
	end
	return {
		stop = function() if conn then conn:Disconnect(); conn = nil end end,
		Destroy = function() if conn then conn:Disconnect(); conn = nil end end,
	}
end

function Motion.cancel(handle)
	if handle == nil then return end
	if type(handle.cancel) == "function" then handle:cancel()
	elseif type(handle.stop) == "function" then handle:stop()
	elseif type(handle.Destroy) == "function" then handle:Destroy()
	end
end

return Motion
