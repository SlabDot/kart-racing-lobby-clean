--!strict
--@title: SpectateController
--[[@description:
	Spectator camera for anyone in a match without a kart (non-racers, late joins). During
	Racing their camera attaches to a racer's kart; they can cycle racers with ◀/▶ (arrow
	keys, gamepad bumpers, or on-screen buttons) or hold Auto to track the leader. A chip
	shows who's being watched and their standing. Camera restores when the phase ends or the
	local player gets a kart. Chip is authored at StarterGui.SpectateHUD; the cycle bar is
	built in code. Missing GUI disables the HUD gracefully.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ContextActionService = game:GetService("ContextActionService")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local HudScale = require(script.Parent.Parent:WaitForChild("Scripts"):WaitForChild("HudScale"))
local UI = require(script.Parent.Parent:WaitForChild("Scripts"):WaitForChild("UI"))

local SpectateController = {}

local player = Players.LocalPlayer
local gui: ScreenGui?
local chip: TextLabel?
local bar: Frame?

local racing = false
local spectating = false
local inputBound = false
-- false = locked to one racer (cycled to); true = always follow whoever leads.
local autoMode = true
local currentTargetId: number? = nil
-- Last full ranked standings from LapService (index 1 = leader), used to order the cycle.
local order: { any } = {}
-- Camera state captured the moment we start spectating, restored when we stop. The game is
-- GUI-only (CharacterAutoLoads = false) so there is usually no Humanoid to fall back to.
local savedCamType: Enum.CameraType? = nil
local savedCamCFrame: CFrame? = nil

local ACTION_PREV = "SpectatePrev"
local ACTION_NEXT = "SpectateNext"
local ACTION_AUTO = "SpectateAuto"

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

-- Racers that currently have a kart to watch, in standings order (leader first). Falls back
-- to a raw Karts scan before the first RacePositions tick lands.
local function spectatableTargets(): { { userId: number, name: string } }
	local list = {}
	for _, e in order do
		if type(e) == "table" and type(e.userId) == "number" and findKartByOwner(e.userId) then
			table.insert(list, { userId = e.userId, name = tostring(e.name or "Racer") })
		end
	end
	if #list == 0 then
		local kartsFolder = workspace:FindFirstChild("Karts")
		if kartsFolder then
			for _, kart in kartsFolder:GetChildren() do
				local owner = kart:GetAttribute("OwnerUserId")
				if kart:IsA("Model") and typeof(owner) == "number" then
					local p = Players:GetPlayerByUserId(owner)
					table.insert(list, { userId = owner, name = if p then p.Name else "Racer" })
				end
			end
		end
	end
	return list
end

-- Their 1-based place in the live standings, for the chip ("2 / 6").
local function rankOf(userId: number): (number?, number)
	for i, e in order do
		if type(e) == "table" and e.userId == userId then
			return i, #order
		end
	end
	return nil, #order
end

local function setBarVisible(visible: boolean)
	if bar then bar.Visible = visible end
end

local function updateChip(name: string)
	if not chip then return end
	local rank, total = rankOf(currentTargetId or -1)
	local place = if rank and total > 0 then ` · {rank}/{total}` else ""
	local mode = if autoMode then "🏁 Leader" else "👁 Spectating"
	chip.Text = `{mode}: {name}{place}`
	chip.Visible = true
end

-- Attach the camera to `entry`'s kart (only re-binds the subject when it actually changes,
-- so the default follow-cam keeps its momentum while tracking the same racer).
local function applyTarget(entry: { userId: number, name: string })
	local kart = findKartByOwner(entry.userId)
	local body = kart and kart:FindFirstChild("Body")
	if not (body and body:IsA("BasePart")) then return end

	local camera = workspace.CurrentCamera
	if not camera then return end

	if not spectating then
		savedCamType = camera.CameraType
		savedCamCFrame = camera.CFrame
	end
	if camera.CameraSubject ~= body then
		camera.CameraType = Enum.CameraType.Custom
		camera.CameraSubject = body
	end
	currentTargetId = entry.userId
	spectating = true
	UI.setContext("spectate", true)
	updateChip(entry.name)
end

local function restoreCamera()
	spectating = false
	UI.setContext("spectate", false)
	currentTargetId = nil
	autoMode = true
	setBarVisible(false)
	if chip then chip.Visible = false end

	local camera = workspace.CurrentCamera
	if not camera then return end
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		camera.CameraType = Enum.CameraType.Custom
		camera.CameraSubject = humanoid
		return
	end
	-- No character (GUI-only game): hand the camera back to whatever owned it before, so it
	-- doesn't stay welded to the kart we were watching.
	camera.CameraSubject = nil
	camera.CameraType = savedCamType or Enum.CameraType.Scriptable
	if camera.CameraType == Enum.CameraType.Scriptable and savedCamCFrame then
		camera.CFrame = savedCamCFrame
	end
end

-- Pick the camera target for the current frame. Auto → leader; locked → the cycled racer if
-- still in the race, else snap back to the leader.
local function refresh()
	if not racing then return end
	if findKartByOwner(player.UserId) then
		-- Raced from the start, or recovered a kart mid-race: never spectate.
		if spectating then restoreCamera() end
		return
	end

	local targets = spectatableTargets()
	if #targets == 0 then
		if chip then
			chip.Text = "👁 Spectating — waiting for racers"
			chip.Visible = true
		end
		setBarVisible(false)
		return
	end

	local chosen = targets[1]
	if not autoMode and currentTargetId then
		for _, e in targets do
			if e.userId == currentTargetId then
				chosen = e
				break
			end
		end
	end
	applyTarget(chosen)
	setBarVisible(true)
end

local function cycle(delta: number)
	if not (racing and spectating) then return end
	local targets = spectatableTargets()
	if #targets == 0 then return end
	autoMode = false
	local idx = 1
	for i, e in targets do
		if e.userId == currentTargetId then
			idx = i
			break
		end
	end
	idx = (idx - 1 + delta) % #targets + 1
	applyTarget(targets[idx])
end

local function setAuto()
	if not (racing and spectating) then return end
	autoMode = true
	refresh()
end

local function bindInput()
	if inputBound then return end
	inputBound = true
	ContextActionService:BindAction(ACTION_PREV, function(_, state)
		if state == Enum.UserInputState.Begin then cycle(-1) end
		return Enum.ContextActionResult.Sink
	end, false, Enum.KeyCode.Left, Enum.KeyCode.DPadLeft, Enum.KeyCode.ButtonL1)
	ContextActionService:BindAction(ACTION_NEXT, function(_, state)
		if state == Enum.UserInputState.Begin then cycle(1) end
		return Enum.ContextActionResult.Sink
	end, false, Enum.KeyCode.Right, Enum.KeyCode.DPadRight, Enum.KeyCode.ButtonR1)
	ContextActionService:BindAction(ACTION_AUTO, function(_, state)
		if state == Enum.UserInputState.Begin then setAuto() end
		return Enum.ContextActionResult.Sink
	end, false, Enum.KeyCode.Up, Enum.KeyCode.DPadUp, Enum.KeyCode.ButtonY)
end

local function unbindInput()
	if not inputBound then return end
	inputBound = false
	ContextActionService:UnbindAction(ACTION_PREV)
	ContextActionService:UnbindAction(ACTION_NEXT)
	ContextActionService:UnbindAction(ACTION_AUTO)
end

-- On-screen cycle bar (◀ Auto ▶), built in code under the authored Root so it works on
-- touch and without a keyboard. Inert if Root is missing.
local function buildBar(root: GuiObject)
	local frame = Instance.new("Frame")
	frame.Name = "SpectateBar"
	frame.AnchorPoint = Vector2.new(0.5, 1)
	frame.Position = UDim2.fromScale(0.5, 0.97)
	frame.Size = UDim2.fromOffset(260, 52)
	frame.BackgroundColor3 = Color3.fromRGB(18, 20, 30)
	frame.BackgroundTransparency = 0.25
	frame.BorderSizePixel = 0
	frame.Visible = false
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 10)
	corner.Parent = frame
	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Horizontal
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.VerticalAlignment = Enum.VerticalAlignment.Center
	layout.Padding = UDim.new(0, 8)
	layout.Parent = frame
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 8)
	pad.PaddingRight = UDim.new(0, 8)
	pad.Parent = frame

	local function makeButton(text: string, layoutOrder: number, onClick: () -> ()): TextButton
		local btn = Instance.new("TextButton")
		btn.Name = text
		btn.LayoutOrder = layoutOrder
		btn.Size = UDim2.fromOffset(72, 36)
		btn.BackgroundColor3 = Color3.fromRGB(34, 200, 255)
		btn.BackgroundTransparency = 0.1
		btn.AutoButtonColor = true
		btn.Text = text
		btn.TextColor3 = Color3.fromRGB(8, 12, 20)
		btn.TextScaled = true
		btn.Font = Enum.Font.GothamBold
		btn.BorderSizePixel = 0
		local bc = Instance.new("UICorner")
		bc.CornerRadius = UDim.new(0, 8)
		bc.Parent = btn
		local tp = Instance.new("UIPadding")
		tp.PaddingTop = UDim.new(0, 6)
		tp.PaddingBottom = UDim.new(0, 6)
		tp.Parent = btn
		btn.Activated:Connect(onClick)
		btn.Parent = frame
		return btn
	end

	makeButton("◀", 1, function() cycle(-1) end)
	makeButton("Auto", 2, setAuto)
	makeButton("▶", 3, function() cycle(1) end)

	frame.Parent = root
	bar = frame
end

local function buildGui()
	local g = player:WaitForChild("PlayerGui"):WaitForChild("SpectateHUD", 10) :: ScreenGui?
	local root = g and g:FindFirstChild("Root")
	local c = root and root:FindFirstChild("Chip", true)
	if not (g and root and c and c:IsA("TextLabel")) then
		warn("[SpectateController] StarterGui.SpectateHUD missing expected structure; HUD disabled")
		return
	end
	gui = g
	chip = c
	HudScale.attach(root :: GuiObject)
	buildBar(root :: GuiObject)
end

local function onRoundPhase(payload: any)
	if type(payload) ~= "table" then return end
	if payload.phase == Enums.Phase.Racing then
		racing = true
		autoMode = true
		currentTargetId = nil
		order = {}
		bindInput()
		refresh()
	else
		racing = false
		order = {}
		unbindInput()
		if spectating then
			restoreCamera()
		end
	end
end

local function onRacePositions(payload: any)
	if type(payload) ~= "table" or type(payload.order) ~= "table" then return end
	order = payload.order
	-- Standings moved: re-evaluate (leader change in auto, chip place in locked).
	refresh()
end

function SpectateController:Init()
	buildGui()
end

function SpectateController:Start()
	Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
	Network.OnClientEvent("RacePositions"):Connect(onRacePositions)

	-- Backstop the event stream: catches the local player gaining a kart, a watched racer
	-- despawning, and the very first frames before RacePositions starts ticking.
	task.spawn(function()
		while true do
			task.wait(0.5)
			if racing then
				refresh()
			end
		end
	end)
end

return SpectateController
