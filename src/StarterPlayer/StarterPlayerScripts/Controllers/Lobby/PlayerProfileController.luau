--@title: PlayerProfileController
--[[@description: Hover/target another player in the lobby to outline them and show a "view
	profile" prompt, then open a card with their name, level, wins, win rate and most-played kart +
	abilities (served by ProfileService over "ProfileRequest"). Cross-platform targeting: mouse on
	desktop (double-click), screen-centre on gamepad (Ⓨ), tap-to-select then tap-again on touch.
	The card is a code-built ScreenGui (PlayerProfileUI) over a Lighting blur (Scripts.Blur). ]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local Blur = require(script.Parent.Parent:WaitForChild("Scripts"):WaitForChild("Blur"))

local PlayerProfileController = {}

local player = Players.LocalPlayer
local camera = workspace.CurrentCamera

local MAX_DISTANCE = 90
local DOUBLE_TAP_WINDOW = 0.4
local ACCENT = Color3.fromRGB(120, 90, 255)

local DEBUG = true
local function dprint(...)
	if DEBUG then
		print("[PlayerProfile]", ...)
	end
end

local mouse = player:GetMouse()

local target: Player? = nil
local cardOpen = false
local highlight: Highlight
local promptGui: BillboardGui
local promptLabel: TextLabel

-- double-input tracking (desktop double-click / touch tap-again)
local lastTapTarget: Player? = nil
local lastTapAt = 0

-- card refs
local cardGui: ScreenGui
local card: Frame
local avatar: ImageLabel
local nameLabel: TextLabel
local userLabel: TextLabel
local levelLabel: TextLabel
local winsLabel: TextLabel
local rateLabel: TextLabel
local playedRow: Frame
local playedTemplate: Frame

local function isGamepadMode(): boolean
	return UserInputService:GetLastInputType().Name:find("Gamepad") ~= nil
end

local function playerFromInstance(inst: Instance?): Player?
	local model = inst and inst:FindFirstAncestorOfClass("Model")
	while model do
		local p = Players:GetPlayerFromCharacter(model)
		if p then
			return p
		end
		model = model:FindFirstAncestorOfClass("Model")
	end
	return nil
end

local function withinRange(other: Player): boolean
	local myRoot = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
	local theirRoot = other.Character and other.Character:FindFirstChild("HumanoidRootPart")
	if not (myRoot and theirRoot) then
		return false
	end
	return (myRoot.Position - theirRoot.Position).Magnitude <= MAX_DISTANCE
end

-- Every present player's character (the local one included), as a raycast whitelist.
local function characterFilter(): { Instance }
	local list: { Instance } = {}
	for _, p in Players:GetPlayers() do
		if p.Character then
			table.insert(list, p.Character)
		end
	end
	return list
end

-- Cast along a ray that ONLY collides with player characters — scenery never blocks it. The
-- caller's withinRange() enforces the distance cap, so a far/through-wall hit is dropped there.
local function castForPlayer(origin: Vector3, direction: Vector3): Player?
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Include
	params.FilterDescendantsInstances = characterFilter()
	local hit = workspace:Raycast(origin, direction.Unit * MAX_DISTANCE, params)
	return hit and playerFromInstance(hit.Instance) or nil
end

local function raycastPlayerAt(screenPos: Vector2): Player?
	local r = camera:ViewportPointToRay(screenPos.X, screenPos.Y)
	return castForPlayer(r.Origin, r.Direction)
end

-- Pointer-mode hover target. Casts a manual ray rather than reading mouse.Target, which silently
-- excludes the LOCAL player's own character (so self-hover would never resolve). Gamepad aims
-- screen-centre. Touch returns nil here and selects via taps instead.
local lastHoverLog: string? = nil
local function hoverTarget(): Player?
	local lit = UserInputService:GetLastInputType()
	if lit == Enum.UserInputType.Touch then
		return nil
	end
	local ray
	if isGamepadMode() then
		local vp = camera.ViewportSize
		ray = camera:ViewportPointToRay(vp.X / 2, vp.Y / 2)
	else
		ray = mouse.UnitRay
	end
	local other = castForPlayer(ray.Origin, ray.Direction)
	if DEBUG then
		local raw = other and other.Name or "nil"
		if raw ~= lastHoverLog then
			lastHoverLog = raw
			dprint("hover ray -> player:", raw)
		end
	end
	return other
end

local function promptText(): string
	if isGamepadMode() then
		return "Press  Ⓨ  to view profile"
	end
	if UserInputService.TouchEnabled and not UserInputService.MouseEnabled then
		return "Tap again to view profile"
	end
	return "Double tap to view profile"
end

local function clearTarget()
	target = nil
	highlight.Adornee = nil
	promptGui.Enabled = false
end

local function setTarget(other: Player?)
	if other == target then
		return
	end
	target = other
	local char = other and other.Character
	if not (other and char) then
		clearTarget()
		return
	end
	highlight.Adornee = char
	promptGui.Adornee = char:FindFirstChild("HumanoidRootPart") or char:FindFirstChild("Head")
	promptLabel.Text = promptText()
	promptGui.Enabled = promptGui.Adornee ~= nil
	dprint(`target -> {other.Name} (prompt adornee {promptGui.Adornee and promptGui.Adornee.Name or "nil"}, enabled {promptGui.Enabled})`)
end

-- WORLD GUIS ----------------------------------------------------------------

local function buildWorldGuis(gui: Instance)
	highlight = Instance.new("Highlight")
	highlight.Name = "ProfileHover"
	highlight.FillColor = Color3.fromRGB(255, 255, 255)
	highlight.FillTransparency = 0.6 -- translucent white wash over the whole body ("glass")
	highlight.OutlineColor = Color3.fromRGB(255, 255, 255)
	highlight.OutlineTransparency = 0
	highlight.DepthMode = Enum.HighlightDepthMode.Occluded
	highlight.Parent = gui

	promptGui = Instance.new("BillboardGui")
	promptGui.Name = "ProfilePrompt"
	promptGui.Size = UDim2.fromOffset(220, 40)
	promptGui.StudsOffset = Vector3.new(0, 0, 0) -- centred on the body (adorned to HumanoidRootPart)
	promptGui.AlwaysOnTop = true
	promptGui.Enabled = false
	promptGui.Parent = gui

	local pill = Instance.new("Frame")
	pill.Size = UDim2.fromScale(1, 1)
	pill.BackgroundColor3 = Color3.fromRGB(15, 17, 26)
	pill.BackgroundTransparency = 0.1
	pill.BorderSizePixel = 0
	pill.Parent = promptGui
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 10)
	corner.Parent = pill
	local stroke = Instance.new("UIStroke")
	stroke.Color = ACCENT
	stroke.Thickness = 1.5
	stroke.Transparency = 0.3
	stroke.Parent = pill

	promptLabel = Instance.new("TextLabel")
	promptLabel.Size = UDim2.fromScale(1, 1)
	promptLabel.BackgroundTransparency = 1
	promptLabel.Text = ""
	promptLabel.TextColor3 = Color3.fromRGB(235, 235, 245)
	promptLabel.TextScaled = true
	promptLabel.Font = Enum.Font.GothamMedium
	promptLabel.Parent = pill
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 12)
	pad.PaddingRight = UDim.new(0, 12)
	pad.PaddingTop = UDim.new(0, 6)
	pad.PaddingBottom = UDim.new(0, 6)
	pad.Parent = pill
end

-- PROFILE CARD --------------------------------------------------------------

-- Drives the authored StarterGui.PlayerProfileUI (caches its labels, wires Close + click-off).
local function findCard(gui: Instance): boolean
	cardGui = gui:WaitForChild("PlayerProfileUI", 10) :: ScreenGui
	if not cardGui then
		warn("[PlayerProfileController] StarterGui.PlayerProfileUI missing")
		return false
	end
	card = cardGui:WaitForChild("Card") :: Frame
	avatar = card:WaitForChild("Avatar") :: ImageLabel
	nameLabel = card:WaitForChild("DisplayName") :: TextLabel
	userLabel = card:WaitForChild("Username") :: TextLabel
	levelLabel = card:WaitForChild("Level"):WaitForChild("Number") :: TextLabel
	winsLabel = card:WaitForChild("Wins") :: TextLabel
	rateLabel = card:WaitForChild("WinRate") :: TextLabel
	playedRow = card:WaitForChild("Played") :: Frame
	playedTemplate = cardGui:WaitForChild("Tile") :: Frame

	local close = card:WaitForChild("Close") :: TextButton
	close.Activated:Connect(PlayerProfileController.close)
	local dim = cardGui:FindFirstChild("Dim")
	if dim and dim:IsA("GuiButton") then
		dim.Activated:Connect(PlayerProfileController.close)
	end

	cardGui.Enabled = false
	return true
end

local function makeTile(icon: string, title: string)
	local tile = playedTemplate:Clone()
	tile.Visible = true
	local iconLabel = tile:FindFirstChild("Icon") :: TextLabel
	local titleLabel = tile:FindFirstChild("Title") :: TextLabel
	iconLabel.Text = icon
	titleLabel.Text = title
	tile.Parent = playedRow
end

local function fillCard(data: any)
	avatar.Image = `rbxthumb://type=AvatarHeadShot&id={data.userId}&w=150&h=150`
	nameLabel.Text = data.displayName
	userLabel.Text = "@" .. data.username
	levelLabel.Text = tostring(data.level)
	winsLabel.Text = `🏆 {data.wins} wins`
	rateLabel.Text = `{data.winRate}% win rate`

	for _, c in playedRow:GetChildren() do
		if c:IsA("Frame") and c ~= playedTemplate then
			c:Destroy()
		end
	end
	if data.topKart then
		local desc = KartConfigs.descriptorOf(data.topKart)
		makeTile(if desc then desc.Icon else "🏎️", if desc then desc.Name else data.topKart)
	end
	for _, abilityId in data.topAbilities do
		local ability = AbilityConfigs.get(abilityId)
		makeTile(if ability then ability.Icon else "❓", if ability then ability.Name else abilityId)
	end
end

-- OPEN / CLOSE --------------------------------------------------------------

function PlayerProfileController.open(other: Player)
	if cardOpen or not other then
		return
	end
	dprint("open profile for", other.Name)
	cardOpen = true
	clearTarget()
	Blur.show()
	cardGui.Enabled = true
	nameLabel.Text = other.DisplayName
	userLabel.Text = "@" .. other.Name

	task.spawn(function()
		local data = Network:InvokeServer("ProfileRequest", other.UserId)
		if not (cardOpen and data) then
			return
		end
		fillCard(data)
	end)
end

function PlayerProfileController.close()
	if not cardOpen then
		return
	end
	cardOpen = false
	cardGui.Enabled = false
	Blur.hide()
end

local function registerTap(other: Player)
	local now = os.clock()
	if lastTapTarget == other and (now - lastTapAt) <= DOUBLE_TAP_WINDOW then
		lastTapTarget = nil
		PlayerProfileController.open(other)
		return
	end
	lastTapTarget = other
	lastTapAt = now
	setTarget(other) -- touch: first tap also selects + shows the prompt
end

-- LIFECYCLE -----------------------------------------------------------------

function PlayerProfileController:Init()
	local gui = player:WaitForChild("PlayerGui")
	buildWorldGuis(gui)
	local ok = findCard(gui)
	dprint("Init done (card found:", ok, ")")
end

function PlayerProfileController:Start()
	camera = workspace.CurrentCamera
	dprint("Start: hover/click listeners active")

	local acc = 0
	RunService.RenderStepped:Connect(function(dt)
		if cardOpen then
			return
		end
		acc += dt
		if acc < 0.1 then
			return
		end
		acc = 0
		if UserInputService:GetLastInputType() == Enum.UserInputType.Touch then
			-- touch hover is tap-driven; just drop a stale selection once it walks away.
			if target and not withinRange(target) then
				clearTarget()
			end
			return
		end
		local other = hoverTarget()
		setTarget(if other and withinRange(other) then other else nil)
	end)

	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if cardOpen or gameProcessed then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			if not target then
				dprint("click ignored (no hover target)")
				return
			end
			local now = os.clock()
			if lastTapTarget == target and (now - lastTapAt) <= DOUBLE_TAP_WINDOW then
				dprint("double-click -> open", target.Name)
				PlayerProfileController.open(target)
			else
				dprint("first click on", target.Name, "(click again to open)")
				lastTapTarget = target
				lastTapAt = now
			end
		elseif input.UserInputType == Enum.UserInputType.Gamepad1 then
			if input.KeyCode == Enum.KeyCode.ButtonY and target then
				PlayerProfileController.open(target)
			end
		end
	end)

	UserInputService.TouchTap:Connect(function(positions: { any }, gameProcessed: boolean)
		if cardOpen or gameProcessed or #positions == 0 then
			return
		end
		local pos = positions[1]
		local other = raycastPlayerAt(Vector2.new(pos.X, pos.Y))
		if other and withinRange(other) then
			registerTap(other)
		end
	end)
end

return PlayerProfileController
