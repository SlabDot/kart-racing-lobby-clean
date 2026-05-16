--[[
	UnitAnim — procedural CFrame animations for board troops.

	Animation kinds:
	  "win"    / "lose"    — post-combat celebration / defeat
	  "attack" / "cast"    — played during combat (fire-and-forget)
	  "hit"                — brief stagger when taking a hit
	  "idle"               — looping idle bob (call UnitAnim.StartIdle to begin)

	Resolution for win/lose/attack/cast/hit:
	  1. Champion def's optional animStyle field selects a named variant
	     (e.g. "melee", "ranged", "tank", "assassin", "mage").
	  2. Falls back to the "default" entry in the matching registry.

	castStyle determines which cast animation plays. Champions that don't
	set castStyle use the universal "default" cast.

	All animations are procedural CFrame tweens so they work on the
	current single-Part placeholder bodies and any future multi-part rig.
	Units are anchored server-side, so PivotTo replicates cheaply.
--]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Champions = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))

local UnitAnim = {}

-- ─── Shared helpers ────────────────────────────────────────────────────────

-- Runs step(t) where t ∈ [0,1] over `duration` seconds.
-- Returns true on clean finish, false if model was destroyed mid-anim
-- or step() returned false (used by the celebration loop to self-abort).
local function runOverTime(model, duration, step)
	local startT = os.clock()
	while true do
		if not model or not model.Parent then return false end
		local t = math.min(1, (os.clock() - startT) / duration)
		if step(t) == false then return false end
		if t >= 1 then return true end
		RunService.Heartbeat:Wait()
	end
end

local function easeOut(t)  return 1 - (1 - t) * (1 - t) end
local function easeIn(t)   return t * t end
local function easePing(t) return math.sin(t * math.pi) end  -- 0→1→0

-- ─── WIN animations ────────────────────────────────────────────────────────

local function winDefault(model)
	if not model.PrimaryPart then return end
	local base = model:GetPivot()
	local ok = runOverTime(model, 0.85, function(t)
		if not model:GetAttribute("Celebrating") then return false end
		local arc = math.sin(t * math.pi) * 4
		local rot = t * math.pi * 2
		model:PivotTo(base * CFrame.Angles(0, rot, 0) + Vector3.new(0, arc, 0))
	end)
	if ok and model:GetAttribute("Celebrating") then model:PivotTo(base) end
end

-- Tanks plant themselves and do a slow, proud Y-spin.
local function winTank(model)
	if not model.PrimaryPart then return end
	local base = model:GetPivot()
	local ok = runOverTime(model, 1.2, function(t)
		if not model:GetAttribute("Celebrating") then return false end
		model:PivotTo(base * CFrame.Angles(0, t * math.pi * 2, 0))
	end)
	if ok and model:GetAttribute("Celebrating") then model:PivotTo(base) end
end

-- Assassins do a backflip (X rotation).
local function winAssassin(model)
	if not model.PrimaryPart then return end
	local base = model:GetPivot()
	local ok = runOverTime(model, 0.55, function(t)
		if not model:GetAttribute("Celebrating") then return false end
		local arc  = math.sin(t * math.pi) * 5
		local flip = t * math.pi * 2
		model:PivotTo(base * CFrame.Angles(flip, 0, 0) + Vector3.new(0, arc, 0))
	end)
	if ok and model:GetAttribute("Celebrating") then model:PivotTo(base) end
end

-- Mages float up and spin slowly.
local function winMage(model)
	if not model.PrimaryPart then return end
	local base = model:GetPivot()
	local ok = runOverTime(model, 1.0, function(t)
		if not model:GetAttribute("Celebrating") then return false end
		local lift = easePing(t) * 3
		local rot  = t * math.pi * 2
		model:PivotTo(base * CFrame.Angles(0, rot, 0) + Vector3.new(0, lift, 0))
	end)
	if ok and model:GetAttribute("Celebrating") then model:PivotTo(base) end
end

-- ─── LOSE animations ───────────────────────────────────────────────────────

local function loseDefault(model)
	if not model.PrimaryPart then return end
	local base = model:GetPivot()
	local ok = runOverTime(model, 0.45, function(t)
		local k = easeOut(t)
		model:PivotTo(base * CFrame.Angles(math.rad(-25 * k), 0, 0)
			+ Vector3.new(0, -0.4 * k, 0))
	end)
	if not ok then return end
	task.wait(0.2)
	ok = runOverTime(model, 0.35, function(t)
		local k = 1 - t
		model:PivotTo(base * CFrame.Angles(math.rad(-25 * k), 0, 0)
			+ Vector3.new(0, -0.4 * k, 0))
	end)
	if ok then model:PivotTo(base) end
end

-- Tanks stumble sideways.
local function loseTank(model)
	if not model.PrimaryPart then return end
	local base = model:GetPivot()
	local ok = runOverTime(model, 0.5, function(t)
		local k = easeOut(t)
		model:PivotTo(base * CFrame.Angles(0, 0, math.rad(20 * k))
			+ Vector3.new(0, -0.3 * k, 0))
	end)
	if not ok then return end
	task.wait(0.25)
	ok = runOverTime(model, 0.4, function(t)
		local k = 1 - t
		model:PivotTo(base * CFrame.Angles(0, 0, math.rad(20 * k))
			+ Vector3.new(0, -0.3 * k, 0))
	end)
	if ok then model:PivotTo(base) end
end

-- ─── ATTACK animations ─────────────────────────────────────────────────────

-- Melee: brief forward lunge then snap back.
local function attackMelee(model)
	if not model.PrimaryPart then return end
	local base = model:GetPivot()
	runOverTime(model, 0.12, function(t)
		local k = easePing(t)
		model:PivotTo(base + model:GetPivot().LookVector * (k * 1.5))
	end)
	if model.Parent then model:PivotTo(base) end
end

-- Ranged: small backward recoil.
local function attackRanged(model)
	if not model.PrimaryPart then return end
	local base = model:GetPivot()
	runOverTime(model, 0.1, function(t)
		local k = easePing(t)
		model:PivotTo(base - model:GetPivot().LookVector * (k * 0.8))
	end)
	if model.Parent then model:PivotTo(base) end
end

-- ─── CAST animations ───────────────────────────────────────────────────────

-- Universal: tip forward slightly + lift, then snap back.
local function castDefault(model)
	if not model.PrimaryPart then return end
	local base = model:GetPivot()
	runOverTime(model, 0.18, function(t)
		local k = easePing(t)
		model:PivotTo(base * CFrame.Angles(math.rad(-15 * k), 0, 0)
			+ Vector3.new(0, k * 1.5, 0))
	end)
	if model.Parent then model:PivotTo(base) end
end

-- Melee cast: short upward slam raise.
local function castMelee(model)
	if not model.PrimaryPart then return end
	local base = model:GetPivot()
	runOverTime(model, 0.2, function(t)
		local k = easePing(t)
		model:PivotTo(base * CFrame.Angles(math.rad(20 * k), 0, 0)
			+ Vector3.new(0, k * 2, 0))
	end)
	if model.Parent then model:PivotTo(base) end
end

-- Ranged cast: quick barrel-roll tilt, feeling like it fired something big.
local function castRanged(model)
	if not model.PrimaryPart then return end
	local base = model:GetPivot()
	runOverTime(model, 0.16, function(t)
		local k = easePing(t)
		model:PivotTo(base * CFrame.Angles(math.rad(-20 * k), 0, math.rad(-8 * k))
			+ Vector3.new(0, k * 1.0, 0))
	end)
	if model.Parent then model:PivotTo(base) end
end

-- Tank cast: solid stomp — no height gain, but a strong forward lean.
local function castTank(model)
	if not model.PrimaryPart then return end
	local base = model:GetPivot()
	runOverTime(model, 0.22, function(t)
		local k = easePing(t)
		model:PivotTo(base * CFrame.Angles(math.rad(-12 * k), 0, 0))
	end)
	if model.Parent then model:PivotTo(base) end
end

-- Assassin cast: snap-turn backstab twist.
local function castAssassin(model)
	if not model.PrimaryPart then return end
	local base = model:GetPivot()
	runOverTime(model, 0.14, function(t)
		local k = easePing(t)
		model:PivotTo(base * CFrame.Angles(math.rad(-10 * k), math.rad(180 * k), 0)
			+ Vector3.new(0, k * 2.5, 0))
	end)
	if model.Parent then model:PivotTo(base) end
end

-- Mage cast: slow levitate + spin, feels deliberate.
local function castMage(model)
	if not model.PrimaryPart then return end
	local base = model:GetPivot()
	runOverTime(model, 0.28, function(t)
		local k = easePing(t)
		model:PivotTo(base * CFrame.Angles(0, math.rad(360 * t), 0)
			+ Vector3.new(0, k * 2.5, 0))
	end)
	if model.Parent then model:PivotTo(base) end
end

-- ─── HIT / stagger animation ───────────────────────────────────────────────

local function hitDefault(model)
	if not model.PrimaryPart then return end
	local base = model:GetPivot()
	runOverTime(model, 0.1, function(t)
		local k = easePing(t)
		model:PivotTo(base * CFrame.Angles(math.rad(10 * k), 0, 0)
			- model:GetPivot().LookVector * (k * 0.5))
	end)
	if model.Parent then model:PivotTo(base) end
end

-- ─── IDLE bob ──────────────────────────────────────────────────────────────

-- Gentle bob while a unit waits during planning phase.
-- Call UnitAnim.StopIdle(model) to cancel.
local idleConnections = {}

function UnitAnim.StartIdle(model)
	if not model or not model.PrimaryPart then return end
	UnitAnim.StopIdle(model)
	local base = model:GetPivot()
	local t0 = os.clock()
	local conn
	conn = RunService.Heartbeat:Connect(function()
		if not model or not model.Parent then
			conn:Disconnect()
			idleConnections[model] = nil
			return
		end
		local t = os.clock() - t0
		local bob = math.sin(t * 1.8) * 0.18
		model:PivotTo(base + Vector3.new(0, bob, 0))
	end)
	idleConnections[model] = conn
end

function UnitAnim.StopIdle(model)
	local conn = idleConnections[model]
	if conn then
		conn:Disconnect()
		idleConnections[model] = nil
	end
	if model and model.Parent and model.PrimaryPart then
		-- snap back to integer Y so nothing drifts
		local p = model:GetPivot()
		model:PivotTo(CFrame.new(p.Position.X, math.round(p.Position.Y * 10) / 10, p.Position.Z)
			* (p - p.Position))
	end
end

-- ─── Registries ────────────────────────────────────────────────────────────

UnitAnim.WinAnims = {
	default  = winDefault,
	tank     = winTank,
	assassin = winAssassin,
	mage     = winMage,
}

UnitAnim.LoseAnims = {
	default = loseDefault,
	tank    = loseTank,
}

UnitAnim.AttackAnims = {
	default  = attackMelee,
	melee    = attackMelee,
	tank     = attackMelee,
	assassin = attackMelee,
	ranged   = attackRanged,
	mage     = attackRanged,
}

UnitAnim.CastAnims = {
	default  = castDefault,
	melee    = castMelee,
	ranged   = castRanged,
	tank     = castTank,
	assassin = castAssassin,
	mage     = castMage,
}

UnitAnim.HitAnims = {
	default = hitDefault,
}

-- ─── Resolution helpers ────────────────────────────────────────────────────

local function getAnimStyle(model)
	local champId = model:GetAttribute("ChampionId")
	local def = champId and Champions.Get(champId) or nil
	return def and def.animStyle or "default"
end

local function resolve(registry, model)
	local style = getAnimStyle(model)
	return registry[style] or registry.default
end

-- ─── Public API ────────────────────────────────────────────────────────────

-- Blocking run (for chaining in celebration loops).
function UnitAnim.Run(model, kind)
	if not model or not model.Parent then return end
	local registry = UnitAnim.WinAnims
	if kind == "lose" then registry = UnitAnim.LoseAnims
	elseif kind == "attack" then registry = UnitAnim.AttackAnims
	elseif kind == "cast"   then registry = UnitAnim.CastAnims
	elseif kind == "hit"    then registry = UnitAnim.HitAnims
	end
	resolve(registry, model)(model)
end

-- Fire-and-forget.
function UnitAnim.Play(model, kind)
	if not model or not model.Parent then return end
	task.spawn(UnitAnim.Run, model, kind)
end

return UnitAnim
