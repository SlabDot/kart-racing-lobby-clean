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
local TweenService = game:GetService("TweenService")

-- ── Carry-feel tunables ──────────────────────────────────────────────────
-- The ghost trails the cursor through a damped lerp (small lag = weight),
-- pops in with a back-ease overshoot, and on commit shrinks while flying
-- to the target unit's screen position. Cancel fades out in place so a
-- mis-click doesn't snap the ghost into the void.
local GHOST_FOLLOW_TAU      = 0.04  -- cursor-follow smoothing (s)
local GHOST_FADE_IN_DUR     = 0.10  -- pop-in
local GHOST_FADE_OUT_DUR    = 0.12  -- mis-click fade
local GHOST_FLY_DUR         = 0.18  -- fly-to-unit on commit
local GHOST_FLY_FOLLOW_TAU  = 0.06  -- looser lerp during fly (unit may move)
local GHOST_BASE_SIZE       = 44
local GHOST_POP_FROM        = 22
local GHOST_FLY_TO          = 16
local GHOST_INSET_OFFSET    = 36    -- matches the cursor offset used elsewhere

local Remotes      = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))
local Items        = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Items"))
local SoundManager = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("SoundManager"))
local EquipItem    = Remotes.Get("EquipItem")
local StateChanged = Remotes.Get("StateChanged")

local ItemDragController = {}

local LocalPlayer = Players.LocalPlayer
local dragging    -- { itemBenchIndex, itemId }
local hoverHL
local ghostGui      -- ScreenGui parent of ghostFrame + ghostTooltip
local ghostFrame    -- Frame following the cursor
local ghostStroke   -- UIStroke on the ghost (tween its transparency together with the frame)
local ghostTooltip  -- TextLabel shown when hovering an owned unit
local ghostCurrentPos  -- Vector2: smoothed screen position, nil = snap on first frame
local ghostFlying = false  -- true while a fly-to-unit animation is driving the ghost
local currentPhase = "planning"

-- ─── Ghost icon (cursor follower) ──────────────────────────────────────────

local function destroyGhost()
	if ghostGui then ghostGui:Destroy() end
	ghostGui, ghostFrame, ghostStroke, ghostTooltip = nil, nil, nil, nil
	ghostCurrentPos = nil
	ghostFlying = false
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

	-- Cursor-following icon. Starts collapsed + transparent and pops to
	-- full size via a Back/Out tween so the icon feels picked up rather
	-- than teleported under the cursor.
	ghostFrame = Instance.new("Frame")
	ghostFrame.AnchorPoint = Vector2.new(0.5, 0.5)
	ghostFrame.Size = UDim2.fromOffset(GHOST_POP_FROM, GHOST_POP_FROM)
	ghostFrame.BackgroundColor3 = def.color
	ghostFrame.BackgroundTransparency = 1
	ghostFrame.BorderSizePixel = 0
	ghostFrame.ZIndex = 2
	ghostFrame.Parent = ghostGui

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 6)
	corner.Parent = ghostFrame

	ghostStroke = Instance.new("UIStroke")
	ghostStroke.Color = (def.kind == "completed")
		and Color3.fromRGB(255, 230, 120)
		or Color3.fromRGB(255, 255, 255)
	ghostStroke.Thickness = 2
	ghostStroke.Transparency = 1
	ghostStroke.Parent = ghostFrame

	local popInfo = TweenInfo.new(GHOST_FADE_IN_DUR, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
	TweenService:Create(ghostFrame, popInfo, {
		Size = UDim2.fromOffset(GHOST_BASE_SIZE, GHOST_BASE_SIZE),
		BackgroundTransparency = 0.1,
	}):Play()
	TweenService:Create(ghostStroke, popInfo, { Transparency = 0.1 }):Play()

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

-- Apply the smoothed ghost position to the frame + tooltip. Called both
-- during cursor-follow and during the commit fly-to-unit animation.
local function applyGhostPos(pos)
	if not ghostFrame then return end
	ghostFrame.Position = UDim2.fromOffset(pos.X, pos.Y)
	if ghostTooltip then
		ghostTooltip.Position = UDim2.fromOffset(pos.X + 30, pos.Y)
	end
end

-- Damped lerp toward the cursor. First frame snaps so the pop-in starts
-- at the click point, not at (0,0). Skipped when ghostFlying owns position.
local function updateGhostFollow(dt)
	if not ghostFrame or ghostFlying then return end
	local mp = UserInputService:GetMouseLocation()
	local target = Vector2.new(mp.X, mp.Y - GHOST_INSET_OFFSET)
	if not ghostCurrentPos then
		ghostCurrentPos = target
	else
		local alpha = 1 - math.exp(-dt / GHOST_FOLLOW_TAU)
		ghostCurrentPos = ghostCurrentPos:Lerp(target, alpha)
	end
	applyGhostPos(ghostCurrentPos)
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

-- Same-instance fast path: setHover runs every RenderStepped while
-- dragging, so without this guard we were destroying + recreating the
-- SelectionBox on every frame the cursor was over a unit.
local function setHover(unitModel)
	local targetAdornee = unitModel and unitModel.PrimaryPart or nil
	if hoverHL and hoverHL.Adornee == targetAdornee then return end
	if hoverHL then
		hoverHL:Destroy()
		hoverHL = nil
	end
	if targetAdornee then
		hoverHL = Instance.new("SelectionBox")
		hoverHL.Adornee = targetAdornee
		hoverHL.LineThickness = 0.1
		hoverHL.Color3 = Color3.fromRGB(255, 200, 80)
		hoverHL.Transparency = 0.15
		hoverHL.SurfaceTransparency = 0.85
		hoverHL.Parent = Workspace.CurrentCamera
	end
end

-- ─── Drag lifecycle ────────────────────────────────────────────────────────

-- Detach the current ghost instances from the module-level handles so a
-- new drag starting mid-teardown gets a fresh ghost. Returns the captured
-- triplet (gui, frame, stroke) for the caller's tween to operate on.
local function detachGhost()
	local gui, frame, stroke = ghostGui, ghostFrame, ghostStroke
	if ghostTooltip then ghostTooltip.Visible = false end
	ghostGui, ghostFrame, ghostStroke, ghostTooltip = nil, nil, nil, nil
	ghostCurrentPos = nil
	return gui, frame, stroke
end

-- Fade-out + destroy. Used when the player releases over empty space —
-- the ghost shrinks and fades in place instead of vanishing on the spot.
local function fadeOutAndDestroy()
	local gui, frame, stroke = detachGhost()
	if not (gui and frame) then if gui then gui:Destroy() end return end
	local info = TweenInfo.new(GHOST_FADE_OUT_DUR, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
	TweenService:Create(frame, info, {
		Size = UDim2.fromOffset(GHOST_POP_FROM, GHOST_POP_FROM),
		BackgroundTransparency = 1,
	}):Play()
	if stroke then TweenService:Create(stroke, info, { Transparency = 1 }):Play() end
	task.delay(GHOST_FADE_OUT_DUR, function()
		if gui and gui.Parent then gui:Destroy() end
	end)
end

-- Commit animation: ghost shrinks while flying toward the target unit's
-- screen-projected position, then disappears. Server-side EquipItem has
-- already fired by the time we get here — this is decorative.
local function flyGhostToUnitAndDestroy(unitModel)
	local gui, frame, stroke = detachGhost()
	if not (gui and frame and unitModel and unitModel.PrimaryPart) then
		if gui then gui:Destroy() end
		return
	end
	ghostFlying = true
	local info = TweenInfo.new(GHOST_FLY_DUR, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
	TweenService:Create(frame, info, {
		Size = UDim2.fromOffset(GHOST_FLY_TO, GHOST_FLY_TO),
		BackgroundTransparency = 1,
	}):Play()
	if stroke then TweenService:Create(stroke, info, { Transparency = 1 }):Play() end

	-- Position-track the unit each frame in case it moves (combat shoves,
	-- replication drift). Loose lerp (~0.06s) keeps the arc smooth.
	local startT = os.clock()
	local pos = Vector2.new(frame.Position.X.Offset, frame.Position.Y.Offset)
	local conn
	conn = RunService.RenderStepped:Connect(function(dt)
		local t = os.clock() - startT
		local cam = Workspace.CurrentCamera
		local stillAlive = unitModel.Parent and unitModel.PrimaryPart and cam
		if t >= GHOST_FLY_DUR or not stillAlive or not frame.Parent then
			if conn then conn:Disconnect() end
			ghostFlying = false
			if gui and gui.Parent then gui:Destroy() end
			return
		end
		local sp = cam:WorldToViewportPoint(unitModel.PrimaryPart.Position)
		local target = Vector2.new(sp.X, sp.Y - GHOST_INSET_OFFSET)
		local alpha = 1 - math.exp(-dt / GHOST_FLY_FOLLOW_TAU)
		pos = pos:Lerp(target, alpha)
		frame.Position = UDim2.fromOffset(pos.X, pos.Y)
	end)
end

local function cancelDrag()
	if not dragging then return end
	dragging = nil
	setHover(nil)
	fadeOutAndDestroy()
end

local function commitDrag()
	if not dragging then return end
	local hit = raycast()
	local unitModel = hit and findOwnedUnitModel(hit.Instance) or nil
	if unitModel then
		local uid = unitModel:GetAttribute("Uid")
		if uid then
			EquipItem:FireServer(dragging.itemBenchIndex, uid)
			SoundManager.play("equip")
		end
		dragging = nil
		setHover(nil)
		flyGhostToUnitAndDestroy(unitModel)
	else
		dragging = nil
		setHover(nil)
		fadeOutAndDestroy()
	end
end

local function isCommitInput(input)
	return input.UserInputType == Enum.UserInputType.MouseButton1
		or input.UserInputType == Enum.UserInputType.Touch
end

function ItemDragController.BeginItemDrag(itemBenchIndex, itemId)
	if type(itemBenchIndex) ~= "number" or not itemId then return end
	dragging = { itemBenchIndex = itemBenchIndex, itemId = itemId }
	SoundManager.play("pickup")
	createGhost(itemId)
	-- Snap to the cursor on the very first frame so the pop-in starts at
	-- the click point rather than wherever the previous drag ended.
	local mp = UserInputService:GetMouseLocation()
	ghostCurrentPos = Vector2.new(mp.X, mp.Y - GHOST_INSET_OFFSET)
	applyGhostPos(ghostCurrentPos)
end

function ItemDragController.IsDragging()
	return dragging ~= nil
end

-- Drop a carried item silently. Used for phase / mode transitions; mirrors
-- DragController.CancelDrag. The item stays on the bench server-side — only
-- the in-flight ghost is cleared.
function ItemDragController.CancelDrag()
	cancelDrag()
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

RunService.RenderStepped:Connect(function(dt)
	if not dragging then return end
	updateGhostFollow(dt)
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
