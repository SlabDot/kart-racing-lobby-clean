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

local AutoDrill = {}

local DRILL_GROUP = "Drills"
local CUSTOM_SPEED = 30
local CUSTOM_JUMP_POWER = 75
local ACTION_COOLDOWN = 3
local SIT_ANIM_ID = "rbxassetid://85606186471298"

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
		s = { inZone = false, currentDrill = nil, animTrack = nil, spawnCooldown = 0 }
		playerStates[player] = s
	end
	return s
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
	state.currentDrill = newDrill
	state.spawnCooldown = os.clock() + ACTION_COOLDOWN
	if not seat then return true end

	if chassis then
		chassis.Anchored = false
		pcall(function() chassis:SetNetworkOwner(player) end)
	end

	task.spawn(function()
		local seated = false
		for _ = 1, 6 do
			if not newDrill.Parent or state.currentDrill ~= newDrill then return end
			if not humanoid.Parent or humanoid.Health <= 0 then return end
			if rootPart and rootPart.Parent then
				rootPart.CFrame = seat.CFrame + Vector3.new(0, 3, 0)
				rootPart.AssemblyLinearVelocity = Vector3.zero
			end
			seat:Sit(humanoid)
			RunService.Stepped:Wait()
			RunService.Stepped:Wait()
			if humanoid.SeatPart == seat then seated = true; break end
		end

		if not seated then
			restoreHumanoid(humanoid)
			if state.currentDrill == newDrill then
				state.currentDrill = nil; state.inZone = false; state.spawnCooldown = 0
			end
			newDrill:Destroy()
			return
		end

		humanoid.UseJumpPower = true
		humanoid.JumpPower = 0
		humanoid:SetStateEnabled(Enum.HumanoidStateType.Jumping, false)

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
		if chassis then chassis.Anchored = true end

		local fade = TweenInfo.new(0.6, Enum.EasingStyle.Sine, Enum.EasingDirection.Out)
		local fly = TweenInfo.new(0.6, Enum.EasingStyle.Back, Enum.EasingDirection.In)

		for _, part in ipairs(drill:GetDescendants()) do
			if part:IsA("BasePart") then
				part.CanCollide = false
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
	for _, player in ipairs(Players:GetPlayers()) do
		local state = getState(player)
		local char = player.Character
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

		local onCooldown = os.clock() < state.spawnCooldown
		if inZone and not state.inZone then
			if char and hrp and not onCooldown and equipDrill(player, char, hrp) then
				state.inZone = true
			end
		elseif not inZone and state.inZone then
			state.inZone = false
			removeDrill(player, char)
		end

		if state.currentDrill and not state.currentDrill.Parent then
			state.currentDrill = nil
			state.inZone = false
			restoreHumanoid(char and char:FindFirstChildOfClass("Humanoid"))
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
				if s.currentDrill then s.currentDrill:Destroy(); s.currentDrill = nil end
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
