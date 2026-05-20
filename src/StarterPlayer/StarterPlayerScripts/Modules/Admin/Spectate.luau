-- Admin spectate: Shift+P toggles, ←/→ cycle players, Esc exits. Camera
-- follows the target's Humanoid; your own character stays where it is, just
-- the camera moves. Gated on Remotes.AdminIsAdmin so non-admins can't bind
-- the hotkey.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Remotes = require(ReplicatedStorage.Shared.Remotes)

local Spectate = {}

local TOGGLE_KEY = Enum.KeyCode.P  -- requires Shift held
local NEXT_KEY = Enum.KeyCode.Right
local PREV_KEY = Enum.KeyCode.Left
local EXIT_KEY = Enum.KeyCode.Escape

local player = Players.LocalPlayer
local camera = Workspace.CurrentCamera
local active = false
local currentIndex = 1
local hudGui, label

local function buildHud()
	local pg = player:WaitForChild("PlayerGui")
	hudGui = Instance.new("ScreenGui")
	hudGui.Name = "SpectateHud"
	hudGui.ResetOnSpawn = false
	hudGui.IgnoreGuiInset = true
	hudGui.DisplayOrder = 60
	hudGui.Enabled = false
	hudGui.Parent = pg

	local frame = Instance.new("Frame")
	frame.AnchorPoint = Vector2.new(0.5, 1)
	frame.Position = UDim2.new(0.5, 0, 1, -40)
	frame.Size = UDim2.new(0, 360, 0, 56)
	frame.BackgroundColor3 = Color3.fromRGB(20, 22, 28)
	frame.BackgroundTransparency = 0.1
	frame.BorderSizePixel = 0
	frame.Parent = hudGui
	local c = Instance.new("UICorner") c.CornerRadius = UDim.new(0, 8) c.Parent = frame
	local s = Instance.new("UIStroke") s.Color = Color3.fromRGB(120, 170, 255) s.Thickness = 1 s.Parent = frame

	label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.new(1, -20, 1, 0)
	label.Position = UDim2.new(0, 10, 0, 0)
	label.Text = ""
	label.TextColor3 = Color3.fromRGB(235, 240, 250)
	label.Font = Enum.Font.GothamMedium
	label.TextSize = 13
	label.TextWrapped = true
	label.Parent = frame
end

local function listSubjects()
	-- Everyone except the local player who currently has a Humanoid to follow.
	local list = {}
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= player and p.Character and p.Character:FindFirstChildOfClass("Humanoid") then
			table.insert(list, p)
		end
	end
	return list
end

local function updateHud(target, list)
	if not label then return end
	label.Text = string.format("Spectating: %s   (%d/%d)\n← prev · → next · Esc exit",
		target and target.Name or "(no one)", currentIndex, math.max(#list, 1))
end

local function focusOn(target)
	if not target or not target.Character then return end
	local humanoid = target.Character:FindFirstChildOfClass("Humanoid")
	if not humanoid then return end
	camera.CameraSubject = humanoid
	camera.CameraType = Enum.CameraType.Custom
end

local function restoreCamera()
	local char = player.Character
	local myHum = char and char:FindFirstChildOfClass("Humanoid")
	if myHum then
		camera.CameraSubject = myHum
	end
	camera.CameraType = Enum.CameraType.Custom
end

local function enterSpectate()
	local list = listSubjects()
	if #list == 0 then return end
	active = true
	currentIndex = math.clamp(currentIndex, 1, #list)
	hudGui.Enabled = true
	focusOn(list[currentIndex])
	updateHud(list[currentIndex], list)
end

local function exitSpectate()
	active = false
	if hudGui then hudGui.Enabled = false end
	restoreCamera()
end

local function cycle(delta)
	if not active then return end
	local list = listSubjects()
	if #list == 0 then exitSpectate() return end
	currentIndex = ((currentIndex - 1 + delta) % #list) + 1
	focusOn(list[currentIndex])
	updateHud(list[currentIndex], list)
end

local function checkAdmin()
	for _ = 1, 10 do
		local ok, result = pcall(function() return Remotes.AdminIsAdmin:InvokeServer() end)
		if ok then return result == true end
		task.wait(0.5)
	end
	return false
end

function Spectate.Init() end

function Spectate.Start()
	if not checkAdmin() then return end
	buildHud()

	UserInputService.InputBegan:Connect(function(input, processed)
		if processed then return end
		local shift = UserInputService:IsKeyDown(Enum.KeyCode.LeftShift)
			or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)

		if input.KeyCode == TOGGLE_KEY and shift then
			if active then exitSpectate() else enterSpectate() end
		elseif active and input.KeyCode == NEXT_KEY then
			cycle(1)
		elseif active and input.KeyCode == PREV_KEY then
			cycle(-1)
		elseif active and input.KeyCode == EXIT_KEY then
			exitSpectate()
		end
	end)

	-- If the currently-spectated player leaves or dies, advance.
	Players.PlayerRemoving:Connect(function()
		if active then task.defer(cycle, 0) end
	end)
end

return Spectate
