--@title: InteractionController
--[[@description: Lobby "press Q" proximity prompts. Shows a [Q] badge near interactables —
	parts tagged "LobbyInteract" (attrs Prompt/Action/Range) or code-driven context prompts
	(setContext) — and opens the panel a controller registered via registerPanel(action, fn). ]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local CollectionService = game:GetService("CollectionService")

local MenuManager = require(script.Parent:WaitForChild("Shared"):WaitForChild("MenuManager"))

local TAG = "LobbyInteract"
local DEFAULT_RANGE = 14
local KEY = Enum.KeyCode.Q
-- Per-action key overrides; anything not listed uses KEY. The kart switch (training)
-- is on M by request, so the rest of the lobby prompts stay on Q.
local ACTION_KEYS: { [string]: Enum.KeyCode } = {
	["kart-switch"] = Enum.KeyCode.M,
}
local function keyFor(action: string?): Enum.KeyCode
	return (action and ACTION_KEYS[action]) or KEY
end
local ACCENT = Color3.fromRGB(120, 90, 255)

local InteractionController = {}

local player = Players.LocalPlayer
local panels: { [string]: () -> () } = {}
type Context = { prompt: string, action: string }
local contexts: { [string]: Context } = {}

-- Panels that route through MenuManager (every lobby panel + the kart menus, all group "panel")
-- suppress prompts just by being open — no open/close bookkeeping to get out of sync. `suppressed`
-- is only for the training panels, which own their own visibility.
local suppressed = false
local function isSuppressed(): boolean
	return suppressed or MenuManager.groupOpen("panel")
end

local activeAction: string? = nil

local billboard: BillboardGui
local hintGui: ScreenGui
local worldLabel: TextLabel
local hintLabel: TextLabel
local worldKeycap: TextLabel
local hintKeycap: TextLabel

-- "[Q]  <text>" keycap + label, reused for both the world billboard and the hint.
-- Returns (label, keycap) so the caller can retitle the keycap per active action.
local function makeBadge(parent: GuiObject): (TextLabel, TextLabel)
	local row = Instance.new("Frame")
	row.Size = UDim2.fromScale(1, 1)
	row.BackgroundColor3 = Color3.fromRGB(15, 17, 26)
	row.BackgroundTransparency = 0.1
	row.BorderSizePixel = 0
	row.Parent = parent
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 10)
	corner.Parent = row
	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Horizontal
	layout.VerticalAlignment = Enum.VerticalAlignment.Center
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.Padding = UDim.new(0, 8)
	layout.Parent = row
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 10)
	pad.PaddingRight = UDim.new(0, 14)
	pad.Parent = row

	local keycap = Instance.new("TextLabel")
	keycap.Size = UDim2.fromScale(0.32, 0.7)
	keycap.SizeConstraint = Enum.SizeConstraint.RelativeYY
	keycap.BackgroundColor3 = ACCENT
	keycap.Text = "Q"
	keycap.TextColor3 = Color3.fromRGB(255, 255, 255)
	keycap.TextScaled = true
	keycap.Font = Enum.Font.GothamBold
	keycap.LayoutOrder = 1
	keycap.Parent = row
	local kc = Instance.new("UICorner")
	kc.CornerRadius = UDim.new(0, 6)
	kc.Parent = keycap

	local label = Instance.new("TextLabel")
	label.AutomaticSize = Enum.AutomaticSize.X
	label.Size = UDim2.fromScale(0, 0.7)
	label.BackgroundTransparency = 1
	label.Text = "Interact"
	label.TextColor3 = Color3.fromRGB(235, 235, 245)
	label.TextScaled = true
	label.Font = Enum.Font.GothamMedium
	label.LayoutOrder = 2
	label.Parent = row
	return label, keycap
end

local function buildGuis()
	billboard = Instance.new("BillboardGui")
	billboard.Name = "InteractPrompt"
	billboard.Size = UDim2.fromOffset(200, 46)
	billboard.StudsOffsetWorldSpace = Vector3.new(0, 4, 0)
	billboard.AlwaysOnTop = true
	billboard.Enabled = false
	billboard.Parent = player:WaitForChild("PlayerGui")
	worldLabel, worldKeycap = makeBadge(billboard)

	hintGui = Instance.new("ScreenGui")
	hintGui.Name = "InteractHint"
	hintGui.ResetOnSpawn = false
	hintGui.IgnoreGuiInset = true
	hintGui.Enabled = false
	hintGui.Parent = player:WaitForChild("PlayerGui")
	local frame = Instance.new("Frame")
	frame.AnchorPoint = Vector2.new(0.5, 1)
	frame.Position = UDim2.new(0.5, 0, 1, -120)
	frame.Size = UDim2.fromOffset(260, 46)
	frame.BackgroundTransparency = 1
	frame.Parent = hintGui
	hintLabel, hintKeycap = makeBadge(frame)
end

-- nearest tagged part within its range, or nil
local function nearestWorld(): (BasePart?, string?, string?)
	local character = player.Character
	local hrp = character and character:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not hrp then
		return nil, nil, nil
	end
	local pos = hrp.Position
	local best: BasePart?, bestPrompt, bestAction = nil, nil, nil
	local bestDist = math.huge
	for _, inst in CollectionService:GetTagged(TAG) do
		if inst:IsA("BasePart") then
			local range = inst:GetAttribute("Range") or DEFAULT_RANGE
			local d = (inst.Position - pos).Magnitude
			if d <= range and d < bestDist then
				bestDist = d
				best = inst
				bestPrompt = tostring(inst:GetAttribute("Prompt") or "Interact")
				bestAction = inst:GetAttribute("Action")
			end
		end
	end
	if best and type(bestAction) == "string" then
		return best, bestPrompt, bestAction
	end
	return nil, nil, nil
end

local function firstContext(): Context?
	for _, ctx in contexts do
		return ctx
	end
	return nil
end

local function refresh()
	if isSuppressed() then
		billboard.Enabled = false
		hintGui.Enabled = false
		activeAction = nil
		return
	end
	local part, prompt, action = nearestWorld()
	if part then
		worldLabel.Text = prompt :: string
		worldKeycap.Text = keyFor(action).Name
		billboard.Adornee = part
		billboard.Enabled = true
		hintGui.Enabled = false
		activeAction = action
		return
	end
	billboard.Enabled = false
	local ctx = firstContext()
	if ctx then
		hintLabel.Text = ctx.prompt
		hintKeycap.Text = keyFor(ctx.action).Name
		hintGui.Enabled = true
		activeAction = ctx.action
	else
		hintGui.Enabled = false
		activeAction = nil
	end
end

-- PUBLIC

function InteractionController.registerPanel(action: string, openFn: () -> ())
	panels[action] = openFn
end

-- Set (prompt ~= nil) or clear (prompt == nil) a code-driven prompt with no world part.
function InteractionController.setContext(id: string, prompt: string?, action: string?)
	if prompt and action then
		contexts[id] = { prompt = prompt, action = action }
	else
		contexts[id] = nil
	end
end

-- Panels call this when they close so prompts resume + Q re-arms.
function InteractionController.notifyClosed()
	suppressed = false
end

-- Panels opened outside the Q flow (e.g. hotbar buttons) call this to hide prompts while up.
function InteractionController.suppress()
	suppressed = true
	billboard.Enabled = false
	hintGui.Enabled = false
end

function InteractionController.open(action: string)
	local openFn = panels[action]
	if not openFn then
		warn(`[InteractionController] no panel registered for action {action}`)
		return
	end
	suppressed = true
	billboard.Enabled = false
	hintGui.Enabled = false
	openFn()
end

function InteractionController:Init()
	buildGuis()
end

function InteractionController:Start()
	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed or isSuppressed() or not activeAction then
			return
		end
		if input.KeyCode == keyFor(activeAction) then
			InteractionController.open(activeAction)
		end
	end)

	local acc = 0
	RunService.RenderStepped:Connect(function(dt)
		acc += dt
		if acc < 0.15 then
			return
		end
		acc = 0
		refresh()
	end)
end

return InteractionController
