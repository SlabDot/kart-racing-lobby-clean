--!nonstrict
-- World/NPC: registry-based spawner with per-NPC behavior tick. Each spawn
-- clones a registered template model, configures Humanoid stats, and attaches
-- one of three drivers: Wander, Patrol, Follow. A single shared 4 Hz tick
-- iterates every alive NPC instead of one Heartbeat connection per instance —
-- one timer, O(n) per slow tick, no per-frame work.
--
-- local NPC = require(Packages.World.NPC)
-- NPC.register("Zombie", {
--   model = workspace.Templates.Zombie,
--   speed = 8, health = 50,
--   behavior = "Wander",
--   patrolPoints = nil,
--   targetProvider = nil,
--   attackRange = 4,
--   onAttack = function(npc, target) end,
-- })
-- local npc = NPC.spawn("Zombie", spawnCFrame)
-- npc:setBehavior("Follow", { targetProvider = function() return ... end })
-- npc:Destroy()
-- NPC.aliveCount("Zombie") -> n

local RunService = game:GetService("RunService")

local Signal = require(script.Parent.Parent.Parent.Signal)
local Maid   = require(script.Parent.Parent.Parent.Maid)

local NPC = {}
NPC.Spawned = Signal.new()
NPC.Died    = Signal.new()

local registry: { [string]: any } = {}
local alive: { [string]: { any } } = {}

local TICK_HZ = 4

local NPCInstance = {}
NPCInstance.__index = NPCInstance

local function getRoot(model: Model): BasePart?
	return model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart
end

local function wanderTarget(root: BasePart): Vector3
	local r = 24
	local angle = math.random() * math.pi * 2
	return root.Position + Vector3.new(math.cos(angle) * r, 0, math.sin(angle) * r)
end

function NPCInstance:_step()
	if not self.model.Parent or not self.humanoid or self.humanoid.Health <= 0 then return end
	local root = getRoot(self.model); if not root then return end
	local kind = self._behavior

	if kind == "Wander" then
		if (os.clock() - self._lastDecision) > 4 then
			self._lastDecision = os.clock()
			self._target = wanderTarget(root)
		end
		if self._target then self.humanoid:MoveTo(self._target) end

	elseif kind == "Patrol" then
		local pts = self._patrolPoints or self.def.patrolPoints
		if pts and #pts > 0 then
			local target = pts[self._patrolIndex]
			local pos = typeof(target) == "Vector3" and target or (target.Position or target)
			if (root.Position - pos).Magnitude < 3 then
				self._patrolIndex = (self._patrolIndex % #pts) + 1
			end
			self.humanoid:MoveTo(pos)
		end

	elseif kind == "Follow" then
		local provider = self._targetProvider or self.def.targetProvider
		if provider then
			local target = provider()
			local tRoot
			if typeof(target) == "Instance" and target:IsA("Player") then
				tRoot = target.Character and target.Character:FindFirstChild("HumanoidRootPart")
			elseif typeof(target) == "Instance" then
				tRoot = target:FindFirstChild("HumanoidRootPart") or (target:IsA("BasePart") and target)
			end
			if tRoot and tRoot:IsA("BasePart") then
				local dist = (tRoot.Position - root.Position).Magnitude
				if dist <= (self.def.attackRange or 4) then
					if self.def.onAttack and (os.clock() - self._lastAttack) > 1 then
						self._lastAttack = os.clock()
						pcall(self.def.onAttack, self, target)
					end
				else
					self.humanoid:MoveTo(tRoot.Position)
				end
			end
		end
	end
end

function NPCInstance:setBehavior(kind: string, overrides)
	self._behavior = kind
	overrides = overrides or {}
	if overrides.patrolPoints then self._patrolPoints = overrides.patrolPoints; self._patrolIndex = 1 end
	if overrides.targetProvider then self._targetProvider = overrides.targetProvider end
	self._lastDecision = 0
end

function NPCInstance:Destroy()
	if self._destroyed then return end
	self._destroyed = true
	self._maid:Destroy()
	if self.model and self.model.Parent then self.model:Destroy() end
	local pool = alive[self.kind]
	if pool then
		for i, n in ipairs(pool) do
			if n == self then table.remove(pool, i); break end
		end
	end
	NPC.Died:Fire(self)
end

-- Shared low-frequency tick (lazy-started on first spawn)
local sharedConn: RBXScriptConnection? = nil
local sharedAccum = 0
local function ensureSharedTick()
	if sharedConn then return end
	sharedConn = RunService.Heartbeat:Connect(function(dt)
		sharedAccum += dt
		if sharedAccum < (1 / TICK_HZ) then return end
		sharedAccum = 0
		for _, pool in pairs(alive) do
			for _, n in ipairs(pool) do n:_step() end
		end
	end)
end

function NPC.register(kind: string, def)
	assert(def and def.model, "NPC.register requires def.model")
	registry[kind] = def
	alive[kind] = alive[kind] or {}
end

function NPC.spawn(kind: string, cframe: CFrame)
	local def = registry[kind]; assert(def, "NPC kind not registered: " .. tostring(kind))
	local model = def.model:Clone()
	model.Name = kind

	local humanoid = model:FindFirstChildOfClass("Humanoid") or Instance.new("Humanoid")
	humanoid.Parent = model
	humanoid.MaxHealth = def.health or 100
	humanoid.Health = humanoid.MaxHealth
	humanoid.WalkSpeed = def.speed or 8

	if model.PrimaryPart then model:PivotTo(cframe) else
		local root = getRoot(model)
		if root then root.CFrame = cframe end
	end
	model.Parent = workspace

	local self = setmetatable({
		kind            = kind,
		def             = def,
		model           = model,
		humanoid        = humanoid,
		_behavior       = def.behavior or "Wander",
		_patrolPoints   = def.patrolPoints,
		_patrolIndex    = 1,
		_targetProvider = def.targetProvider,
		_target         = nil,
		_lastDecision   = 0,
		_lastAttack     = 0,
		_maid           = Maid.new(),
	}, NPCInstance)

	self._maid:Give(humanoid.Died:Connect(function() self:Destroy() end))
	self._maid:Give(model.AncestryChanged:Connect(function(_, parent)
		if parent == nil then self:Destroy() end
	end))

	table.insert(alive[kind], self)
	ensureSharedTick()
	NPC.Spawned:Fire(self)
	return self
end

function NPC.aliveCount(kind: string): number
	return alive[kind] and #alive[kind] or 0
end

function NPC.Destroy()
	if sharedConn then sharedConn:Disconnect(); sharedConn = nil end
	for kind, pool in pairs(alive) do
		for i = #pool, 1, -1 do pool[i]:Destroy() end
	end
end

return NPC
