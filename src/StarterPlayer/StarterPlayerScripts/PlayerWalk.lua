--[[
	PlayerWalk — right-click moves your Little Legend prefab.

	The avatar is a server-built prefab (NOT Players.LocalPlayer.Character).
	Each podium has a prefab whose HumanoidRootPart is anchored; the prefab
	+ HRP carry an `OwnerSlot` attribute. PlayerWalk finds the prefab
	matching its own slot and tweens its CFrame on RenderStepped.

	Movement model: TFT-style smooth glide on a fixed plane.
	  - HRP is anchored, so no physics → no jitter, no jiggle, no Y drift.
	  - Each frame we step the HRP a constant WALK_SPEED toward the target
	    (XZ only — Y is locked to the spawn Y so the prefab never bobs).
	  - On arrival the target clears and the prefab idles in place.

	Input contract (matches TFT exactly — see docs/player-character.md):
	  LMB → DragController (unit drag / shop / sell)
	  RMB → walk
--]]

local Players           = game:GetService("Players")
local UserInputService  = game:GetService("UserInputService")
local TweenService      = game:GetService("TweenService")
local Workspace         = game:GetService("Workspace")
local RunService        = game:GetService("RunService")

local PlayerWalk = {}

-- Tuning
local WALK_SPEED          = 32     -- studs/sec; fast TFT-carousel glide
local ARRIVE_EPSILON      = 0.05   -- distance below which we snap & stop
local IDLE_RETURN_DELAY   = 30     -- seconds idle at a commanded point before drifting home

local mySlotIndex     = nil
local myPrefab        = nil
local myHRP           = nil
local myWalkSurfaces  = nil

local lockedY         = nil        -- Y the prefab stays on forever (set on first seat)
local homePos         = nil        -- spawn position; auto-return target after arrival
local target          = nil        -- Vector3 (Y == lockedY) or nil when idle
local returningHome   = false      -- true while the current target IS homePos
local idleReturnToken = 0          -- bumped on every new command; stale return timers skip
local facing          = nil        -- last movement direction (Vector3, unit, Y=0)
local debugCameraGetter = nil
local unitClickListener = nil      -- function(model) — fired when RMB hits a troop

-- ─── Discovery ───────────────────────────────────────────────────────────

local function collectWalkSurfaces()
	local out = {}
	local arena = Workspace:FindFirstChild("Arena")
	if not arena then return out end
	for _, descendant in ipairs(arena:GetDescendants()) do
		if descendant:IsA("BasePart")
			and descendant:GetAttribute("WalkSurface") == mySlotIndex then
			table.insert(out, descendant)
		end
	end
	return out
end

local function findMyPrefab()
	local arena = Workspace:FindFirstChild("Arena")
	if not arena then return nil end
	for _, podium in ipairs(arena:GetChildren()) do
		local avatar = podium:FindFirstChild("PlayerAvatar")
		local folder = avatar and avatar:FindFirstChild("Avatar")
		if folder then
			for _, child in ipairs(folder:GetChildren()) do
				if child:IsA("Model") and child:GetAttribute("OwnerSlot") == mySlotIndex then
					return child
				end
			end
		end
	end
	return nil
end

local function refreshPrefab()
	myPrefab = findMyPrefab()
	myHRP = myPrefab and myPrefab.PrimaryPart or nil
	if myHRP and not lockedY then
		-- Snapshot the spawn Y + XZ. The prefab stays on this plane forever
		-- and auto-returns to this spawn after every commanded move.
		lockedY = myHRP.Position.Y
		homePos = Vector3.new(myHRP.Position.X, lockedY, myHRP.Position.Z)
		facing  = myHRP.CFrame.LookVector
		facing  = Vector3.new(facing.X, 0, facing.Z)
		if facing.Magnitude < 1e-4 then facing = Vector3.new(0, 0, 1) end
		facing = facing.Unit
	end
end

-- ─── Click effect ────────────────────────────────────────────────────────

local function spawnClickRing(worldPos)
	local function makeLayer(startSize, endSize, startTransparency, endTransparency, time)
		local ring = Instance.new("Part")
		ring.Name = "ClickRing"
		ring.Anchored = true
		ring.CanCollide = false
		ring.CanQuery = false
		ring.Shape = Enum.PartType.Cylinder
		ring.Material = Enum.Material.Neon
		ring.Color = Color3.fromRGB(120, 200, 255)
		ring.Transparency = startTransparency
		ring.Size = Vector3.new(0.2, startSize, startSize)
		ring.CFrame = CFrame.new(worldPos + Vector3.new(0, 0.15, 0))
			* CFrame.Angles(0, 0, math.rad(90))
		ring.Parent = Workspace
		local grow = TweenService:Create(ring,
			TweenInfo.new(time, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{ Size = Vector3.new(0.2, endSize, endSize), Transparency = endTransparency })
		grow:Play()
		task.delay(time + 0.05, function() if ring.Parent then ring:Destroy() end end)
	end
	makeLayer(2, 4, 0.05, 0.6, 0.25)
	makeLayer(3, 9, 0.4, 1.0, 0.55)
end

-- ─── Input ───────────────────────────────────────────────────────────────

-- Walk an instance's ancestor chain looking for a unit model. Unit models
-- carry a `ChampionId` attribute (set by UnitService.Spawn).
local function findUnitModel(hit)
	local node = hit
	while node and node ~= Workspace do
		if node:IsA("Model") and node:GetAttribute("ChampionId") then
			return node
		end
		node = node.Parent
	end
	return nil
end

local function onRightClick()
	if debugCameraGetter and debugCameraGetter() then return end
	if not mySlotIndex then return end

	if not myHRP or not myPrefab or not myPrefab.Parent then
		refreshPrefab()
	end
	if not myHRP then return end

	local camera = Workspace.CurrentCamera
	if not camera then return end

	local mousePos = UserInputService:GetMouseLocation()
	local ray = camera:ViewportPointToRay(mousePos.X, mousePos.Y)

	-- First pass: unfiltered raycast to check whether the cursor is on a
	-- troop. Units have CanQuery on (the drag controller needs that); the
	-- Little Legend prefab + pickup orbs + invisible walls all have CanQuery
	-- off, so they don't get in the way of this lookup. If we hit a unit,
	-- open the stats panel and DO NOT walk.
	local broadParams = RaycastParams.new()
	broadParams.FilterType = Enum.RaycastFilterType.Exclude
	broadParams.FilterDescendantsInstances = myPrefab and { myPrefab } or {}
	broadParams.IgnoreWater = true

	local broadHit = Workspace:Raycast(ray.Origin, ray.Direction * 1000, broadParams)
	if broadHit then
		local unitModel = findUnitModel(broadHit.Instance)
		if unitModel then
			if unitClickListener then unitClickListener(unitModel) end
			return
		end
	end

	-- Second pass: Include-filter to walk surfaces, so the ray punches
	-- through tiles/bench/sell-zone and lands on the WalkSurface beneath.
	if not myWalkSurfaces or #myWalkSurfaces == 0 then
		myWalkSurfaces = collectWalkSurfaces()
	end
	if #myWalkSurfaces == 0 then return end

	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Include
	rayParams.FilterDescendantsInstances = myWalkSurfaces
	rayParams.IgnoreWater = true

	local result = Workspace:Raycast(ray.Origin, ray.Direction * 1000, rayParams)
	if not result then return end

	-- Lock the target to the prefab's plane so Y can never change.
	target = Vector3.new(result.Position.X, lockedY, result.Position.Z)
	returningHome = false
	-- Cancel any pending "drift home" — the player just commanded a new
	-- spot so the idle timer for the prior arrival is stale.
	idleReturnToken = idleReturnToken + 1
	spawnClickRing(result.Position)
end

-- ─── Per-frame step ──────────────────────────────────────────────────────

local function step(dt)
	if not target or not myHRP or not myHRP.Parent then return end

	local current = myHRP.Position
	local toTarget = Vector3.new(target.X - current.X, 0, target.Z - current.Z)
	local dist = toTarget.Magnitude

	if dist < ARRIVE_EPSILON then
		-- Snap exactly to the target plane, keep current facing.
		myHRP.CFrame = CFrame.lookAt(target, target + facing)
		if returningHome or not homePos then
			-- We just landed at home (or we have no home to go to). Idle.
			target = nil
			returningHome = false
		else
			-- Reached the commanded point. Stay put — don't snap back home
			-- the instant we arrive. Schedule a delayed return so the avatar
			-- eventually drifts back to its Stand if the player wanders off
			-- to do other things, but only after IDLE_RETURN_DELAY seconds.
			target = nil
			idleReturnToken = idleReturnToken + 1
			local token = idleReturnToken
			task.delay(IDLE_RETURN_DELAY, function()
				-- Skip stale timers (a new command bumped the token) and skip
				-- if the player already walked elsewhere in the meantime.
				if token ~= idleReturnToken then return end
				if target ~= nil then return end
				if not homePos then return end
				target = homePos
				returningHome = true
			end)
		end
		return
	end

	local direction = toTarget.Unit
	facing = direction       -- keep last facing for the idle pose

	local stride = WALK_SPEED * dt
	local nextPos
	if stride >= dist then
		nextPos = target
	else
		nextPos = Vector3.new(current.X + direction.X * stride, lockedY, current.Z + direction.Z * stride)
	end
	myHRP.CFrame = CFrame.lookAt(nextPos, nextPos + direction)
end

-- ─── Public ──────────────────────────────────────────────────────────────

function PlayerWalk.Init(slotIndex)
	mySlotIndex = slotIndex

	UserInputService.InputBegan:Connect(function(input, processed)
		if processed then return end
		if input.UserInputType == Enum.UserInputType.MouseButton2 then
			onRightClick()
		end
	end)

	RunService.RenderStepped:Connect(step)
end

function PlayerWalk.SetSuppressor(getter)
	debugCameraGetter = getter
end

-- Register a callback fired when RMB lands on a troop model.
-- Signature: function(unitModel)  — model has ChampionId/Star/Items attrs.
function PlayerWalk.SetUnitClickListener(fn)
	unitClickListener = fn
end

return PlayerWalk
