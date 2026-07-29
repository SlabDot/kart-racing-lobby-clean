--@title: PlayerProfileController
--[[@description: Hover/target another player in the lobby to outline them and show a "view
	profile" prompt, then open a card with their name, wins, win rate and most-played abilities
	(served by ProfileService over "ProfileRequest"). Cross-platform targeting: mouse on desktop
	(double-click), screen-centre on gamepad (Ⓨ), tap-to-select then tap-again on touch. The card is
	the authored StarterGui.Lobby.PlayerProfileUI ScreenGui, over a Lighting blur (Scripts.Blur). ]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local Controllers = script:FindFirstAncestor("Controllers")
local Blur = require(Controllers:WaitForChild("Shared"):WaitForChild("Blur"))
local PlayerState = require(Controllers:WaitForChild("Shared"):WaitForChild("PlayerState"))
local MenuManager = require(Controllers:WaitForChild("Shared"):WaitForChild("MenuManager"))
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))

local PlayerProfileController = {}

local player = Players.LocalPlayer
local camera = workspace.CurrentCamera

local MAX_DISTANCE = 90
local DOUBLE_TAP_WINDOW = 0.4
local MODAL_BLUR = 24 -- matches MenuManager's modal blur, so the card reads like the other panels
local ACCENT = Color3.fromRGB(120, 90, 255)

-- Flip to true to trace hover/click targeting. Per-frame while hovering — keep it off by default.
local DEBUG = false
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

-- card refs (authored StarterGui.Batch.Profile)
local cardGui: ScreenGui
local cardFrame: Frame
local avatarIcon: ImageLabel
local nameLabel: TextLabel
local nameShadow: TextLabel
local userLabel: TextLabel
local winsLabel: TextLabel
local winsShadow: TextLabel
local rateLabel: TextLabel
local rateShadow: TextLabel
local levelLabel: TextLabel
local levelShadow: TextLabel
local kartTile: Frame
local abilityTiles: { Frame }

local function isGamepadMode(): boolean
	return UserInputService:GetLastInputType().Name:find("Gamepad") ~= nil
end

-- Profile viewing is a LOBBY-only feature: PlayerState is the single source of truth for the local
-- player's zone (false here whenever they're in the training area or an instanced match).
local function inLobby(): boolean
	return PlayerState.isLobby()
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

-- The authored Icon slot is an opaque placeholder box and there is no glyph label at all. Blank the
-- slot and add the emoji fallback ONCE at boot, before any entrance runs: UIAnim's fade captures each
-- node's transparency the first time it touches it, so a slot blanked later would be painted back in.
local function prepTile(tile: Frame)
	local main = tile.Base.Main
	local slot = main:FindFirstChild("Icon") :: ImageLabel?
	if not slot then
		return
	end
	slot.BackgroundTransparency = 1
	slot.ScaleType = Enum.ScaleType.Fit
	slot.Image = ""
	slot.Visible = false

	local emoji = Instance.new("TextLabel")
	emoji.Name = "IconEmoji"
	emoji.BackgroundTransparency = 1
	emoji.Text = ""
	emoji.TextScaled = true
	emoji.TextColor3 = Color3.fromRGB(235, 235, 245)
	emoji.Font = Enum.Font.GothamBold
	emoji.AnchorPoint = slot.AnchorPoint
	emoji.Position = slot.Position
	emoji.Size = slot.Size
	emoji.ZIndex = slot.ZIndex + 1
	emoji.Parent = main
end

local function findCard(pg: Instance): boolean
	cardGui = pg:WaitForChild("SharedUI", 10) and pg:FindFirstChild("PlayerProfileUI", true) :: Frame
	if not cardGui then
		warn("[PlayerProfileController] SharedUI.PlayerProfileUI missing")
		return false
	end
	cardFrame = cardGui:WaitForChild("Profile") :: Frame
	local base = cardFrame:WaitForChild("Base")
	local stats = base:WaitForChild("UserAndStats") :: Frame
	local top = stats:WaitForChild("Top") :: Frame
	nameLabel = top.DisplayName.Title
	nameShadow = top.DisplayName.Shadow
	userLabel = stats.Username.Title
	winsLabel = top.Wins.Wins.Title
	winsShadow = top.Wins.Wins.Shadow
	rateLabel = top.WinRate.Rate.Title
	rateShadow = top.WinRate.Rate.Shadow
	avatarIcon = base["Player Icon"].Icon
	local levelIcon = base.Level.Tier.Icon.Level
	levelLabel = levelIcon.Level
	levelShadow = levelIcon.Shadow
	local content = base:WaitForChild("MostPlayedKarts").Content :: Frame
	kartTile = content.Kart
	abilityTiles = { content.Ability1, content.Ability2, content.Ability3 }
	prepTile(kartTile)
	for _, tile in abilityTiles do
		prepTile(tile)
	end

	-- The authored card has no close button: sink clicks on the card itself and add a full-screen
	-- transparent backdrop behind it that closes when clicked off.
	cardFrame.Active = true
	local dim = Instance.new("TextButton")
	dim.Name = "Dim"
	dim.Size = UDim2.fromScale(1, 1)
	dim.BackgroundTransparency = 1
	dim.AutoButtonColor = false
	dim.Text = ""
	dim.ZIndex = 0
	dim.Parent = cardGui
	dim.Activated:Connect(PlayerProfileController.close)

	cardGui.Visible = false
	return true
end

-- Shadow labels sit behind their Title and must carry the same text.
local function setStat(title: TextLabel, shadow: TextLabel, text: string)
	title.Text = text
	shadow.Text = text
end

-- `image` is the kart/ability art, painted onto the tile's authored Icon slot; the emoji `icon` is
-- only a fallback for entries with no art. `nameLabel` is the tile's caption ("KartName"/"AbilityName").
local function setTile(tile: Frame, nameLabel: string, image: string?, icon: string, name: string)
	local main = tile.Base.Main
	local caption = main:FindFirstChild(nameLabel)
	if caption and caption:IsA("TextLabel") then
		caption.Text = name
	end
	local hasImage = image ~= nil and image ~= ""
	local slot = main:FindFirstChild("Icon") :: ImageLabel?
	if slot then
		slot.Image = if hasImage then image :: string else ""
		slot.Visible = hasImage
	end
	local emoji = main:FindFirstChild("IconEmoji") :: TextLabel?
	if emoji then
		emoji.Text = if hasImage then "" else icon
	end
	tile.Visible = true
end

local function fillCard(data: any)
	setStat(nameLabel, nameShadow, data.displayName)
	userLabel.Text = "@" .. data.username
	setStat(winsLabel, winsShadow, `{data.wins} Wins`)
	setStat(rateLabel, rateShadow, `{data.winRate}% Win Rate`)
	setStat(levelLabel, levelShadow, tostring(data.level))

	if data.topKart then
		local desc = KartConfigs.descriptorOf(data.topKart)
		setTile(kartTile, "KartName", if desc then desc.Image else nil, if desc then desc.Icon else "🏎️", if desc then desc.Name else data.topKart)
	else
		kartTile.Visible = false
	end

	for i, tile in abilityTiles do
		local abilityId = data.topAbilities[i]
		if abilityId then
			local ability = AbilityConfigs.get(abilityId)
			setTile(tile, "AbilityName", if ability then ability.Image else nil, if ability then ability.Icon else "❓", if ability then ability.Name else abilityId)
		else
			tile.Visible = false
		end
	end

	-- The tiles arrive a round-trip after the card opened, so they get their own pop rather than
	-- appearing fully formed behind the entrance.
	local shown: { GuiObject } = {}
	if kartTile.Visible then
		table.insert(shown, kartTile)
	end
	for _, tile in abilityTiles do
		if tile.Visible then
			table.insert(shown, tile)
		end
	end
	UIAnim.staggerIn(shown, 0.05)
end

-- OPEN / CLOSE --------------------------------------------------------------

function PlayerProfileController.open(other: Player)
	if cardOpen or not other or not inLobby() then
		return
	end
	dprint("open profile for", other.Name)
	cardOpen = true
	clearTarget()
	-- Same modal treatment the MenuManager panels get, asserted directly: this card isn't a
	-- registered menu (it needs a target, so it must not appear in the touch launcher list).
	Blur.show(MODAL_BLUR)
	UI.setContext("modal", true, "PlayerProfile")
	-- The stats come a round-trip later, so the previous player's tiles would ride in on the
	-- entrance. Clear them and let fillCard stagger them back.
	kartTile.Visible = false
	for _, tile in abilityTiles do
		tile.Visible = false
	end
	cardGui.Visible = true
	UIAnim.riseIn(cardFrame)
	avatarIcon.Image = `rbxthumb://type=AvatarHeadShot&id={other.UserId}&w=150&h=150`
	setStat(nameLabel, nameShadow, other.DisplayName)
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
	-- sinkOut hides `cardFrame`; drop the wrapper with it so its Dim backdrop stops eating clicks.
	UIAnim.sinkOut(cardFrame, nil, function()
		if not cardOpen then
			cardGui.Visible = false
		end
	end)
	Blur.hide()
	UI.setContext("modal", false, "PlayerProfile")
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
		-- Lobby-only, and never through an open panel: the ray doesn't care that a menu is covering the
		-- world, so hovering "past" Settings/Shop lit players up behind it. Drop the target either way.
		if not inLobby() or MenuManager.groupOpen("panel") then
			if cardOpen then
				PlayerProfileController.close()
			end
			if target then
				clearTarget()
			end
			return
		end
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

	-- `gameProcessed` only covers presses that land ON a GuiButton, so a click through open menu's
	-- empty space still reached the world. Gate every input path on the panel group, not just hover.
	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if cardOpen or gameProcessed or not inLobby() or MenuManager.groupOpen("panel") then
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

	-- Touch casts straight from the tap position rather than reading `target`, so clearing the hover
	-- target does nothing for it — it needs the panel check of its own.
	UserInputService.TouchTap:Connect(function(positions: { any }, gameProcessed: boolean)
		if cardOpen or gameProcessed or #positions == 0 or not inLobby() or MenuManager.groupOpen("panel") then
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
