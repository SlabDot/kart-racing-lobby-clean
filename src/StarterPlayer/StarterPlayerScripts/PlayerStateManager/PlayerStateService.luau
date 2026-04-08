local PlayerStateService = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Player = game:GetService("Players")
local LocalPlayer = Player.LocalPlayer
local RunService = game:GetService("RunService")

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function PlayerStateService.StartCountDown(PlayerStateManager, connectionKey, duration, onUpdate, onComplete)

	-- Stop Existing Count Down Connection
	PlayerStateManager:Disconnect(connectionKey)

	-- Count Down Connection Variables
	local startTime = PlayerStateManager:GetLastChangedGameTableState()
	if startTime == nil then return end

	PlayerStateManager[connectionKey] = RunService.RenderStepped:Connect(function()

		-- Calculate remaining time
		local remainingTime = startTime + duration - Utils.Now()
		remainingTime = math.max(0, remainingTime)

		if onUpdate then
			onUpdate(remainingTime)
		end

		-- Stop countdown if time is up
		if remainingTime <= 0 then
			PlayerStateManager:Disconnect(connectionKey)

			if onComplete then
				onComplete()
			end
			return
		end
	end)
end

function PlayerStateService.ExitCameraLock()
	local character = LocalPlayer.Character
	if not character then return end

	local camera = workspace.CurrentCamera
	camera.CameraType = Enum.CameraType.Custom
	camera.CameraSubject = character:WaitForChild("Humanoid")
end

function PlayerStateService.GetSeat(PlayerStateManager)
	local gameTableModel = PlayerStateManager.CurrentGameTableModel
	if not gameTableModel then return nil end                   -- No game table model

	local character = LocalPlayer.Character
	if not character then return nil end                        -- No character

	local humanoid = character:FindFirstChild("Humanoid")
	if not humanoid then return nil end                         -- No humanoid

	local seat = humanoid.SeatPart
	if not seat then return nil end                             -- Humanoid has no seat part
	
	return seat
end

function PlayerStateService.SitAtSeat(seat)
	if not seat then return end                                         -- No seat
	
	local character = LocalPlayer.Character
	if not character then return end                                    -- No character

	local humanoid = character:FindFirstChild("Humanoid")
	if not humanoid then return end                                     -- No humanoid
	
	seat:Sit(humanoid)
end

function PlayerStateService.TeleportPlayerFromGameTable(PlayerStateManager)
	local gameTableModel = PlayerStateManager.CurrentGameTableModel
	if not gameTableModel then return end                   -- No game table model
	
	local character = LocalPlayer.Character
	if not character then return end                        -- No character

	local humanoid = character:FindFirstChild("Humanoid")
	if not humanoid then return end                         -- No humanoid

	local seat = humanoid.SeatPart
	if not seat then return end                             -- Humanoid has no seat part

	local seatWeld = seat:FindFirstChild("SeatWeld")
	if not seatWeld then return end                         -- Seat has no SeatWeld
	
	-- Step 1: Unseat player
	humanoid.Sit = false

	-- Step 2: Wait for the SeatWeld to be removed
	local conn
	conn = seatWeld.AncestryChanged:Connect(function()
		if not seatWeld:IsDescendantOf(game) then
			conn:Disconnect()
			
			-- Step 3: Once the SeatWeld has been removed, teleport player
			local PLAYER_TELEPORT_POINT_NAME = "PlayerTeleportPoint"
			local teleportPart = gameTableModel:FindFirstChild(PLAYER_TELEPORT_POINT_NAME)
			if not teleportPart then return end

			-- Check again to make sure the player is still in the game
			local player = LocalPlayer
			if not player then return end                   -- Player left

			local character = player.Character
			if not character then return end                -- No character

			local humanoidRootPart = character:FindFirstChild("HumanoidRootPart")
			if not humanoidRootPart then return end         -- No HumanoidRootPart

			local teleportPosition = teleportPart.Position
			humanoidRootPart.CFrame = CFrame.new(teleportPosition)	
			
			PlayerStateManager.CanPlayAgain = true
		end
	end)
end
--------------------------------------------------------------------------------------------------------------

return PlayerStateService
