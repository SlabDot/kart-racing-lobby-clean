--@title: PlayerProfileController
--[[@description: Hover/target another player in the lobby to outline them and show a "view
	profile" prompt, then open a card with their name, wins, win rate and most-played abilities
	(served by ProfileService over "ProfileRequest"). Cross-platform targeting: mouse on desktop
	(double-click), screen-centre on gamepad (Ⓨ), tap-to-select then tap-again on touch. The card is
	the authored StarterGui.SharedUI.PlayerProfileUI card, over a Lighting blur (Scripts.Blur). ]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local DisplayName = require(ReplicatedStorage.Scripts.DisplayName)
local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local AbilityShopConfig = require(ReplicatedStorage.Config.AbilityShopConfig)
local Controllers = script:FindFirstAncestor("Controllers")
local AbilityCard = require(Controllers:WaitForChild("Shared"):WaitForChild("AbilityCard"))
local Blur = require(Controllers:WaitForChild("Shared"):WaitForChild("Blur"))
local PlayerState = require(Controllers:WaitForChild("Shared"):WaitForChild("PlayerState"))
local MenuManager = require(Controllers:WaitForChild("Shared"):WaitForChild("MenuManager"))
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))
local UiSound = require(Controllers:WaitForChild("Shared"):WaitForChild("UiSound"))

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

-- card refs (authored StarterGui.SharedUI.PlayerProfileUI)
local cardGui: Frame
local cardFrame: Frame
local avatarIcon: ImageLabel
local nameLabel: TextLabel
local userLabel: TextLabel
local winsLabel: TextLabel
local rateLabel: TextLabel
local levelLabel: TextLabel
local levelShadow: TextLabel
local kartImage: ImageLabel
local kartName: TextLabel
local abilityTiles: { Frame }
local tileShines: { [Frame]: () -> () } = {} -- one per dressed tile; stopped before it is re-dressed or hidden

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

-- Not every ability ships art, so each tile gets a glyph label behind its authored icon. Built ONCE
-- at boot, before any entrance runs: UIAnim's fade captures a node's transparency the first time it
-- touches it, so a label added later would be painted back in.
local function prepTile(tile: Frame)
	local slot = tile.Main.AbilityIcon :: ImageLabel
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
	emoji.Parent = slot.Parent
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
	nameLabel = top.DisplayName
	userLabel = stats.Username
	winsLabel = top.Wins.Title
	rateLabel = top.Title
	local icon = base:WaitForChild("PlayerIcon")
	avatarIcon = icon.Icon
	levelLabel = icon.Level.Level.Level
	levelShadow = icon.Level.Level.Shadow
	kartImage = base:WaitForChild("TopKart") :: ImageLabel
	kartName = kartImage.KartName

	abilityTiles = {}
	for _, tile in base:WaitForChild("MostPlayedKarts").Content:GetChildren() do
		if tile:IsA("Frame") then
			table.insert(abilityTiles, tile)
			prepTile(tile)
		end
	end

	local close = base:WaitForChild("CloseButton").Main :: ImageButton
	UIAnim.bindButton(close, { target = base.CloseButton })
	close.Activated:Connect(PlayerProfileController.close)

	cardGui.Visible = false
	return true
end

local function stopTileShine(tile: Frame)
	local stop = tileShines[tile]
	if stop then
		stop()
		tileShines[tile] = nil
	end
end

-- These tiles are the same authored card as the in-race bar and the ability picker, so they get the same
-- tier art and shine. Rarity comes from AbilityShopConfig, NOT AbilityIcon: this is someone ELSE's
-- profile, and AbilityIcon.rarity resolves against the LOCAL player's equipped skins — it would paint
-- their abilities in our tiers.
local function setTile(tile: Frame, abilityId: string, index: number, image: string?, icon: string, name: string)
	tile.Ability.Text = name
	local hasImage = image ~= nil and image ~= ""
	local slot = tile.Main.AbilityIcon :: ImageLabel
	slot.Image = if hasImage then image :: string else ""
	slot.Visible = hasImage
	local emoji = tile.Main:FindFirstChild("IconEmoji") :: TextLabel?
	if emoji then
		emoji.Text = if hasImage then "" else icon
	end
	stopTileShine(tile)
	tileShines[tile] = AbilityCard.dress(tile, AbilityShopConfig.rarityOf(abilityId), AbilityCard.phaseFor(index))
	tile.Visible = true
end

local function fillCard(data: any)
	nameLabel.Text = DisplayName.clip(data.displayName)
	userLabel.Text = DisplayName.clipUser(data.username)
	winsLabel.Text = `{data.wins} Wins`
	rateLabel.Text = `{data.winRate}% Win Rate`
	levelLabel.Text = tostring(data.level)
	levelShadow.Text = levelLabel.Text

	-- The slot is labelled "Equipped Kart", so it shows what they're driving now; topKart is the
	-- most-played fallback for a profile fetched before the loadout is known.
	local kartId = data.equippedKart or data.topKart
	local desc = if kartId then KartConfigs.descriptorOf(kartId) else nil
	kartName.Text = if desc then desc.Name else (kartId or "—")
	if desc and desc.Image and desc.Image ~= "" then
		kartImage.Image = desc.Image
	end
	kartImage.Visible = kartId ~= nil

	for i, tile in abilityTiles do
		local abilityId = data.topAbilities[i]
		if abilityId then
			local ability = AbilityConfigs.get(abilityId)
			setTile(
				tile,
				abilityId,
				i,
				if ability then ability.Image else nil,
				if ability then ability.Icon else "❓",
				if ability then ability.Name else abilityId
			)
		else
			stopTileShine(tile)
			tile.Visible = false
		end
	end

	-- The tiles arrive a round-trip after the card opened, so they get their own pop rather than
	-- appearing fully formed behind the entrance.
	local shown: { GuiObject } = {}
	for _, tile in abilityTiles do
		if tile.Visible then
			table.insert(shown, tile)
		end
	end
	UIAnim.staggerIn(shown, 0.05)
end

-- OPEN / CLOSE --------------------------------------------------------------

-- Opens for a userId rather than a Player: a leaderboard entry is usually someone in ANOTHER server,
-- so there is no Player instance to point at. The names are what to show while the round-trip is in
-- flight — fillCard overwrites them with the server's answer.
function PlayerProfileController.openUserId(userId: number, displayName: string?, username: string?)
	-- Traced individually: every one of these is a silent no-op at the call site, which is
	-- indistinguishable from a dead button to whoever just clicked one.
	if not userId then
		dprint("open refused: no userId")
		return
	end
	if cardOpen then
		dprint("open refused: card already open")
		return
	end
	if not inLobby() then
		dprint("open refused: not in lobby (state:", PlayerState.get(), ")")
		return
	end
	dprint("open profile for userId", userId)
	cardOpen = true
	clearTarget()
	-- The stats come a round-trip later, so the previous player's card would ride in on the entrance.
	-- Clear everything fillCard writes and let it fill them back. The numbers matter as much as the
	-- tiles now that a profile can be fetched for someone in ANOTHER server: that read can come back
	-- empty (no saved profile, or the DataStore said no), and a card that keeps the last player's
	-- wins is worse than one that shows none.
	kartName.Text = ""
	kartImage.Visible = false
	winsLabel.Text = ""
	rateLabel.Text = ""
	levelLabel.Text = ""
	levelShadow.Text = ""
	for _, tile in abilityTiles do
		stopTileShine(tile)
		tile.Visible = false
	end
	-- The card is the whole screen: `profile` is an exclusive context, so it blanks the lobby chrome
	-- and the touch controls and shows this ScreenGui — the controller never writes cardGui.Visible.
	Blur.show(MODAL_BLUR)
	UI.setContext("profile", true, "PlayerProfile")
	UIAnim.riseIn(cardFrame)
	UiSound.play(UiSound.OPEN, 0.5)
	avatarIcon.Image = `rbxthumb://type=AvatarHeadShot&id={userId}&w=150&h=150`
	nameLabel.Text = DisplayName.clip(displayName)
	userLabel.Text = if username then DisplayName.clipUser(username) else ""

	task.spawn(function()
		local data = Network:InvokeServer("ProfileRequest", userId)
		if not (cardOpen and data) then
			return
		end
		fillCard(data)
	end)
end

function PlayerProfileController.open(other: Player)
	if not other then
		return
	end
	PlayerProfileController.openUserId(other.UserId, other.DisplayName, other.Name)
end

function PlayerProfileController.close()
	if not cardOpen then
		return
	end
	cardOpen = false
	UiSound.close()
	for _, tile in abilityTiles do
		stopTileShine(tile)
	end
	-- The chrome comes back only once the card has finished sinking, or the lobby would light up
	-- behind a panel still on screen. Dropping the context also hides the wrapper (and its Dim
	-- backdrop, which would otherwise keep eating clicks).
	UIAnim.sinkOut(cardFrame, nil, function()
		if not cardOpen then
			UI.setContext("profile", false, "PlayerProfile")
		end
	end)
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
		-- Leaving the lobby closes the card outright.
		if not inLobby() then
			if cardOpen then
				PlayerProfileController.close()
			end
			if target then
				clearTarget()
			end
			return
		end
		-- An open panel only kills HOVER TARGETING: the ray doesn't care that a menu is covering the
		-- world, so hovering "past" Settings/Shop lit players up behind it. It must NOT close the card,
		-- which it used to — the card is a full-screen exclusive context, so a panel can't be opened
		-- over it, and the only way that branch ever fired was on a card opened while a panel was
		-- already up. That is exactly what a click on the world leaderboard does from the garage: the
		-- card rose in and was slammed shut on the very next frame, with nothing on screen to explain it.
		if MenuManager.groupOpen("panel") then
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
