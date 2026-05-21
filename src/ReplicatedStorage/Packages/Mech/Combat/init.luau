--!nonstrict
-- Mech/Combat: server-authoritative damage, hitbox queries, knockback, and
-- status effects. Damage routes through Humanoid:TakeDamage and fires
-- Damaged/Killed signals. Status effects (Burn, Stun, Slow, ...) are stored
-- in a per-humanoid table and ticked from a single shared Heartbeat loop that
-- starts on the first active status and stops when none remain.
--
-- local Combat = require(Packages.Mech.Combat)
-- Combat.damage(targetHumanoid, 25, { source = attacker, kind = "melee" })
-- Combat.hitbox({
--   cframe = part.CFrame, size = Vector3.new(4, 4, 4),
--   filter = { attacker.Character },
--   onHit  = function(hum, hitPart) end,
--   repeats = 1, cooldownPerTarget = 0.5,
-- })
-- Combat.knockback(hrp, dir, 80, 0.25)
-- Combat.applyStatus(hum, "Burn", { duration = 5, tickRate = 0.5, tickDamage = 3 })
-- Combat.applyStatus(hum, "Slow", { duration = 3, walkSpeedMul = 0.5 })
-- Combat.removeStatus(hum, "Burn")
-- Combat.Damaged:Connect(function(target, amount, info) end)
-- Combat.Killed:Connect(function(target, killer) end)

local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Signal = require(script.Parent.Parent.Signal)

local Combat = {}
Combat.Damaged = Signal.new()
Combat.Killed = Signal.new()

local statuses = {}            -- [humanoid] = { [name] = { ... } }
local statusCount = 0
local tickConn: RBXScriptConnection? = nil

local function ensureRow(hum)
	if not statuses[hum] then statuses[hum] = {} end
end

local function startTickIfNeeded()
	if tickConn then return end
	tickConn = RunService.Heartbeat:Connect(function(dt)
		local now = os.clock()
		for hum, row in pairs(statuses) do
			if not hum.Parent or hum.Health <= 0 then
				for n in pairs(row) do Combat.removeStatus(hum, n) end
				statuses[hum] = nil
			else
				for name, s in pairs(row) do
					if s.tickRate and s.tickDamage and now >= s._nextTick then
						s._nextTick = now + s.tickRate
						Combat.damage(hum, s.tickDamage, { source = s.source, kind = name })
					end
					if now >= s._endTime then
						Combat.removeStatus(hum, name)
					end
				end
			end
		end
	end)
end

local function stopTickIfIdle()
	if statusCount <= 0 and tickConn then
		tickConn:Disconnect()
		tickConn = nil
		statusCount = 0
	end
end

function Combat.damage(humanoid: Humanoid, amount: number, info)
	if not humanoid or humanoid.Health <= 0 or amount <= 0 then return false end
	info = info or {}
	local before = humanoid.Health
	humanoid:TakeDamage(amount)
	Combat.Damaged:Fire(humanoid, amount, info)
	if before > 0 and humanoid.Health <= 0 then
		Combat.Killed:Fire(humanoid, info.source)
	end
	return true
end

function Combat.hitbox(opts)
	local size = opts.size or Vector3.new(4, 4, 4)
	local cframe = opts.cframe or CFrame.new()
	local filter = opts.filter or {}
	local onHit = opts.onHit or function() end
	local repeats = opts.repeats or 1
	local interval = opts.interval or 0.1
	local cooldownPerTarget = opts.cooldownPerTarget or 0
	local lastHit = {}    -- [humanoid] = os.clock()

	local params = OverlapParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = filter

	local function pulse()
		local parts = Workspace:GetPartBoundsInBox(cframe, size, params)
		local seen = {}
		for _, p in ipairs(parts) do
			local model = p:FindFirstAncestorOfClass("Model")
			local hum = model and model:FindFirstChildOfClass("Humanoid")
			if hum and not seen[hum] and hum.Health > 0 then
				seen[hum] = true
				local now = os.clock()
				if not lastHit[hum] or (now - lastHit[hum]) >= cooldownPerTarget then
					lastHit[hum] = now
					onHit(hum, p)
				end
			end
		end
	end

	if repeats <= 1 then
		pulse()
		return
	end
	task.spawn(function()
		for i = 1, repeats do
			pulse()
			if i < repeats then task.wait(interval) end
		end
	end)
end

function Combat.knockback(hrp: BasePart, direction: Vector3, magnitude: number, duration: number)
	if not hrp or not hrp.Parent then return end
	duration = duration or 0.2
	local dir = direction.Magnitude > 0 and direction.Unit or Vector3.new()
	local attach = Instance.new("Attachment")
	attach.Parent = hrp
	local lv = Instance.new("LinearVelocity")
	lv.Attachment0 = attach
	lv.MaxForce = math.huge
	lv.VectorVelocity = dir * magnitude
	lv.Parent = hrp
	task.delay(duration, function()
		if lv then lv:Destroy() end
		if attach then attach:Destroy() end
	end)
end

function Combat.applyStatus(humanoid: Humanoid, name: string, opts)
	if not humanoid or humanoid.Health <= 0 then return end
	opts = opts or {}
	ensureRow(humanoid)
	local row = statuses[humanoid]
	if row[name] then Combat.removeStatus(humanoid, name) end
	local now = os.clock()
	local s = {
		name = name,
		duration = opts.duration or 1,
		tickRate = opts.tickRate,
		tickDamage = opts.tickDamage,
		walkSpeedMul = opts.walkSpeedMul,
		source = opts.source,
		_startTime = now,
		_endTime = now + (opts.duration or 1),
		_nextTick = now + (opts.tickRate or math.huge),
	}
	row[name] = s
	statusCount += 1
	-- Apply immediate effects.
	if name == "Stun" then
		s._prevWalkSpeed = humanoid.WalkSpeed
		s._prevJumpPower = humanoid.JumpPower
		humanoid.WalkSpeed = 0
		humanoid.JumpPower = 0
	elseif s.walkSpeedMul then
		s._prevWalkSpeed = humanoid.WalkSpeed
		humanoid.WalkSpeed = humanoid.WalkSpeed * s.walkSpeedMul
	end
	startTickIfNeeded()
end

function Combat.removeStatus(humanoid: Humanoid, name: string)
	local row = statuses[humanoid]
	local s = row and row[name]
	if not s then return end
	if humanoid.Parent then
		if name == "Stun" then
			if s._prevWalkSpeed then humanoid.WalkSpeed = s._prevWalkSpeed end
			if s._prevJumpPower then humanoid.JumpPower = s._prevJumpPower end
		elseif s.walkSpeedMul and s._prevWalkSpeed then
			humanoid.WalkSpeed = s._prevWalkSpeed
		end
	end
	row[name] = nil
	statusCount -= 1
	if next(row) == nil then statuses[humanoid] = nil end
	stopTickIfIdle()
end

function Combat.hasStatus(humanoid: Humanoid, name: string): boolean
	local row = statuses[humanoid]
	return row ~= nil and row[name] ~= nil
end

return Combat
