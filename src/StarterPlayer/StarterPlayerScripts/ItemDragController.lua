--[[
	ItemDragController — picks up items from the UI inventory and drops them
	on a world unit to equip.

	Public API:
	  ItemDragController.BeginItemDrag(itemBenchIndex, itemId)
	      Called by UI on mouse-down / touch-begin on an item slot.

	Behavior:
	  • Works in all phases (planning + combat).
	  • Spawns a "ghost" item icon that follows the cursor.
	  • While dragging, raycasts each frame and highlights any owned unit
	    under the cursor with a yellow SelectionBox.
	  • On release: if hovering an owned unit, fires EquipItem; otherwise
	    cancels silently.
	  • Server (ItemService.EquipItem) validates ownership / recipe rules.
	    Items equipped mid-combat update the unit's saved item list and
	    visuals but don't retro-apply to the active CombatSim instance —
	    stats were snapshotted at combat start (TFT-style).

	Self-initializes on first require — no wiring needed in Client.client.lua.
--]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Remotes      = require(ReplicatedStorage:WaitForChild("Remotes"))
local Items        = require(ReplicatedStorage:WaitForChild("Items"))
local EquipItem    = Remotes.Get("EquipItem")
local StateChanged = Remotes.Get("StateChanged")

local ItemDragController = {}

local LocalPlayer = Players.LocalPlayer
local dragging    -- { itemBenchIndex, itemId }
local hoverHL
local ghostGui      -- ScreenGui parent of ghostFrame + ghostTooltip
local ghostFrame    -- Frame following the cursor
local ghostTooltip  -- TextLabel shown when hovering an owned unit
local currentPhase = "planning"

-- ─── Ghost icon (cursor follower) ──────────────────────────────────────────

local function destroyGhost()
	if ghostGui then ghostGui:Destroy() end
	ghostGui, ghostFrame, ghostTooltip = nil, nil, nil
end

local function createGhost(itemId)
	destroyGhost()
	local def = Items.Get(itemId)
	if not def then return end

	ghostGui = Instance.new("ScreenGui")
	ghostGui.Name = "ItemDragGhost"
	ghostGui.ResetOnSpawn = false
	ghostGui.IgnoreGuiInset = true
	ghostGui.DisplayOrder = 1000
	ghostGui.Parent = LocalPlayer:WaitForChild("PlayerGui")

	-- Cursor-following icon.
	ghostFrame = Instance.new("Frame")
	ghostFrame.AnchorPoint = Vector2.new(0.5, 0.5)
	ghostFrame.Size = UDim2.fromOffset(44, 44)
	ghostFrame.BackgroundColor3 = def.color
	ghostFrame.BackgroundTransparency = 0.1
	ghostFrame.BorderSizePixel = 0
	ghostFrame.ZIndex = 2
	ghostFrame.Parent = ghostGui

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 6)
	corner.Parent = ghostFrame

	local stroke = Instance.new("UIStroke")
	stroke.Color = (def.kind == "completed")
		and Color3.fromRGB(255, 230, 120)
		or Color3.fromRGB(255, 255, 255)
	stroke.Thickness = 2
	stroke.Transparency = 0.1
	stroke.Parent = ghostFrame

	if def.kind == "completed" then
		local badge = Instance.new("TextLabel")
		badge.AnchorPoint = Vector2.new(1, 0)
		badge.Position = UDim2.new(1, -3, 0, 2)
		badge.Size = UDim2.fromOffset(14, 14)
		badge.BackgroundTransparency = 1
		badge.Text = "★"
		badge.Font = Enum.Font.GothamBold
		badge.TextSize = 14
		badge.TextColor3 = Color3.fromRGB(255, 230, 120)
		badge.TextStrokeTransparency = 0.2
		badge.Parent = ghostFrame
	end

	-- Hover preview tooltip — visible only when the cursor is over an owned
	-- unit. Tells the player what the item will do once equipped.
	ghostTooltip = Instance.new("TextLabel")
	ghostTooltip.Name = "Preview"
	ghostTooltip.AnchorPoint = Vector2.new(0, 0.5)
	ghostTooltip.Size = UDim2.fromOffset(220, 160)
	ghostTooltip.BackgroundColor3 = Color3.fromRGB(18, 22, 30)
	ghostTooltip.BackgroundTransparency = 0.05
	ghostTooltip.BorderSizePixel = 0
	ghostTooltip.Font = Enum.Font.Gotham
	ghostTooltip.TextSize = 13
	ghostTooltip.TextColor3 = Color3.fromRGB(235, 240, 248)
	ghostTooltip.TextWrapped = true
	ghostTooltip.TextXAlignment = Enum.TextXAlignment.Left
	ghostTooltip.TextYAlignment = Enum.TextYAlignment.Top
	ghostTooltip.Text = Items.FormatStats(def)
	ghostTooltip.Visible = false
	ghostTooltip.ZIndex = 3
	ghostTooltip.Parent = ghostGui

	local tooltipCorner = Instance.new("UICorner")
	tooltipCorner.CornerRadius = UDim.new(0, 5)
	tooltipCorner.Parent = ghostTooltip

	local tooltipStroke = Instance.new("UIStroke")
	tooltipStroke.Color = (def.kind == "completed")
		and Color3.fromRGB(255, 230, 120)
		or Color3.fromRGB(80, 100, 140)
	tooltipStroke.Thickness = 1
	tooltipStroke.Transparency = 0.15
	tooltipStroke.Parent = ghostTooltip

	local tooltipPad = Instance.new("UIPadding")
	tooltipPad.PaddingLeft = UDim.new(0, 8)
	tooltipPad.PaddingRight = UDim.new(0, 8)
	tooltipPad.PaddingTop = UDim.new(0, 6)
	tooltipPad.PaddingBottom = UDim.new(0, 6)
	tooltipPad.Parent = ghostTooltip
end

local function updateGhostPos()
	if not ghostFrame then return end
	local mp = UserInputService:GetMouseLocation()
	ghostFrame.Position = UDim2.fromOffset(mp.X, mp.Y - 36)
	if ghostTooltip then
		-- Tooltip pinned to the right of the icon, vertically centered.
		ghostTooltip.Position = UDim2.fromOffset(mp.X + 30, mp.Y - 36)
	end
end

local function setTooltipVisible(visible)
	if ghostTooltip then ghostTooltip.Visible = visible end
end

-- ─── World raycast helpers ─────────────────────────────────────────────────

local function findOwnedUnitModel(instance)
	local cur = instance
	while cur and cur ~= Workspace do
		if cur:IsA("Model") and cur:GetAttribute("OwnerUserId") == LocalPlayer.UserId then
			return cur
		end
		cur = cur.Parent
	end
	return nil
end

local function mouseRay()
	local cam = Workspace.CurrentCamera
	if not cam then return nil end
	local mp = UserInputService:GetMouseLocation()
	return cam:ScreenPointToRay(mp.X, mp.Y - 36)
end

local function raycast()
	local ray = mouseRay()
	if not ray then return nil end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = {}
	return Workspace:Raycast(ray.Origin, ray.Direction * 2000, params)
end

local function setHover(unitModel)
	if hoverHL then
		hoverHL:Destroy()
		hoverHL = nil
	end
	if unitModel and unitModel.PrimaryPart then
		hoverHL = Instance.new("SelectionBox")
		hoverHL.Adornee = unitModel.PrimaryPart
		hoverHL.LineThickness = 0.1
		hoverHL.Color3 = Color3.fromRGB(255, 200, 80)
		hoverHL.Transparency = 0.15
		hoverHL.SurfaceTransparency = 0.85
		hoverHL.Parent = Workspace.CurrentCamera
	end
end

-- ─── Drag lifecycle ────────────────────────────────────────────────────────

local function cancelDrag()
	if not dragging then return end
	dragging = nil
	setHover(nil)
	destroyGhost()
end

local function commitDrag()
	if not dragging then return end
	local hit = raycast()
	if hit then
		local unitModel = findOwnedUnitModel(hit.Instance)
		if unitModel then
			local uid = unitModel:GetAttribute("Uid")
			if uid then
				EquipItem:FireServer(dragging.itemBenchIndex, uid)
			end
		end
	end
	dragging = nil
	setHover(nil)
	destroyGhost()
end

local function isCommitInput(input)
	return input.UserInputType == Enum.UserInputType.MouseButton1
		or input.UserInputType == Enum.UserInputType.Touch
end

function ItemDragController.BeginItemDrag(itemBenchIndex, itemId)
	if type(itemBenchIndex) ~= "number" or not itemId then return end
	dragging = { itemBenchIndex = itemBenchIndex, itemId = itemId }
	createGhost(itemId)
	updateGhostPos()
end

function ItemDragController.IsDragging()
	return dragging ~= nil
end

-- ─── Self-init ─────────────────────────────────────────────────────────────

StateChanged.OnClientEvent:Connect(function(state)
	if state and state.phase then
		currentPhase = state.phase
	end
end)

UserInputService.InputEnded:Connect(function(input)
	if not dragging then return end
	if not isCommitInput(input) then return end
	commitDrag()
end)

RunService.RenderStepped:Connect(function()
	if not dragging then return end
	updateGhostPos()
	local hit = raycast()
	if not hit then
		setHover(nil)
		setTooltipVisible(false)
		return
	end
	local unit = findOwnedUnitModel(hit.Instance)
	setHover(unit)
	setTooltipVisible(unit ~= nil)
end)

return ItemDragController
