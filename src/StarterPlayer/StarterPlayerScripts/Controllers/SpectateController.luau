--!strict
--@title: SpectateController
--[[@description:
	Auto-spectate for non-racers. During the Racing phase, anyone without a kart
	(benched by the spawn-pad cap, or joined mid-race) gets their camera attached
	to the race leader's kart instead of staring at the lobby. The target follows
	LapService's RacePositions broadcast (always the current 1st place); a small
	"Spectating <name>" chip says who you're watching. Restores the camera to your
	own Humanoid the moment the phase ends or you get a kart.

	The VISUALS are AUTHORED at StarterGui.SpectateHUD (a Root frame holding a hidden
	"Chip" TextLabel). This driver just finds the chip and drives its text/visibility;
	restyle freely in Studio. A missing GUI disables the HUD gracefully.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Shared
local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local HudScale = require(script.Parent:WaitForChild("HudScale"))

local SpectateController = {}

local player = Players.LocalPlayer
local gui: ScreenGui?
local chip: TextLabel?

local racing = false
local spectating = false
local leaderId: number? = nil

local function buildGui()
	-- Authored GUI (StarterGui.SpectateHUD). Missing → disable the HUD gracefully.
	local g = player:WaitForChild("PlayerGui"):WaitForChild("SpectateHUD", 10) :: ScreenGui?
	local root = g and g:FindFirstChild("Root")
	local c = root and root:FindFirstChild("Chip", true)
	if not (g and root and c and c:IsA("TextLabel")) then
		warn("[SpectateController] StarterGui.SpectateHUD missing expected structure; HUD disabled")
		return
	end
	gui = g
	chip = c
	-- Scale the chip to the viewport.
	HudScale.attach(root :: GuiObject)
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
	if chip then chip.Visible = false end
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
	if chip then
		chip.Text = `👁 Spectating {if owner then owner.Name else "the race"} — race in progress`
		chip.Visible = true
	end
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
	leaderId = if type(payload.order[1]) == "table" then payload.order[1].userId else nil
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
