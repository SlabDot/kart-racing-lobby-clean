-- Spawns a personal drill vehicle when the player enters a DrillZone, removes
-- it on exit. Auto-deposits dropzone contents back into the player's backpack
-- as tools when the drill despawns. Includes failsafes for death and disconnect.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")
local PhysicsService = game:GetService("PhysicsService")
local Remotes = require(ReplicatedStorage.Shared.Remotes)
local Assets = require(game.ServerScriptService.Lib.Assets)
local DrillControls = require(script.Parent.DrillControls)

local AutoDrill = {}

local DRILL_GROUP = "Drills"
local CUSTOM_SPEED = 30
local CUSTOM_JUMP_POWER = 75
local ACTION_COOLDOWN = 3
local SIT_ANIM_ID = "rbxassetid://85606186471298"
-- How long the player can be unseated (or have HRP outside the zone, with no
-- seat) before we despawn the drill. Anything below ~2s false-positives during
-- seating handshakes and physics-ownership transitions. The previous code had
-- no grace at all — one bad Heartbeat frame killed the drill.
local UNSEATED_GRACE = 3.0
-- Brief window after equipDrill during which zone-exit despawn is suppressed.
-- Only needs to cover the seating handshake (~200ms of HRP teleports), NOT the
-- full anti-respawn cooldown.
local HANDSHAKE_GRACE = 0.75

local playerStates = {}
local drillZonesFolder
local vehicleFolder

local privateEffectEvent
local resetIceEvent

local customSitAnim = Instance.new("Animation")
customSitAnim.AnimationId = SIT_ANIM_ID

local zoneOverlap = OverlapParams.new()
zoneOverlap.FilterType = Enum.RaycastFilterType.Include

local function getState(player)
	local s = playerStates[player]
	if not s then
		s = {
			inZone = false,
			currentDrill = nil,
			animTrack = nil,
			spawnCooldown = 0,
			-- os.clock() of the most recent frame in which the player was
			-- confirmed seated in their drill. Used by the despawn grace window
			-- so we don't kill the drill on a single bad-luck frame.
			lastSeatedAt = 0,
			-- os.clock() of the most recent equipDrill. Used to gate the
			-- zone-exit despawn so a seating handshake (which briefly puts
			-- HRP outside the zone) doesn't kill the just-spawned drill.
			spawnedAt = 0,
			-- Edge-trigger trackers for the diagnostic logs. Initialized to the
			-- "off" state so the first real read won't log a spurious change.
			lastInZone = false,
			lastSeated = false,
		}
		playerStates[player] = s
	end
	return s
end

-- True iff humanoid is currently seated specifically in *this* drill.
local function isSeatedInDrill(humanoid, drill)
	if not (humanoid and drill and drill.Parent) then return false end
	local seat = humanoid.SeatPart
	return seat and seat:IsDescendantOf(drill) or false
end

local function setDrillCollisions(model)
	for _, part in ipairs(model:GetDescendants()) do
		if part:IsA("BasePart") then part.CollisionGroup = DRILL_GROUP end
	end
end

local function autoDeposit(player, drill)
	local dropzone = drill:FindFirstChild("Dropzone", true)
	local backpack = player:FindFirstChild("Backpack")
	if not (dropzone and backpack) then return end

	local items = {}
	for _, child in ipairs(dropzone:GetChildren()) do
		if child:GetAttribute("SourceFolder") then table.insert(items, child) end
	end
	if #items == 0 then return end
	if privateEffectEvent then privateEffectEvent:FireClient(player, "Deposit") end

	for _, item in ipairs(items) do
		local tool = Instance.new("Tool")
		tool.Name = item.Name
		tool.ToolTip = "Brainrot"
		tool:SetAttribute("SourceFolder", item:GetAttribute("SourceFolder") or "Common")
		local inc = item:GetAttribute("BaseIncome")
		if inc then tool:SetAttribute("BaseIncome", inc) end
		local lvl = item:GetAttribute("UpgradeLevel")
		if lvl then tool:SetAttribute("UpgradeLevel", lvl) end
		if item:GetAttribute("IsLuckyBlock") then
			tool:SetAttribute("IsLuckyBlock", true)
			tool:SetAttribute("LuckyBlockRarity", item:GetAttribute("LuckyBlockRarity"))
		end

		if item:IsA("Model") then item:ScaleTo(item:GetScale() * 0.3)
		elseif item:IsA("BasePart") then item.Size = item.Size * 0.3 end

		local isRaw = item:IsA("BasePart")
		local handle = isRaw and item
			or (item:FindFirstChild("Handle")
				or item:FindFirstChild("Mesh")
				or item.PrimaryPart
				or item:FindFirstChildWhichIsA("BasePart"))
		if handle then
			handle.Name = "Handle"
			handle.CanCollide = false
			handle.Anchored = false
			for _, w in ipairs(handle:GetChildren()) do
				if w:IsA("WeldConstraint") then w:Destroy() end
			end
		end

		if isRaw then
			item.Parent = tool
		else
			for _, child in ipairs(item:GetChildren()) do child.Parent = tool end
			item:Destroy()
		end

		local anim = Assets.GetCarryAnimation()
		if anim then anim:Clone().Parent = tool end
		tool.Parent = backpack
	end
end

local function restoreHumanoid(humanoid)
	if not humanoid then return end
	humanoid.UseJumpPower = true
	humanoid.JumpPower = CUSTOM_JUMP_POWER
	humanoid.WalkSpeed = CUSTOM_SPEED
	humanoid:SetStateEnabled(Enum.HumanoidStateType.Jumping, true)
end

local function equipDrill(player, char, rootPart)
	local state = getState(player)
	if os.clock() < state.spawnCooldown then return false end
	if state.currentDrill then return false end

	local humanoid = char:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 then return false end

	local equipped = player:FindFirstChild("EquippedDrill")
	local templateName = (equipped and equipped.Value) or "DrillVehicle_BasicBit"
	local template = Assets.GetDrillVehicle(templateName)
	if not template then return false end

	local newDrill = template:Clone()
	newDrill.Name = "DrillVehicle_" .. player.Name
	newDrill:SetAttribute("Owner", player.UserId)
	setDrillCollisions(newDrill)

	local seat = newDrill:FindFirstChildWhichIsA("VehicleSeat", true)
	local chassis = newDrill:FindFirstChild("Vehicle Body") or newDrill.PrimaryPart
	if chassis then chassis.Anchored = true end

	if seat then
		local seatOffset = newDrill:GetPivot():Inverse() * seat.CFrame
		local perfect = rootPart.CFrame * seatOffset:Inverse()
		local _, lookY = rootPart.CFrame:ToOrientation()
		newDrill:PivotTo(CFrame.new(perfect.X, rootPart.Position.Y, perfect.Z) * CFrame.Angles(0, lookY, 0))
	else
		newDrill:PivotTo(rootPart.CFrame)
	end

	newDrill.Parent = vehicleFolder
	DrillControls.Setup(newDrill)
	state.currentDrill = newDrill
	state.spawnCooldown = os.clock() + ACTION_COOLDOWN
	state.spawnedAt = os.clock()
	-- Seed the seated timestamp so the grace window starts NOW. Otherwise the
	-- tick would see lastSeatedAt=0, compute a huge "unseated for" value, and
	-- despawn the drill during the seating handshake.
	state.lastSeatedAt = os.clock()
	if not seat then return true end

	-- Manually weld the player to the seat instead of relying on seat:Sit().
	-- Sit() is a "request" — Roblox does a proximity / touch check that can
	-- fail when the HRP is mid-air or the humanoid is in the wrong state,
	-- which is why the old code teleported + retried for 6 frames. A direct
	-- Weld + humanoid.Sit = true binds atomically. No loop, no race, no
	-- moving-seat problem because the chassis stays anchored throughout.
	rootPart.AssemblyLinearVelocity = Vector3.zero
	rootPart.CFrame = seat.CFrame * CFrame.new(0, 1.5, 0)

	local seatWeld = Instance.new("Weld")
	seatWeld.Name = "SeatWeld"
	seatWeld.Part0 = seat
	seatWeld.Part1 = rootPart
	seatWeld.C0 = CFrame.new(0, seat.Size.Y / 2 + 1.5, 0)
	seatWeld.Parent = seat
	humanoid.Sit = true

	-- Player is now glued in. Safe to release the anchor and hand physics
	-- ownership to the driver. Unanchor MUST come before SetNetworkOwner
	-- (the API errors on anchored parts).
	if chassis then
		chassis.Anchored = false
		local ok = pcall(function() chassis:SetNetworkOwner(player) end)
		if not ok then
			warn(string.format("[AutoDrill] SetNetworkOwner failed for %s — drill may freeze", player.Name))
		end
	end

	task.spawn(function()
		-- One frame for the seat's Occupant property to settle, then apply
		-- the jump-disable + sit animation. Bailout if the drill was yanked
		-- out from under us by tick / CharacterRemoving during that frame.
		RunService.Stepped:Wait()
		if state.currentDrill ~= newDrill or not newDrill.Parent then
			restoreHumanoid(humanoid)
			if humanoid.SeatPart == seat then humanoid.Sit = false end
			return
		end

		-- JumpPower = 0 prevents the player from physically jumping while
		-- driving (so they don't bounce out accidentally), but we keep the
		-- Jumping STATE enabled so pressing Space still triggers Roblox's
		-- built-in VehicleSeat exit. Otherwise players get stuck in the
		-- drill if it freezes and they can't drive out of the zone.
		humanoid.UseJumpPower = true
		humanoid.JumpPower = 0

		local animator = humanoid:FindFirstChildOfClass("Animator")
		if animator then
			local track = animator:LoadAnimation(customSitAnim)
			track.Priority = Enum.AnimationPriority.Action
			track.Looped = true
			track:Play(0, 1, 1)
			state.animTrack = track
		end
	end)

	return true
end

local function removeDrill(player, char)
	local state = getState(player)
	local humanoid = char and char:FindFirstChildOfClass("Humanoid")
	if humanoid then
		restoreHumanoid(humanoid)
		humanoid.Sit = false
		if state.animTrack then state.animTrack:Stop(0); state.animTrack = nil end
	end
	if not state.currentDrill then return end

	local drill = state.currentDrill
	state.currentDrill = nil
	state.spawnCooldown = math.max(state.spawnCooldown, os.clock() + ACTION_COOLDOWN)

	local seat = drill:FindFirstChildWhichIsA("VehicleSeat", true)
	if seat then
		local sw = seat:FindFirstChild("SeatWeld")
		if sw then sw:Destroy() end
	end

	autoDeposit(player, drill)
	if resetIceEvent then resetIceEvent:FireClient(player) end

	task.spawn(function()
		local chassis = drill:FindFirstChild("Vehicle Body") or drill.PrimaryPart

		-- Pass 1: turn off collisions on EVERY drill part before anything else.
		-- The player was just unseated right above the chassis; if we anchored
		-- + tweened the chassis upward while it was still collidable, it would
		-- bump into the player and carry them 30 studs up with it. Now they
		-- just fall to the floor.
		for _, part in ipairs(drill:GetDescendants()) do
			if part:IsA("BasePart") then part.CanCollide = false end
		end

		if chassis then chassis.Anchored = true end

		-- Pass 2: fade visuals + the fly-up tween.
		local fade = TweenInfo.new(0.6, Enum.EasingStyle.Sine, Enum.EasingDirection.Out)
		local fly = TweenInfo.new(0.6, Enum.EasingStyle.Back, Enum.EasingDirection.In)

		for _, part in ipairs(drill:GetDescendants()) do
			if part:IsA("BasePart") then
				TweenService:Create(part, fade, { Transparency = 1 }):Play()
			elseif part:IsA("Decal") or part:IsA("Texture") then
				TweenService:Create(part, fade, { Transparency = 1 }):Play()
			end
		end
		if chassis then
			TweenService:Create(chassis, fly, {
				CFrame = chassis.CFrame * CFrame.new(0, 30, 0) * CFrame.Angles(0, math.rad(180), 0),
			}):Play()
		end
		task.wait(0.6)
		Debris:AddItem(drill, 0)
	end)
end

local function tick()
	if not drillZonesFolder then return end
	local now = os.clock()
	for _, player in ipairs(Players:GetPlayers()) do
		local state = getState(player)
		local char = player.Character
		local humanoid = char and char:FindFirstChildOfClass("Humanoid")
		local hrp = char and char:FindFirstChild("HumanoidRootPart")
		local inZone = false

		if hrp then
			zoneOverlap.FilterDescendantsInstances = { hrp }
			for _, zonePart in ipairs(drillZonesFolder:GetChildren()) do
				if zonePart:IsA("BasePart") then
					local overlapping = workspace:GetPartsInPart(zonePart, zoneOverlap)
					if #overlapping > 0 then inZone = true; break end
				end
			end
		end

		-- Track whether they're currently seated in their drill. Used to gate
		-- both the spawn trigger (don't double-spawn) and the despawn trigger
		-- (don't kill a drill the player is still riding).
		local seatedHere = isSeatedInDrill(humanoid, state.currentDrill)
		if seatedHere then state.lastSeatedAt = now end

		-- Edge detection for zone enter / exit and seat on / off. Capture
		-- previous values BEFORE writing the new ones so the state machine
		-- below can use the edges.
		local wasInZone = state.lastInZone
		local wasSeated = state.lastSeated
		state.lastInZone = inZone
		state.lastSeated = seatedHere
		if wasInZone ~= inZone then
			print(string.format("[AutoDrill] %s zone %s (currentDrill=%s)",
				player.Name, inZone and "ENTER" or "EXIT",
				state.currentDrill and state.currentDrill.Name or "nil"))
		end
		if wasSeated ~= seatedHere then
			print(string.format("[AutoDrill] %s seat %s",
				player.Name, seatedHere and "ON" or "OFF"))
		end

		local onCooldown = now < state.spawnCooldown

		-- Spawn: only when they walk into the zone WITHOUT an active drill.
		-- The `not state.currentDrill` guard prevents respawning a drill on
		-- top of their existing one if they re-enter the pad mid-ride.
		if inZone and not state.currentDrill and not onCooldown then
			if char and hrp and equipDrill(player, char, hrp) then
				state.inZone = true
				print(string.format("[AutoDrill] %s drill SPAWNED", player.Name))
			end
		end

		-- Despawn path 1: outside the zone with an active drill. Level-
		-- triggered (not edge) so a zone-exit that lands inside the
		-- HANDSHAKE_GRACE window still fires the despawn once the grace
		-- passes. The grace only shields the seating teleport (~200ms of
		-- HRP outside the zone right after spawn).
		local sinceSpawn = now - state.spawnedAt
		if not inZone and state.currentDrill and sinceSpawn >= HANDSHAKE_GRACE then
			print(string.format("[AutoDrill] %s drill DESPAWN (out of zone, %.2fs after spawn)",
				player.Name, sinceSpawn))
			state.inZone = false
			removeDrill(player, char)
		-- Despawn path 2: long-unseated. Covers the case where the player
		-- pressed Space to exit the seat but is still standing inside the
		-- zone — we don't want the drill to sit there forever.
		elseif state.currentDrill and not seatedHere then
			local unseatedFor = now - state.lastSeatedAt
			if unseatedFor >= UNSEATED_GRACE then
				print(string.format("[AutoDrill] %s drill DESPAWN (unseated for %.1fs)",
					player.Name, unseatedFor))
				state.inZone = false
				removeDrill(player, char)
			end
		end

		-- Track when the player walks back into the zone for the spawn edge
		-- detector — but it's no longer load-bearing for despawn.
		if not inZone and state.inZone and not state.currentDrill then
			state.inZone = false
		end

		if state.currentDrill and not state.currentDrill.Parent then
			-- Drill was destroyed externally; best-effort recover dropzone contents
			-- before the references go stale.
			autoDeposit(player, state.currentDrill)
			state.currentDrill = nil
			state.inZone = false
			restoreHumanoid(humanoid)
			if state.animTrack then state.animTrack:Stop(0); state.animTrack = nil end
		end
	end
end

function AutoDrill.Init()
	pcall(function() PhysicsService:RegisterCollisionGroup(DRILL_GROUP) end)
	PhysicsService:CollisionGroupSetCollidable(DRILL_GROUP, DRILL_GROUP, false)

	drillZonesFolder = workspace:WaitForChild("DrillZones", 15)
	if not drillZonesFolder then
		warn("[AutoDrill] workspace.DrillZones not found within 15s — drill spawning disabled")
	end
	local f = workspace:FindFirstChild("SpawnedVehicles")
	if not f then f = Instance.new("Folder"); f.Name = "SpawnedVehicles"; f.Parent = workspace end
	vehicleFolder = f

	privateEffectEvent = Remotes.PrivateEffectEvent
	resetIceEvent = Remotes.ResetIceEvent
end

function AutoDrill.Start()
	RunService.Heartbeat:Connect(tick)

	Players.PlayerAdded:Connect(function(player)
		player.CharacterAdded:Connect(function(character)
			local humanoid = character:WaitForChild("Humanoid")
			humanoid.UseJumpPower = true
			humanoid.JumpPower = CUSTOM_JUMP_POWER
			humanoid.WalkSpeed = CUSTOM_SPEED
		end)
		player.CharacterRemoving:Connect(function()
			local s = playerStates[player]
			if s then
				if s.currentDrill then
					-- Critical: deposit Dropzone contents into Backpack BEFORE destroy.
					-- Backpack survives character respawn; the drill (and its
					-- dropzone children) do not. Without this, every respawn
					-- silently deletes the player's stored brainrots — including
					-- mid-tutorial respawns.
					autoDeposit(player, s.currentDrill)
					s.currentDrill:Destroy()
					s.currentDrill = nil
				end
				s.inZone = false; s.spawnCooldown = 0
			end
		end)
	end)

	Players.PlayerRemoving:Connect(function(player)
		local s = playerStates[player]
		if s then
			if s.animTrack then s.animTrack:Stop(0) end
			if s.currentDrill then s.currentDrill:Destroy() end
			playerStates[player] = nil
		end
		if vehicleFolder then
			for _, drill in ipairs(vehicleFolder:GetChildren()) do
				if drill:GetAttribute("Owner") == player.UserId then drill:Destroy() end
			end
		end
	end)
end

return AutoDrill
