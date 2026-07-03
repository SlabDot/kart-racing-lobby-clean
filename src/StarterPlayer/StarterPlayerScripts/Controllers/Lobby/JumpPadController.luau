--@title: JumpPadController
--[[@description: World "jump pad" prompts. Parts tagged "JumpPad" (attrs Title / Action / Range)
	float the authored billboard (StarterGui.Lobby.JumpPadUI.Template) above them; drive the kart
	close and the "Press E" cue lights up. E fires the pad's InteractionController action (default
	"shop" → opens the lobby shop panel). Client-only. ]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local CollectionService = game:GetService("CollectionService")

local Controllers = script.Parent.Parent
local InteractionController = require(Controllers.InteractionController)
local UI = require(Controllers:WaitForChild("Scripts"):WaitForChild("UI"))

local TAG = "JumpPad"
local KEY = Enum.KeyCode.E
local DEFAULT_RANGE = 16
local ACCENT = Color3.fromRGB(160, 140, 255)

local JumpPadController = {}

local player = Players.LocalPlayer

type Pad = { gui: BillboardGui, title: TextLabel?, view: TextLabel?, near: boolean }
local pads: { [BasePart]: Pad } = {}
local nearPad: BasePart? = nil
local template: Frame?
local reopenGuard = false

local function hrp(): BasePart?
	local c = player.Character
	return c and c:FindFirstChild("HumanoidRootPart") :: BasePart?
end

local function bindPad(part: BasePart)
	if pads[part] or not template then
		return
	end
	local bb = Instance.new("BillboardGui")
	bb.Name = "JumpPadPrompt"
	bb.Size = UDim2.fromOffset(230, 116)
	bb.StudsOffsetWorldSpace = Vector3.new(0, 12, 0)
	bb.AlwaysOnTop = true
	bb.MaxDistance = 220
	bb.Adornee = part
	bb.Parent = player:WaitForChild("PlayerGui")

	local card = template:Clone()
	card.Visible = true
	card.AnchorPoint = Vector2.new(0.5, 0.5)
	card.Position = UDim2.fromScale(0.5, 0.5)
	card.Size = UDim2.fromScale(1, 1)
	card.Parent = bb

	local title = card:FindFirstChild("JumpPad") :: TextLabel?
	if title then
		title.Text = tostring(part:GetAttribute("Title") or "Shop")
	end
	local view = card:FindFirstChild("View") :: TextLabel?
	pads[part] = { gui = bb, title = title, view = view, near = false }
end

local function unbindPad(part: BasePart)
	local rec = pads[part]
	if rec then
		rec.gui:Destroy()
		pads[part] = nil
	end
	if nearPad == part then
		nearPad = nil
	end
end

local function refresh()
	local pos = hrp() and (hrp() :: BasePart).Position
	nearPad = nil
	local bestD = math.huge
	if pos then
		for part in pads do
			local range = tonumber(part:GetAttribute("Range")) or DEFAULT_RANGE
			local d = (part.Position - pos).Magnitude
			if d <= range and d < bestD then
				bestD = d
				nearPad = part
			end
		end
	end
	for part, rec in pads do
		local near = part == nearPad
		if rec.near ~= near then
			rec.near = near
			if rec.view then
				rec.view.Text = if near then "Press  E" else "View"
				rec.view.TextColor3 = if near then ACCENT else Color3.fromRGB(235, 235, 245)
			end
		end
	end
end

function JumpPadController:Init() end

function JumpPadController:Start()
	task.spawn(function()
		local holder = UI.wait("JumpPadUI", 10)
		template = holder and (holder:FindFirstChild("Template") :: Frame?)
		if not template then
			warn("[JumpPadController] StarterGui.Lobby.JumpPadUI.Template missing; jump pads disabled")
			return
		end

		for _, part in CollectionService:GetTagged(TAG) do
			if part:IsA("BasePart") then
				bindPad(part)
			end
		end
		CollectionService:GetInstanceAddedSignal(TAG):Connect(function(inst)
			if inst:IsA("BasePart") then
				bindPad(inst)
			end
		end)
		CollectionService:GetInstanceRemovedSignal(TAG):Connect(function(inst)
			if inst:IsA("BasePart") then
				unbindPad(inst)
			end
		end)

		local acc = 0
		RunService.RenderStepped:Connect(function(dt)
			acc += dt
			if acc < 0.12 then
				return
			end
			acc = 0
			refresh()
		end)
	end)

	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed or reopenGuard or input.KeyCode ~= KEY or not nearPad then
			return
		end
		local action = tostring(nearPad:GetAttribute("Action") or "shop")
		reopenGuard = true
		task.delay(0.6, function()
			reopenGuard = false
		end)
		InteractionController.open(action)
	end)
end

return JumpPadController
