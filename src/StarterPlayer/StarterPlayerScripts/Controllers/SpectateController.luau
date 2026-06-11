--!strict
--@title: SpectateController
--[[@description:
	Auto-spectate for non-racers. During the Racing phase, anyone without a kart
	(benched by the spawn-pad cap, or joined mid-race) gets their camera attached
	to the race leader's kart instead of staring at the lobby. The target follows
	LapService's RacePositions broadcast (always the current 1st place); a small
	"Spectating <name>" chip says who you're watching. Restores the camera to your
	own Humanoid the moment the phase ends or you get a kart.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Shared
local Network = require(Shared.Network)
local Enums = require(Shared.Enums)

local SpectateController = {}

local player = Players.LocalPlayer
local gui: ScreenGui
local chip: TextLabel

local racing = false
local spectating = false
local leaderId: number? = nil

local function buildGui()
	gui = Instance.new("ScreenGui")
	gui.Name = "SpectateHUD"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 45
	gui.Parent = player:WaitForChild("PlayerGui")

	chip = Instance.new("TextLabel")
	chip.AnchorPoint = Vector2.new(0.5, 1)
	chip.Position = UDim2.new(0.5, 0, 1, -28)
	chip.Size = UDim2.new(0, 320, 0, 34)
	chip.BackgroundColor3 = Color3.fromRGB(14, 15, 22)
	chip.BackgroundTransparency = 0.3
	chip.BorderSizePixel = 0
	chip.Font = Enum.Font.GothamMedium
	chip.TextSize = 16
	chip.TextColor3 = Color3.fromRGB(210, 215, 230)
	chip.Text = ""
	chip.Visible = false
	chip.Parent = gui
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 17)
	corner.Parent = chip
end

local function findKartByOwner(ownerId: number): Model?
	local kartsFolder = workspace:FindFirstChild("Karts")
	if not kartsFolder then return nil end
	for _, kart in kartsFolder:GetChildren() do
		if kart:IsA("Model") and kart:GetAttribute("OwnerUserId") == ownerId then
			return kart
		end
	end
	return nil
end

local function restoreCamera()
	spectating = false
	chip.Visible = false
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local camera = workspace.CurrentCamera
	if camera and humanoid then
		camera.CameraType = Enum.CameraType.Custom
		camera.CameraSubject = humanoid
	end
end

-- Point the camera at whichever kart currently leads; falls back to any kart
-- so spectate still works before the first RacePositions tick lands.
local function retarget()
	local target: Model? = if leaderId then findKartByOwner(leaderId) else nil
	if not target then
		local kartsFolder = workspace:FindFirstChild("Karts")
		if kartsFolder then
			for _, kart in kartsFolder:GetChildren() do
				if kart:IsA("Model") and kart:GetAttribute("OwnerUserId") ~= nil then
					target = kart
					break
				end
			end
		end
	end
	if not target then
		return
	end
	local body = target:FindFirstChild("Body")
	if not (body and body:IsA("BasePart")) then
		return
	end
	local camera = workspace.CurrentCamera
	if camera then
		camera.CameraType = Enum.CameraType.Custom
		camera.CameraSubject = body
	end
	local ownerId = target:GetAttribute("OwnerUserId")
	local owner = if typeof(ownerId) == "number" then Players:GetPlayerByUserId(ownerId) else nil
	chip.Text = `👁 Spectating {if owner then owner.Name else "the race"} — race in progress`
	chip.Visible = true
	spectating = true
end

local function onRoundPhase(payload: any)
	if type(payload) ~= "table" then return end
	if payload.phase == Enums.Phase.Racing then
		racing = true
		leaderId = nil
	else
		racing = false
		leaderId = nil
		if spectating then
			restoreCamera()
		end
	end
end

local function onRacePositions(payload: any)
	if type(payload) ~= "table" or type(payload.order) ~= "table" then return end
	leaderId = payload.order[1]
end

function SpectateController:Init()
	buildGui()
end

function SpectateController:Start()
	Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
	Network.OnClientEvent("RacePositions"):Connect(onRacePositions)

	task.spawn(function()
		while true do
			task.wait(1)
			if not racing then
				continue
			end
			if findKartByOwner(player.UserId) then
				-- Got a kart (raced from the start, or mid-race recovery): never spectate.
				if spectating then
					restoreCamera()
				end
				continue
			end
			retarget()
		end
	end)
end

return SpectateController
