--@title: JumpPadController
--[[@description: World shop prompts. Parts tagged "JumpPad" get a Custom-styled ProximityPrompt —
	the engine handles distance (attr Range), line-of-sight (no showing through walls) and keyboard/
	gamepad input; we render StarterGui.Lobby.JumpPadUI.Template as a fixed-size screen card projected
	above the pad (JumpPad=Title, View=Desc, Point=the button to press). Triggering deep-links the kart
	garage to the pad's Tab/Target (attrs Title / Desc / Action / Tab / Target / Range). Client-only. ]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local CollectionService = game:GetService("CollectionService")
local ProximityPromptService = game:GetService("ProximityPromptService")
local Workspace = game:GetService("Workspace")

local Controllers = script:FindFirstAncestor("Controllers")
local InteractionController = require(Controllers.InteractionController)
local KartShowcaseController = require(Controllers:WaitForChild("Lobby"):WaitForChild("Garage"):WaitForChild("KartShowcaseController"))
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))

local TAG = "JumpPad"
local KEY = Enum.KeyCode.E
local GAMEPAD_KEY = Enum.KeyCode.ButtonX
local DEFAULT_RANGE = 28
local FLOAT = 9 -- studs above the pad centre the card floats

-- Console button glyph shown in "Point" when a gamepad is driving the prompt.
local BUTTON_TEXT: { [string]: string } = {
	ButtonX = "X",
	ButtonY = "Y",
	ButtonA = "A",
	ButtonB = "B",
	ButtonR1 = "RB",
	ButtonL1 = "LB",
}

local JumpPadController = {}

local player = Players.LocalPlayer

local prompts: { [BasePart]: ProximityPrompt } = {}
local screen: ScreenGui
local card: Frame?
local titleLabel: TextLabel?
local viewLabel: TextLabel?
local pointLabel: TextLabel?
local shownPart: BasePart? = nil
local pendingPop = false -- play the pop-in on the first frame the card is positioned (not at 0,0)
local reopenGuard = false

local function glyphFor(inputType: Enum.ProximityPromptInputType): string
	if inputType == Enum.ProximityPromptInputType.Gamepad then
		return BUTTON_TEXT[GAMEPAD_KEY.Name] or "A"
	elseif inputType == Enum.ProximityPromptInputType.Touch then
		return "TAP"
	end
	return UserInputService:GetStringForKeyCode(KEY)
end

-- Open the garage on the pad's tab/target (or hand any other action to InteractionController).
local function activate(part: BasePart)
	if reopenGuard then
		return
	end
	reopenGuard = true
	task.delay(0.5, function()
		reopenGuard = false
	end)
	local action = tostring(part:GetAttribute("Action") or "shop")
	if action == "garage" then
		-- OpenTo routes through MenuManager itself (closes the other panels, suppresses prompts).
		KartShowcaseController.OpenTo(part:GetAttribute("Tab"), part:GetAttribute("Target"))
	else
		InteractionController.open(action)
	end
end

local function bindPad(part: BasePart)
	if prompts[part] then
		return
	end
	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = "JumpPadPrompt"
	prompt.Style = Enum.ProximityPromptStyle.Custom
	prompt.RequiresLineOfSight = true -- hidden behind walls; only shows on approach with a clear view
	prompt.MaxActivationDistance = tonumber(part:GetAttribute("Range")) or DEFAULT_RANGE
	prompt.KeyboardKeyCode = KEY
	prompt.GamepadKeyCode = GAMEPAD_KEY
	prompt.HoldDuration = 0
	prompt.ClickablePrompt = false -- we render + tap-target the card ourselves
	prompt.ObjectText = tostring(part:GetAttribute("Title") or "Shop")
	prompt.ActionText = tostring(part:GetAttribute("Desc") or "")
	prompt.Parent = part
	prompts[part] = prompt
end

local function unbindPad(part: BasePart)
	local prompt = prompts[part]
	if prompt then
		prompt:Destroy()
		prompts[part] = nil
	end
	if shownPart == part then
		shownPart = nil
		if card then
			card.Visible = false
		end
	end
end

local function buildCard(template: Frame)
	screen = Instance.new("ScreenGui")
	screen.Name = "JumpPadPromptUI"
	screen.ResetOnSpawn = false
	screen.DisplayOrder = 6
	screen.Parent = player:WaitForChild("PlayerGui")

	local c = template:Clone()
	c.Visible = false
	c.AnchorPoint = Vector2.new(0.5, 1)
	c.Position = UDim2.fromOffset(0, 0)
	c.Size = UDim2.fromOffset(240, 120) -- fixed pixels; the template's UIAspectRatioConstraint holds ratio
	c.Parent = screen
	card = c

	titleLabel = c:FindFirstChild("JumpPad") :: TextLabel?
	viewLabel = c:FindFirstChild("View") :: TextLabel?
	local pointFrame = c:FindFirstChild("Point")
	pointLabel = pointFrame and pointFrame:FindFirstChild("Point") :: TextLabel?

	-- Full-card tap/click target so mouse + touch can trigger the prompt too (gamepad/keyboard go
	-- through the ProximityPrompt itself).
	local hit = Instance.new("TextButton")
	hit.Name = "Hit"
	hit.Size = UDim2.fromScale(1, 1)
	hit.BackgroundTransparency = 1
	hit.Text = ""
	hit.Selectable = false
	hit.ZIndex = 10
	hit.Parent = c
	hit.Activated:Connect(function()
		if shownPart then
			activate(shownPart)
		end
	end)
end

function JumpPadController:Init() end

function JumpPadController:Start()
	task.spawn(function()
		local holder = UI.wait("JumpPadUI", 10)
		local template = holder and (holder:FindFirstChild("Template") :: Frame?)
		if not template then
			warn("[JumpPadController] StarterGui.Lobby.JumpPadUI.Template missing; jump pads disabled")
			return
		end
		buildCard(template)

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

		RunService.RenderStepped:Connect(function()
			if not (shownPart and card) then
				return
			end
			local cam = Workspace.CurrentCamera
			if not cam then
				return
			end
			local world = shownPart.Position + Vector3.new(0, FLOAT, 0)
			local pos = cam:WorldToViewportPoint(world)
			if pos.Z <= 0 then -- behind the camera; an off-screen point just parks the card off-view
				card.Visible = false
				return
			end
			-- Gentle idle bob so a shown card breathes instead of sitting dead-still above the pad.
			local bob = math.sin(os.clock() * 2.2) * 4
			card.Position = UDim2.fromOffset(pos.X, pos.Y + bob)
			if pendingPop then
				pendingPop = false
				UIAnim.popIn(card) -- now that it's positioned, pop it in from the pad
			else
				card.Visible = true
			end
		end)
	end)

	-- The prompt engine decides WHEN a pad is shown (in Range + clear line of sight); we just paint
	-- the card for whichever pad it surfaces and tear it down when the pad hides.
	ProximityPromptService.PromptShown:Connect(function(prompt, inputType)
		if prompt.Name ~= "JumpPadPrompt" then
			return
		end
		local part = prompt.Parent
		if not (part and part:IsA("BasePart")) then
			return
		end
		shownPart = part
		pendingPop = true -- the render loop pops it once it's positioned above the pad
		if titleLabel then
			titleLabel.Text = tostring(part:GetAttribute("Title") or "Shop")
		end
		if viewLabel then
			viewLabel.Text = tostring(part:GetAttribute("Desc") or "View")
		end
		if pointLabel then
			pointLabel.Text = glyphFor(inputType)
		end
	end)

	ProximityPromptService.PromptHidden:Connect(function(prompt)
		if prompt.Name == "JumpPadPrompt" and prompt.Parent == shownPart then
			shownPart = nil
			pendingPop = false
			if card then
				card.Visible = false
			end
		end
	end)

	ProximityPromptService.PromptTriggered:Connect(function(prompt, plr)
		if prompt.Name ~= "JumpPadPrompt" or plr ~= player then
			return
		end
		local part = prompt.Parent
		if part and part:IsA("BasePart") then
			activate(part)
		end
	end)
end

return JumpPadController
