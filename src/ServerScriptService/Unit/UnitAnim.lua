--[[
	Win/lose celebrations for board troops, played during the post-combat window.

	Resolution order for the animation to play on a given unit:
	  1. Look up the champion def (via the unit's ChampionId attribute) and
	     read def.winAnim / def.loseAnim — expected to be a string key into
	     UnitAnim.WinAnims / UnitAnim.LoseAnims.
	  2. If the def has no entry (or names one we don't have), fall back to
	     the "default" entry in the matching registry.

	Animations are procedural CFrame tweens via Heartbeat-driven PivotTo, so
	they work on the current single-Part placeholder bodies and any future
	multi-part rig the same way. New named anims plug in by adding an entry
	to UnitAnim.WinAnims / UnitAnim.LoseAnims.

	Units are anchored on the server, so PivotTo replicates to clients as a
	cheap CFrame update. Runs in a task.spawn — non-blocking.
--]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Champions = require(ReplicatedStorage:WaitForChild("Champions"))

local UnitAnim = {}

-- Step a function over `duration` seconds. step(t) receives t in [0, 1]
-- (final tick is guaranteed t = 1). Bails out if the model is reparented
-- (destroyed or sold) mid-animation. If step returns false, exits early —
-- the celebration loop uses this to abort the moment RestoreVisuals clears
-- the Celebrating attribute, so a still-running tween can't overwrite the
-- snap-back PivotTo.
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

local function easeOut(t) return 1 - (1 - t) * (1 - t) end

-- Default WIN: small jump + one full spin around Y. Lands back at base.
-- Aborts (step returns false) the moment the model's Celebrating attribute
-- clears — that's the signal RestoreVisuals sends right before snapping the
-- unit back to its planning slot, and we MUST stop pivoting at the old base
-- or we'll undo that snap.
local function defaultWin(model)
	if not model.PrimaryPart then return end
	local base = model:GetPivot()
	local ok = runOverTime(model, 0.85, function(t)
		if not model:GetAttribute("Celebrating") then return false end
		local arc = math.sin(t * math.pi) * 4
		local rot = t * math.pi * 2
		model:PivotTo(base * CFrame.Angles(0, rot, 0) + Vector3.new(0, arc, 0))
	end)
	-- Only land back at base if the celebration was still active when we
	-- finished. If it was cancelled, leave the model wherever RestoreVisuals
	-- put it.
	if ok and model:GetAttribute("Celebrating") then model:PivotTo(base) end
end

-- Default LOSE: tilt forward + sink, hold, then ease back upright.
local function defaultLose(model)
	if not model.PrimaryPart then return end
	local base = model:GetPivot()
	local ok = runOverTime(model, 0.45, function(t)
		local k = easeOut(t)
		local tilt = math.rad(-25 * k)
		local sink = -0.4 * k
		model:PivotTo(base * CFrame.Angles(tilt, 0, 0) + Vector3.new(0, sink, 0))
	end)
	if not ok then return end
	task.wait(0.2)
	ok = runOverTime(model, 0.35, function(t)
		local k = 1 - t
		local tilt = math.rad(-25 * k)
		local sink = -0.4 * k
		model:PivotTo(base * CFrame.Angles(tilt, 0, 0) + Vector3.new(0, sink, 0))
	end)
	if ok then model:PivotTo(base) end
end

UnitAnim.WinAnims  = { default = defaultWin  }
UnitAnim.LoseAnims = { default = defaultLose }

-- Resolve which animation function to use for this (model, kind) combo,
-- consulting the champion def's optional winAnim/loseAnim override before
-- falling back to the registry's "default".
local function resolveAnim(model, kind)
	local registry = (kind == "win") and UnitAnim.WinAnims or UnitAnim.LoseAnims
	local champId = model:GetAttribute("ChampionId")
	local def = champId and Champions.Get(champId) or nil
	local name = def and (kind == "win" and def.winAnim or def.loseAnim) or nil
	return (name and registry[name]) or registry.default
end

-- Run a single win/lose anim in the calling coroutine (blocks until done).
-- Use this when you need to chain anims — e.g. a celebration loop.
function UnitAnim.Run(model, kind)
	if not model or not model.Parent then return end
	resolveAnim(model, kind)(model)
end

-- Fire-and-forget version. Spawns a task and returns immediately.
function UnitAnim.Play(model, kind)
	if not model or not model.Parent then return end
	task.spawn(resolveAnim(model, kind), model)
end

return UnitAnim
