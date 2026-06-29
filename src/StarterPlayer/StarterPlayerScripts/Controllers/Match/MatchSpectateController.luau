--!strict
--@title: MatchSpectateController
--[[@description:
	Lobby / multi-match spectator. With no kart of your own, press V (or the on-screen 👁 button) to
	watch live matches; the camera follows a racer and ◀/▶ cycle through them. Each pick tells the
	server (Spectate remote) to set our ViewMatchId to that kart's match layer, so we see/hear ONLY
	that match — LayerVisibilityController + server-side VFX scoping follow. Pressing V again restores
	the camera. Code-built chip + buttons; no authored GUI required. Loads in the lobby (NOT MatchOnly,
	unlike the legacy in-race SpectateController).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ContextActionService = game:GetService("ContextActionService")
local RunService = game:GetService("RunService")

local Network = require(ReplicatedStorage.Scripts.Network)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)

local MatchSpectateController = {}

local player = Players.LocalPlayer
local OWNER_ATTR = "OwnerUserId"

local spectating = false
local currentTargetId: number? = nil
local savedCamType: Enum.CameraType? = nil
local savedCamCFrame: CFrame? = nil

local gui: ScreenGui?
local chip: TextLabel?

local ACTION_PREV = "MatchSpectatePrev"
local ACTION_NEXT = "MatchSpectateNext"

local function findKartByOwner(ownerId: number): Model?
	return MatchScene.findByOwner(ownerId)
end

-- Every other-owner kart (real racers + bots), stable by userId so ◀/▶ are deterministic.
local function targets(): { { userId: number, name: string } }
	local list = {}
	for _, k in MatchScene.eachKart() do
		local oid = k:GetAttribute(OWNER_ATTR)
		if typeof(oid) == "number" and oid ~= player.UserId then
			local p = Players:GetPlayerByUserId(oid :: number)
			local name = if p then p.Name elseif k:GetAttribute("SimBot") then "Bot" else "Racer"
			table.insert(list, { userId = oid :: number, name = name })
		end
	end
	table.sort(list, function(a, b)
		return a.userId < b.userId
	end)
	return list
end

local function setChip(text: string)
	if chip then
		chip.Text = text
		chip.Visible = true
	end
end

local function follow(entry: { userId: number, name: string })
	local kart = findKartByOwner(entry.userId)
	local body = kart and kart:FindFirstChild("Body")
	if not (body and body:IsA("BasePart")) then
		return
	end
	local camera = workspace.CurrentCamera
	if not camera then
		return
	end
	if not spectating then
		savedCamType = camera.CameraType
		savedCamCFrame = camera.CFrame
	end
	camera.CameraType = Enum.CameraType.Custom
	camera.CameraSubject = body
	currentTargetId = entry.userId
	spectating = true
	-- Server sets our ViewMatchId to this kart's layer (visibility + VFX scope follow it).
	Network:FireServer("Spectate", "watch", entry.userId)
	setChip(`👁 {entry.name}   ◀ ▶`)
end

local function stop()
	if not spectating then
		return
	end
	spectating = false
	currentTargetId = nil
	Network:FireServer("Spectate", "stop")
	if chip then
		chip.Visible = false
	end
	ContextActionService:UnbindAction(ACTION_PREV)
	ContextActionService:UnbindAction(ACTION_NEXT)

	local camera = workspace.CurrentCamera
	if camera then
		camera.CameraSubject = nil
		camera.CameraType = savedCamType or Enum.CameraType.Scriptable
		if camera.CameraType == Enum.CameraType.Scriptable and savedCamCFrame then
			camera.CFrame = savedCamCFrame
		end
	end
end

local function cycle(delta: number)
	if not spectating then
		return
	end
	local list = targets()
	if #list == 0 then
		stop()
		return
	end
	local idx = 1
	for i, e in list do
		if e.userId == currentTargetId then
			idx = i
			break
		end
	end
	idx = (idx - 1 + delta) % #list + 1
	follow(list[idx])
end

local function bindCycle()
	ContextActionService:BindAction(ACTION_PREV, function(_, state)
		if state == Enum.UserInputState.Begin then
			cycle(-1)
		end
		return Enum.ContextActionResult.Sink
	end, false, Enum.KeyCode.Left, Enum.KeyCode.ButtonL1)
	ContextActionService:BindAction(ACTION_NEXT, function(_, state)
		if state == Enum.UserInputState.Begin then
			cycle(1)
		end
		return Enum.ContextActionResult.Sink
	end, false, Enum.KeyCode.Right, Enum.KeyCode.ButtonR1)
end

function MatchSpectateController.Toggle()
	if spectating then
		stop()
		return
	end
	if findKartByOwner(player.UserId) then
		setChip("Exit your kart to spectate")
		task.delay(1.5, function()
			if chip and not spectating then
				chip.Visible = false
			end
		end)
		return
	end
	local list = targets()
	if #list == 0 then
		setChip("No live matches to spectate")
		task.delay(1.5, function()
			if chip and not spectating then
				chip.Visible = false
			end
		end)
		return
	end
	bindCycle()
	follow(list[1])
end

local function buildGui()
	local g = Instance.new("ScreenGui")
	g.Name = "MatchSpectateHUD"
	g.ResetOnSpawn = false
	g.DisplayOrder = 6
	g.IgnoreGuiInset = true
	g.Parent = player:WaitForChild("PlayerGui")

	local bar = Instance.new("Frame")
	bar.AnchorPoint = Vector2.new(0.5, 1)
	bar.Position = UDim2.fromScale(0.5, 0.96)
	bar.Size = UDim2.fromOffset(340, 52)
	bar.BackgroundColor3 = Color3.fromRGB(18, 20, 30)
	bar.BackgroundTransparency = 0.2
	bar.BorderSizePixel = 0
	bar.Parent = g
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 12)
	corner.Parent = bar
	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Horizontal
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.VerticalAlignment = Enum.VerticalAlignment.Center
	layout.Padding = UDim.new(0, 8)
	layout.Parent = bar
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 10)
	pad.PaddingRight = UDim.new(0, 10)
	pad.Parent = bar

	local function button(text: string, order: number, onClick: () -> ()): TextButton
		local b = Instance.new("TextButton")
		b.LayoutOrder = order
		b.Size = UDim2.fromOffset(44, 36)
		b.BackgroundColor3 = Color3.fromRGB(34, 200, 255)
		b.BackgroundTransparency = 0.1
		b.Text = text
		b.TextColor3 = Color3.fromRGB(8, 12, 20)
		b.TextScaled = true
		b.Font = Enum.Font.GothamBold
		b.BorderSizePixel = 0
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(0, 8)
		c.Parent = b
		b.Activated:Connect(onClick)
		b.Parent = bar
		return b
	end

	button("◀", 1, function()
		cycle(-1)
	end)

	local label = Instance.new("TextLabel")
	label.LayoutOrder = 2
	label.Size = UDim2.fromOffset(180, 40)
	label.BackgroundTransparency = 1
	label.Text = "👁 Spectate (V)"
	label.TextColor3 = Color3.fromRGB(235, 240, 255)
	label.TextScaled = true
	label.Font = Enum.Font.GothamMedium
	label.Parent = bar
	chip = label

	button("▶", 3, function()
		cycle(1)
	end)
	button("👁", 4, function()
		MatchSpectateController.Toggle()
	end)

	gui = g
end

function MatchSpectateController:Init()
	buildGui()
end

function MatchSpectateController:Start()
	ContextActionService:BindAction("MatchSpectateToggle", function(_, state)
		if state == Enum.UserInputState.Begin then
			MatchSpectateController.Toggle()
		end
		return Enum.ContextActionResult.Pass
	end, false, Enum.KeyCode.V)

	-- Backstop (~3Hz): drop spectate if the watched kart vanishes (match ended) or we gain our own.
	local acc = 0
	RunService.Heartbeat:Connect(function(dt)
		if not spectating then
			return
		end
		acc += dt
		if acc < 0.3 then
			return
		end
		acc = 0
		if findKartByOwner(player.UserId) then
			stop()
			return
		end
		if currentTargetId and not findKartByOwner(currentTargetId) then
			cycle(1)
		end
	end)
end

return MatchSpectateController
