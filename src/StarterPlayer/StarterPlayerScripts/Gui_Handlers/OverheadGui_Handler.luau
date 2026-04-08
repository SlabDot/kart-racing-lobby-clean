local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local MarketplaceService = game:GetService("MarketplaceService")
local localPlayer = Players.LocalPlayer
local RunService = game:GetService("RunService")

-- Shared Services
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- References
local Character_BillboardGui = ReplicatedStorage.UI.Character_BillboardGui

-- PLAYER NAME

local NameTagConfig = require(game.ReplicatedStorage.Services.Configs.NameTagConfig)
local NameTagService_Client = require(ReplicatedStorage.Services.PlayerServices.NameTagService_Client)

local function SetUpPlayerName(gui, player)
	local PlayerName = gui:WaitForChild("PlayerNameTextLabel")
	local VerifiedBadge = gui:FindFirstChild("verified", true)

	local statsInstance = NameTagService_Client.GetStatsInstance_Level(player)
	if not statsInstance then return end

	PlayerName.Visible = true
	PlayerName.Text = player.DisplayName

	if VerifiedBadge and VerifiedBadge:IsA("TextLabel") then
		VerifiedBadge.Visible = false
	end

	local GuiEffects = nil

	local function UpdatePlayerNameEffect()
		local nameTagLevel = statsInstance.Value
		local nameTagConfig = NameTagConfig[nameTagLevel]
		if not nameTagConfig then return end

		-- Destroy previous effect
		if GuiEffects then
			GuiEffects:Destroy()
			GuiEffects = nil
		end

		PlayerName.Text = player.DisplayName

		PlayerName.TextColor3 = nameTagConfig.Rarity.Color
		GuiEffects = nameTagConfig.Rarity.GuiEffects(PlayerName)
	end

	UpdatePlayerNameEffect(PlayerName, statsInstance)

	local UpdatePlayerNameConnection = statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdatePlayerNameEffect(PlayerName, statsInstance)
	end)

	return UpdatePlayerNameConnection
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- WIN STREAK FIRE
local WIN_STREAK_INSTANT_NAME = "WinStreak"
local MIN_WIN_STREAK_VISIBLE = 1

local function UpdateWinStreak(frame, textLabel, statsInstance)
	frame.Visible = statsInstance.Value >= MIN_WIN_STREAK_VISIBLE
	textLabel.Text = statsInstance.Value
end

local function SetUpWinStreakFire(gui, playerstats, player)
	local frame = gui:WaitForChild("WinStreakFireFrame")
	local textLabel = frame:WaitForChild("WinStreakTextLabel")

	local statsInstance = playerstats:WaitForChild(WIN_STREAK_INSTANT_NAME)
	if not statsInstance then return end

	UpdateWinStreak(frame, textLabel, statsInstance)

	local UpdateWinStreakConnection = statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateWinStreak(frame, textLabel, statsInstance)
	end)

	return UpdateWinStreakConnection
end

--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local LuckService_Client = require(ReplicatedStorage.Services.PlayerServices.LuckService_Client)

local function UpdateLuck(textLabel, statsInstance)
	local displayLuckPercentage = Utils.FormatDecimalAsPercentage(statsInstance.Value)

	textLabel.Text = "+" .. displayLuckPercentage .. " Luck"
	textLabel.Visible = statsInstance.Value > 0
end

local function SetUpTotalLuck(gui, player)
	local textLabel = gui:WaitForChild("TotalLuckTextLabel")

	local statsInstance = LuckService_Client.GetStatsInstance_TotalLuck(player)
	if not statsInstance then return end

	UpdateLuck(textLabel, statsInstance)

	local UpdateLuckConnection = statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateLuck(textLabel, statsInstance)
	end)

	return UpdateLuckConnection
end
--------------------------------------------------------------------------------------------------------------


--------------------------------------------------------------------------------------------------------------
-- Cash
local CASH_INSTANT_NAME = "Cash"
local CASH_LERP_DURATION = 1  -- total animation time

local function SetUpCash(gui, leaderstats, player)
	local textLabel = gui:WaitForChild("CashTextLabel")
	textLabel.Visible = true

	local statsInstance = leaderstats:WaitForChild(CASH_INSTANT_NAME)
	if not statsInstance then return end

	-- Local to this specific label
	local currentDisplayCashValue = 0
	local cashAnimationConnection = nil

	-- Update Cash Function
	local function UpdateCash(textLabel, cashValue)
		local roundedCashValue = math.floor(cashValue + 0.5)
		currentDisplayCashValue = roundedCashValue

		if roundedCashValue >= 0 then
			textLabel.Text = "$" .. Utils.FormatNumberWithCommas(roundedCashValue)
			textLabel.TextColor3 = Color3.fromRGB(0, 255, 0)
		else
			textLabel.Text = "-$" .. Utils.FormatNumberWithCommas(math.abs(roundedCashValue))
			textLabel.TextColor3 = Color3.fromRGB(255, 0, 0)
		end
	end

	-- Update cash animation function
	local function UpdateCashAnimation(startCashValue, endCashValue)
		if cashAnimationConnection then
			cashAnimationConnection:Disconnect()
			cashAnimationConnection = nil
		end

		local startTime = Utils.Now()

		cashAnimationConnection = RunService.RenderStepped:Connect(function()
			if not textLabel or not textLabel:IsDescendantOf(game) then
				cashAnimationConnection:Disconnect()
				cashAnimationConnection = nil
				return
			end

			local alpha = (Utils.Now() - startTime) / CASH_LERP_DURATION
			if alpha >= 1 then
				cashAnimationConnection:Disconnect()
				cashAnimationConnection = nil
				UpdateCash(textLabel, endCashValue)
				return
			end

			local displayCashValue = (endCashValue - startCashValue) * alpha + startCashValue
			UpdateCash(textLabel, displayCashValue)
		end)
	end

	UpdateCash(textLabel, statsInstance.Value)

	local UpdateCashConnection = statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateCashAnimation(currentDisplayCashValue, statsInstance.Value)
	end)

	return UpdateCashConnection
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function AttachGuiToCharacter(player, character)
	local isLocalPlayer = player == localPlayer

	local head = character:WaitForChild("Head")

	-- gui
	local gui = Character_BillboardGui:Clone()
	gui.Name = "Character_BillboardGui"
	gui.Adornee = head
	gui.Parent = character
	--gui.AlwaysOnTop = isLocalPlayer

	-- Disable all children
	for _, child in gui:GetChildren() do
		if not child:IsA("Frame") and not child:IsA("TextLabel") then continue end
		child.Visible = false
	end

	-- leaderstats
	local leaderstats = player:WaitForChild("leaderstats")
	if not leaderstats then
		warn("[CharacterOverhead_WorldUI] player did not have leaderstats")
		return
	end

	-- playerstats
	local playerstats = player:WaitForChild("playerstats")
	if not playerstats then
		warn("[CharacterOverhead_WorldUI] player did not have playerstats")
		return
	end

	-- Connections Set Upw
	local connections = {}

	-- For all players
	connections.UpdatePlayerNameConnection = SetUpPlayerName(gui, player)
	connections.UpdateWinStreakConnection = SetUpWinStreakFire(gui, playerstats, player)
	connections.UpdateLuckConnection = SetUpTotalLuck(gui, player)
	connections.UpdateCashConnection = SetUpCash(gui, leaderstats, player)

	return connections
end

local function SetUpGuiForPlayer(player)
	local connections = nil

	-- Attach to future character creations
	player.CharacterAdded:Connect(function(character)
		connections = AttachGuiToCharacter(player, character)
	end)

	-- If character is already created
	local character = player.Character
	if character then
		connections = AttachGuiToCharacter(player, character)
	end

	-- Disconnect when character is removed
	player.CharacterRemoving:Connect(function(character)
		if connections.UpdatePlayerNameConnection then
			connections.UpdatePlayerNameConnection:Disconnect()
			connections.UpdatePlayerNameConnection = nil
		end

		if connections.UpdateWinStreakConnection then
			connections.UpdateWinStreakConnection:Disconnect()
			connections.UpdateWinStreakConnection = nil
		end

		if connections.UpdateLuckConnection then
			connections.UpdateCashConnection:Disconnect()
			connections.UpdateCashConnection = nil
		end

		if connections.UpdateCashConnection then
			connections.UpdateCashConnection:Disconnect()
			connections.UpdateCashConnection = nil
		end
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	-- Attach to future players
	Players.PlayerAdded:Connect(SetUpGuiForPlayer)

	-- Attach to existing players
	for _, player in pairs(Players:GetPlayers()) do
		SetUpGuiForPlayer(player)
	end
end
--------------------------------------------------------------------------------------------------------------

return module
