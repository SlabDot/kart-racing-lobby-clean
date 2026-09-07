--@title: PlayerProfileController
--[[@description: Hover/target another player in the lobby to outline them and show the authored
	"view profile" prompt (Assets.Templates.HoverPrompt), then open a card with their name, wins,
	win rate and most-played abilities (served by ProfileService over "ProfileRequest"). Cross-platform targeting: mouse on desktop
	(double-click), screen-centre on gamepad (Ⓨ), tap-to-select then tap-again on touch. The card is
	the authored StarterGui.SharedUI.PlayerProfileUI card, over a Lighting blur (Scripts.Blur).

	Its Buttons row (Invite to Party -> PartyService, 1v1 -> DuelService) only shows for another
	player who is in the lobby with us in THIS server, and each button answers on itself: it punches,
	swaps to the authored "sent" look and says what happened. The card's backdrop is the map they
	race most. ]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local DisplayName = require(ReplicatedStorage.Scripts.DisplayName)
local PlayerThumb = require(ReplicatedStorage.Scripts.PlayerThumb)
local Format = require(ReplicatedStorage.Scripts.Format)
local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local AbilitySkinConfig = require(ReplicatedStorage.Config.AbilitySkinConfig)
local KartSkinConfig = require(ReplicatedStorage.Config.KartSkinConfig)
local KartShopConfig = require(ReplicatedStorage.Config.KartShopConfig)
local MapConfig = require(ReplicatedStorage.Config.MapConfig)
local RankConfig = require(ReplicatedStorage.Config.RankConfig)
local Zones = require(ReplicatedStorage.Scripts.Zones)
local Controllers = script:FindFirstAncestor("Controllers")
local AbilityCard = require(Controllers:WaitForChild("Shared"):WaitForChild("AbilityCard"))
local StateArt = require(Controllers:WaitForChild("Shared"):WaitForChild("StateArt"))
local ShadowText = require(Controllers:WaitForChild("Shared"):WaitForChild("ShadowText"))
local PlayerState = require(Controllers:WaitForChild("Shared"):WaitForChild("PlayerState"))
local InputMode = require(Controllers:WaitForChild("Shared"):WaitForChild("InputMode"))
local MenuManager = require(Controllers:WaitForChild("Shared"):WaitForChild("MenuManager"))
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local UiSound = require(Controllers:WaitForChild("Shared"):WaitForChild("UiSound"))
local Log = require(ReplicatedStorage.Scripts.Log)

local PlayerProfileController = {}

local player = Players.LocalPlayer
local camera = workspace.CurrentCamera

-- This card is a registered "panel" menu (see the register in Init), so EVERY open/close goes through
-- MenuManager: it is an EXCLUSIVE screen, and two of those up at once is the bug where the loser is
-- hidden while its controller still believes it is open, then springs back when the winner closes.
-- `pendingTarget` is who the card is for, parked between the request and MenuManager calling reveal.
local MENU_ID = "PlayerProfile"
local pendingTarget: { userId: number, displayName: string?, username: string? }? = nil

local MAX_DISTANCE = 90
-- Long enough that "Tap again to view profile" can actually be read and acted on — this window is a
-- visible prompt state, not just a double-click threshold.
local DOUBLE_TAP_WINDOW = 1.25
-- Pill height, not text height: the authored design spends about a third of it on the string, so this
-- is ~2x the old hand-built pill for the same legibility.
local PROMPT_HEIGHT = 52
local SENT_TINT = Color3.fromRGB(120, 235, 160)
local FAILED_TINT = Color3.fromRGB(255, 120, 120)
local RECEIPT_TIME = 2 -- how long a row wears its answer before returning to its resting look
-- A request is locked until it is answered. Neither side is guaranteed to answer -- a party invite
-- that is simply ignored produces no event at all -- so the wait unlocks itself.
local PENDING_TIME = 15
-- Shown for a player who has never finished a race, so the card is never backdrop-less.
local FALLBACK_MAP = "Underwater"
local MAP_FADE = TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)

-- Flip to true to trace hover/click targeting. Per-frame while hovering — keep it off by default.
local DEBUG = false
local function dprint(...)
	if DEBUG then
		Log.print("[PlayerProfile]", ...)
	end
end

local mouse = player:GetMouse()

local target: Player? = nil
local cardOpen = false
-- Bumped on every open; an in-flight ProfileRequest carries the stamp it was sent under.
local cardGen = 0
local highlight: Highlight
local promptGui: BillboardGui?
local promptLabel: TextLabel?

-- The player one more input away from opening (desktop double-click / touch tap-again), and the
-- thread that disarms them once the window lapses.
local armedTarget: Player? = nil
local armExpiry: thread? = nil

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
-- The rank slot beside the kart (Base.RankBadge). All optional: a place file without the authored
-- frame still opens a profile.
local rankBadge: Frame?
local rankIcon: ImageLabel?
local rankTitle: TextLabel?
local rankTrophyIcon: ImageLabel?
local rankCount: TextLabel?
local mapBg: ImageLabel
local mapRest = 0 -- the backdrop's authored ImageTransparency; every fade here ends on it
local abilityTiles: { Frame }
local tileShines: { [Frame]: () -> () } = {} -- one per dressed tile; stopped before it is re-dressed or hidden

-- Social actions (Invite to Party / 1v1). They act on a Player in THIS server, so they are hidden
-- for our own card and for anyone the card was opened for by userId alone (a leaderboard entry).
local actionsRow: Frame?
local viewedPlayer: Player? = nil
local actionConns: { RBXScriptConnection } = {}
local rowBusy: { [Instance]: boolean } = {}
local rowRest: { [Instance]: string } = {} -- authored Title text, captured before the first swap
local rowToken: { [Instance]: number } = {} -- newest receipt wins; a late one can't restore over it
local challengeRow: Frame?
local inviteRow: Frame?

local function isGamepadMode(): boolean
	return InputMode.isGamepad()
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

-- Every present player's character, as a raycast whitelist.
local function characterFilter(excludeSelf: boolean?): { Instance }
	local list: { Instance } = {}
	for _, p in Players:GetPlayers() do
		if p.Character and not (excludeSelf and p == player) then
			table.insert(list, p.Character)
		end
	end
	return list
end

-- Cast along a ray that ONLY collides with player characters — scenery never blocks it. The
-- caller's withinRange() enforces the distance cap, so a far/through-wall hit is dropped there.
local function castForPlayer(origin: Vector3, direction: Vector3, excludeSelf: boolean?): Player?
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Include
	params.FilterDescendantsInstances = characterFilter(excludeSelf)
	local hit = workspace:Raycast(origin, direction.Unit * MAX_DISTANCE, params)
	return hit and playerFromInstance(hit.Instance) or nil
end

local function raycastPlayerAt(screenPos: Vector2): Player?
	local r = camera:ViewportPointToRay(screenPos.X, screenPos.Y)
	return castForPlayer(r.Origin, r.Direction, true)
end

-- Pointer-mode hover target, always SOMEONE ELSE: your own profile is reached from the party strip,
-- never by pointing at your back. Gamepad aims screen-centre (no cursor), which in the third-person
-- lobby camera runs straight through your own character. Touch returns nil here and selects via taps.
local lastHoverLog: string? = nil
local function hoverTarget(): Player?
	if InputMode.isTouch() then
		return nil
	end
	local ray
	if isGamepadMode() then
		local vp = camera.ViewportSize
		ray = camera:ViewportPointToRay(vp.X / 2, vp.Y / 2)
	else
		ray = mouse.UnitRay
	end
	local other = castForPlayer(ray.Origin, ray.Direction, true)
	if DEBUG then
		local raw = other and other.Name or "nil"
		if raw ~= lastHoverLog then
			lastHoverLog = raw
			dprint("hover ray -> player:", raw)
		end
	end
	return other
end

local function isTouchMode(): boolean
	return InputMode.isTouch()
end

-- Touch never shows an un-armed prompt (the selection IS the first tap), so there is no touch branch
-- for the resting text.
local function promptText(armed: boolean): string
	if armed then
		return "Tap again to view profile"
	end
	if isGamepadMode() then
		return "Press  Ⓨ  to view profile"
	end
	return "Double tap to view profile"
end

local function setPromptText(armed: boolean)
	if promptLabel then
		ShadowText.set(promptLabel, promptText(armed))
	end
end

local function cancelArm()
	if armExpiry then
		task.cancel(armExpiry)
		armExpiry = nil
	end
	armedTarget = nil
end

local function clearTarget()
	cancelArm()
	target = nil
	highlight.Adornee = nil
	if promptGui then
		promptGui.Enabled = false
	end
end

-- One input in: hold them armed for the window, then fall back to the resting prompt so a stale
-- half-press can never open a profile the player forgot they started.
local function arm(other: Player)
	cancelArm()
	armedTarget = other
	if target == other then
		setPromptText(true)
	end
	armExpiry = task.delay(DOUBLE_TAP_WINDOW, function()
		armExpiry = nil
		armedTarget = nil
		if not target then
			return
		end
		if isTouchMode() then
			clearTarget() -- the selection only existed because of that tap
		else
			setPromptText(false)
		end
	end)
	dprint("armed", other.Name)
end

local function setTarget(other: Player?)
	if other == target then
		return
	end
	cancelArm()
	target = other
	local char = other and other.Character
	if not (other and char) then
		clearTarget()
		return
	end
	highlight.Adornee = char
	setPromptText(false)
	if promptGui then
		promptGui.Adornee = char:FindFirstChild("HumanoidRootPart") or char:FindFirstChild("Head")
		promptGui.Enabled = promptGui.Adornee ~= nil
	end
	dprint(`target -> {other.Name} (prompt adornee {promptGui and promptGui.Adornee and promptGui.Adornee.Name or "nil"})`)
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

	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local templates = assets and assets:FindFirstChild("Templates")
	local tpl = templates and templates:FindFirstChild("HoverPrompt")
	local label = tpl and tpl:FindFirstChild("MainTxt", true)
	if not (tpl and tpl:IsA("Frame") and label and label:IsA("TextLabel")) then
		warn("[PlayerProfileController] missing ReplicatedStorage.Assets.Templates.HoverPrompt (Frame -> MainTxt)")
		return
	end

	local prompt = Instance.new("BillboardGui")
	prompt.Name = "ProfilePrompt"
	-- The pill is authored in SCALE against its container, so the host is sized off that ratio rather
	-- than the other way round: a re-scaled design still lands at PROMPT_HEIGHT pixels.
	local host = PROMPT_HEIGHT / tpl.Size.Y.Scale
	prompt.Size = UDim2.fromOffset(host, host)
	prompt.StudsOffset = Vector3.new(0, 0, 0) -- centred on the body (adorned to HumanoidRootPart)
	prompt.AlwaysOnTop = true
	prompt.Enabled = false
	prompt.Parent = gui
	promptGui = prompt

	local pill = tpl:Clone()
	pill.Parent = prompt
	promptLabel = pill:FindFirstChild("MainTxt", true) :: TextLabel
end

-- PROFILE CARD --------------------------------------------------------------

-- Both actions need a Player standing in the lobby with us: there is nothing to invite or challenge
-- on our own card, on a card opened by userId alone (a leaderboard entry from another server), or on
-- someone already driving.
local function canAct(other: Player?): boolean
	if not other or other == player or not other.Parent then
		return false
	end
	local zone = other:GetAttribute(Zones.ATTR)
	return type(zone) ~= "string" or Zones.isLobbySide(zone)
end

local function refreshActions()
	if not actionsRow then
		return
	end
	local want = cardOpen and canAct(viewedPlayer)
	local appearing = want and not actionsRow.Visible
	actionsRow.Visible = want
	-- Turned 1v1s off in their Settings (stamped server-side, so it is readable here). The button is
	-- taken away rather than left to be refused: the row is a list child, so the strip closes up.
	if challengeRow then
		challengeRow.Visible = not (viewedPlayer and viewedPlayer:GetAttribute("DuelsBlocked"))
	end
	-- They can become actionable while their card is already up (stepping off a kart), so the row has
	-- to bring its own entrance — the card's riseIn is long gone by then.
	if appearing then
		local rows: { GuiObject } = {}
		for _, row in actionsRow:GetChildren() do
			if row:IsA("GuiObject") then
				table.insert(rows, row)
			end
		end
		UIAnim.staggerIn(rows, 0.06)
	end
end

local function watchViewed(other: Player?)
	for _, c in actionConns do
		c:Disconnect()
	end
	table.clear(actionConns)
	viewedPlayer = other
	if other then
		-- They can climb onto a kart or leave while their card is up; the buttons go with them.
		table.insert(actionConns, other:GetAttributeChangedSignal(Zones.ATTR):Connect(refreshActions))
		table.insert(actionConns, other:GetAttributeChangedSignal("DuelsBlocked"):Connect(refreshActions))
		table.insert(actionConns, other.AncestryChanged:Connect(refreshActions))
	end
	refreshActions()
end

-- The button's own label IS the receipt; neither request answers instantly (the party invite has no
-- ack at all), so without it a press looks like nothing happened. The grey is the authored
-- Equip/Equipped pair, the same two-state art the garage equip button wears -- so nothing here writes
-- a colour and both looks stay editable in the design.
local function dressRow(row: Instance, text: string?, sent: boolean)
	local title = row:FindFirstChild("Title")
	if title and title:IsA("TextLabel") then
		rowRest[row] = rowRest[row] or title.Text
		title.Text = text or rowRest[row]
		UIAnim.punch(title, 1.12)
	end
	StateArt.toggle(row, sent, "Equipped", "Equip")
end

-- Both the press and any later answer land here, so a decline replaces the wait it arrives on top of
-- and restarts the window rather than being restored away by it. `hold` is what separates the two: a
-- press waits out PENDING_TIME with the row locked, an answer only lingers long enough to be read.
local function receipt(row: Instance, text: string, tint: Color3, hold: number?)
	rowBusy[row] = true
	dressRow(row, text, true)
	UIAnim.punch(row :: GuiObject, 1.06)
	-- Flashed on the fill rather than the row: the row is a transparent holder, and a stroke on it
	-- would ring nothing.
	local fill = row:FindFirstChild("Main")
	UIAnim.flash((if fill and fill:IsA("GuiObject") then fill else row) :: GuiObject, tint)
	local token = (rowToken[row] or 0) + 1
	rowToken[row] = token
	task.delay(hold or RECEIPT_TIME, function()
		if rowToken[row] ~= token then
			return
		end
		rowBusy[row] = nil
		dressRow(row, nil, false)
	end)
end

local function bindAction(row: Instance?, remote: string, sentText: string)
	local button = row and row:FindFirstChild("Main")
	if not (row and button and button:IsA("GuiButton")) then
		warn("[PlayerProfileController] PlayerProfileUI.Buttons row missing its Main button")
		return
	end
	-- No `lift`: the rows are UIListLayout children, which ignore Position outright.
	UIAnim.bindButton(button, { target = row :: GuiObject, hover = 1.06, press = 0.93, wobble = 6 })
	button.Activated:Connect(function()
		local other = viewedPlayer
		if rowBusy[row] or not canAct(other) then
			return
		end
		Network:FireServer(remote, { targetUserId = (other :: Player).UserId })
		UiSound.play(UiSound.TICK, 0.5)
		receipt(row, sentText, SENT_TINT, PENDING_TIME)
	end)
end

-- What became of a 1v1 we sent from this card. DuelController owns the screen-wide Notice; this is
-- the same answer on the button that asked for it, which is where the player is still looking.
local DUEL_RECEIPTS = {
	declined = { "Declined", FAILED_TINT },
	unavailable = { "Busy", FAILED_TINT },
	blocked = { "1v1s Off", FAILED_TINT },
	failed = { "Failed", FAILED_TINT },
}

-- The same for a party invite, which the card used to send blind. Its states are PartyService's, and
-- most of them are refusals the sender is owed on the button rather than only as a PartyController
-- toast. `joined` can land a minute later, by which point the row has let go and drops it.
local PARTY_RECEIPTS = {
	joined = { "Joined!", SENT_TINT },
	declined = { "Declined", FAILED_TINT },
	ignored = { "No Answer", FAILED_TINT },
	gone = { "Left", FAILED_TINT },
	full = { "Party Full", FAILED_TINT },
	lost = { "Party Full", FAILED_TINT },
	already = { "In Party", FAILED_TINT },
	theirs = { "In Party", FAILED_TINT },
	busy = { "Busy", FAILED_TINT },
	youBusy = { "Busy", FAILED_TINT },
	blocked = { "Invites Off", FAILED_TINT },
	pending = { "Pending", FAILED_TINT },
	cooldown = { "Too Soon", FAILED_TINT },
	toomany = { "Too Many", FAILED_TINT },
}

-- Not gated on the card being open: the row stays locked until it hears back, so an answer that
-- arrives while the card is shut has to be the thing that releases it.
local function onResult(row: Instance?, answers: { [string]: { any } }, payload: any)
	if not (row and rowBusy[row]) then
		return
	end
	local state = if type(payload) == "table" and type(payload.state) == "string" then payload.state else nil
	-- `sent` is the send being acknowledged, not an answer: the row keeps its word and its lock.
	local answer = if state then answers[state] else nil
	if answer then
		receipt(row, answer[1], answer[2])
	end
end

local function onDuelResult(payload: any)
	onResult(challengeRow, DUEL_RECEIPTS, payload)
end

local function onPartyResult(payload: any)
	onResult(inviteRow, PARTY_RECEIPTS, payload)
end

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
	DisplayName.fit(nameLabel)
	DisplayName.fit(userLabel)
	winsLabel = top.Wins.Title
	rateLabel = top.Title
	local icon = base:WaitForChild("PlayerIcon")
	avatarIcon = icon.Icon
	levelLabel = icon.Level.Level.Level
	levelShadow = icon.Level.Level.Shadow
	kartImage = base:WaitForChild("TopKart") :: ImageLabel
	kartName = kartImage.KartName
	-- The rank slot beside the kart. Optional: the card predates it, and a place file without the
	-- authored frame should still open a profile rather than fail to bind one.
	rankBadge = base:FindFirstChild("RankBadge") :: Frame?
	if rankBadge then
		-- Still scoped to each half rather than searched from the badge. The trophy was renamed to
		-- `TrophyIcon` (2026-08-30) so the two are no longer both `Icon`, but the rank badge keeps the
		-- plain name every other rank card in the game uses -- and the old name stays as a fallback,
		-- since a re-clone from one of those cards would bring `Icon` back with it.
		local card = rankBadge:FindFirstChild("Current")
		local req = rankBadge:FindFirstChild("Requirements")
		rankIcon = (if card then card:FindFirstChild("Icon") else nil) :: ImageLabel?
		rankTitle = (if card then card:FindFirstChild("Title") else nil) :: TextLabel?
		rankTrophyIcon = (if req
			then req:FindFirstChild("TrophyIcon") or req:FindFirstChild("Icon")
			else nil) :: ImageLabel?
		rankCount = (if req then req:FindFirstChild("Requirement") else nil) :: TextLabel?
	end
	mapBg = base:WaitForChild("Main").MapBg
	mapRest = mapBg.ImageTransparency

	abilityTiles = {}
	for _, tile in base:WaitForChild("MostPlayedKarts").Content:GetChildren() do
		if tile:IsA("Frame") then
			table.insert(abilityTiles, tile)
			prepTile(tile)
		end
	end

	actionsRow = cardGui:FindFirstChild("Buttons", true) :: Frame?
	if actionsRow then
		challengeRow = actionsRow:FindFirstChild("Challenge") :: Frame?
		inviteRow = actionsRow:FindFirstChild("Invite") :: Frame?
		bindAction(inviteRow, "PartyInviteRequest", "Invited")
		bindAction(challengeRow, "DuelChallengeRequest", "Sent")
		actionsRow.Visible = false
	end

	local close = base:WaitForChild("CloseButton").Main :: ImageButton
	UIAnim.bindButton(close, { target = base.CloseButton })
	-- Through the registry, so the open-set stays honest; MenuManager calls back into close().
	close.Activated:Connect(function()
		MenuManager.close(MENU_ID)
	end)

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
-- tier art and shine. The skin comes from the SERVER payload, not AbilityIcon: this is someone ELSE's
-- profile, and AbilityIcon resolves against the LOCAL player's equipped skins — it would paint their
-- abilities in our skins and tiers.
local function setTile(
	tile: Frame,
	abilityId: string,
	skinId: string?,
	index: number,
	image: string?,
	icon: string,
	name: string
)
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
	tileShines[tile] =
		AbilityCard.dress(tile, AbilitySkinConfig.rarityOf(abilityId, skinId))
	tile.Visible = true
end

-- The card wears the map they race most (ProfileService.topMap), so a profile looks like the player.
-- Anyone with no races yet gets FALLBACK_MAP rather than the placeholder the design ships.
-- `animate` is only ever true once the card is UP. The entrance fade captures each node's authored
-- transparency the first time it touches it and restores to that forever after, so dipping this one
-- to 1 on the way in pinned its base at invisible and the backdrop never came back.
local function setMapBackdrop(mapName: string?, animate: boolean?)
	local entry = (if type(mapName) == "string" then MapConfig.Get(mapName) else nil) or MapConfig.Get(FALLBACK_MAP)
	local image = entry and entry.ImageId
	if not (image and image ~= "") or mapBg.Image == image then
		return
	end
	mapBg.Image = image
	if not animate then
		mapBg.ImageTransparency = mapRest
		return
	end
	mapBg.ImageTransparency = 1
	UIAnim.tween(mapBg, MAP_FADE, { ImageTransparency = mapRest })
end

-- THE RANK SLOT. Trophies arrive on the payload and the TIER is resolved here rather than server-side,
-- so a re-tuned ladder re-reads every card instead of showing labels baked when each was built.
-- Hidden outright while ranked is dark: a tier nobody can race for is not a stat.
local function fillRank(data: any)
	local badge = rankBadge
	if not badge then
		return
	end
	badge.Visible = RankConfig.Enabled
	if not RankConfig.Enabled then
		return
	end
	local have = tonumber(data.trophies) or 0
	local tier = RankConfig.tierAt(have)
	if rankIcon then
		RankConfig.dressBadge(rankIcon, tier)
	end
	ShadowText.set(rankTitle, tier.label)
	if rankTrophyIcon then
		rankTrophyIcon.Image = RankConfig.Art.Trophy
	end
	ShadowText.set(rankCount, Format.comma(have))
end

local function fillCard(data: any)
	nameLabel.Text = DisplayName.text(data.displayName)
	userLabel.Text = DisplayName.user(data.username)
	-- The server could not read this account (DataStore down, or they are still mid-load). Everything
	-- below would be DEFAULTS, and a card reading "level 1, 0 wins, bottom rank" is not blank -- it is
	-- wrong, and indistinguishable from a real beginner. So the card stays as blankCard left it and
	-- says which of the two this is; the name and avatar are still theirs.
	if data.known == false then
		rateLabel.Text = "Profile unavailable"
		return
	end
	setMapBackdrop(data.topMap, true)
	winsLabel.Text = `{Format.comma(tonumber(data.wins) or 0)} Wins`
	rateLabel.Text = `{data.winRate}% Win Rate`
	levelLabel.Text = tostring(data.level)
	levelShadow.Text = levelLabel.Text

	-- The slot is labelled "Equipped Kart", so it shows what they're driving now; topKart is the
	-- most-played fallback for a profile fetched before the loadout is known.
	fillRank(data)
	local kartId = data.equippedKart or data.topKart
	local desc = if kartId then KartConfigs.descriptorOf(kartId) else nil
	-- A model skin renames and re-arts the kart the way it does in the garage, so the slot shows what
	-- they actually drive. A paint has no art of its own — it only gets to speak when no model skin has
	-- already renamed the kart out from under it.
	local skin = if kartId and data.kartSkin then KartSkinConfig.skinById(kartId, data.kartSkin) else nil
	local paint = if data.kartPaint then KartShopConfig.skinById(data.kartPaint) else nil
	local label = if skin then skin.Name elseif desc then desc.Name else (kartId or "—")
	if paint and not skin then
		label ..= ` · {paint.Name}`
	end
	kartName.Text = label
	local art = if skin and type(skin.Icon) == "string" and skin.Icon ~= ""
		then skin.Icon
		elseif desc then desc.Image
		else nil
	if art and art ~= "" then
		kartImage.Image = art
	end
	kartImage.Visible = kartId ~= nil

	for i, tile in abilityTiles do
		local abilityId = data.topAbilities[i]
		if abilityId then
			local ability = AbilityConfigs.get(abilityId)
			local skinId = if type(data.abilitySkins) == "table" then data.abilitySkins[abilityId] else nil
			local abilitySkin = if skinId then AbilitySkinConfig.skinById(abilityId, skinId) else nil
			local image = if ability then ability.Image else nil
			setTile(
				tile,
				abilityId,
				skinId,
				i,
				if abilitySkin then (abilitySkin.Icon or image) else image,
				if ability then ability.Icon else "❓",
				if abilitySkin then abilitySkin.Name elseif ability then ability.Name else abilityId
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

-- EVERY VALUE THE PAYLOAD OWNS, cleared. The card is one reused frame and the profile is a round trip
-- behind the open, so without this it spends that round trip showing the LAST player looked at --
-- their level, their wins, their kart, their rank. Read on someone else's card that is not a stale
-- number, it is a wrong one.
--
-- Values are emptied and value-bearing art is hidden, rather than filled with placeholder text: a
-- blank slot reads as still loading, where "0 Wins" or a bottom-tier badge reads as a fact about this
-- player. Name and avatar are deliberately NOT cleared -- openUserId already knows both, so they are
-- the one part of the card that is correct from the first frame.
local function blankCard()
	setMapBackdrop(nil, false) -- back to the fallback art, not the last profile's map
	winsLabel.Text = ""
	rateLabel.Text = ""
	levelLabel.Text = ""
	levelShadow.Text = ""
	kartName.Text = ""
	kartImage.Visible = false
	if rankBadge then
		rankBadge.Visible = false
	end
	for _, tile in abilityTiles do
		stopTileShine(tile)
		tile.Visible = false
	end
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
	-- Through the registry, not straight into reveal(): this card is an exclusive screen, so it has to
	-- close whatever panel is up (and be closed BY the next one). MenuManager's setOpen calls back into
	-- reveal with the target parked below.
	pendingTarget = { userId = userId, displayName = displayName, username = username }
	MenuManager.open(MENU_ID)
end

local function reveal(userId: number, displayName: string?, username: string?)
	dprint("open profile for userId", userId)
	cardOpen = true
	clearTarget()
	-- The stats come a round-trip later, so the previous player's card would ride in on the entrance.
	-- Clear everything fillCard writes and let it fill them back. The numbers matter as much as the
	-- tiles now that a profile can be fetched for someone in ANOTHER server: that read can come back
	-- empty (no saved profile, or the DataStore said no), and a card that keeps the last player's
	-- wins is worse than one that shows none.
	blankCard()
	-- The card is the whole screen, but neither half of that is ours: `exclusive = "profile"` on the
	-- registration blanks the lobby chrome and the touch controls, and `modal = true` raises the blur —
	-- both driven by MenuManager off "is this menu open", so a card closed by a peer opening (rather
	-- than by its own X) can't skip either release. The controller never writes cardGui.Visible.
	UIAnim.riseIn(cardFrame)
	watchViewed(Players:GetPlayerByUserId(userId))
	if actionsRow and actionsRow.Visible then
		UIAnim.riseIn(actionsRow)
	end
	UiSound.play(UiSound.OPEN, 0.5)
	PlayerThumb.set(avatarIcon, userId)
	nameLabel.Text = DisplayName.text(displayName)
	userLabel.Text = if username then DisplayName.user(username) else ""

	-- WHICH CARD THIS ANSWER IS FOR. `cardOpen` alone is not enough: opening one profile and then
	-- another before the first replies let the FIRST answer land on the SECOND card, which is the
	-- worst version of stale -- one player's name over another's record, with nothing to show it
	-- happened. The stamp is re-read after the round trip and a late answer is dropped.
	cardGen += 1
	local gen = cardGen
	task.spawn(function()
		local _, data = Network.invoke("ProfileRequest", userId)
		if not (cardOpen and data) or gen ~= cardGen then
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
	watchViewed(nil)
	for _, tile in abilityTiles do
		stopTileShine(tile)
	end
	-- The chrome coming back behind the card (and the wrapper going down with it, Dim backdrop
	-- included, or it would keep eating clicks) rides on the `profile` context, which MenuManager drops
	-- once this exit has landed.
	UIAnim.sinkOut(cardFrame)
end

local function registerTap(other: Player)
	if armedTarget == other then
		PlayerProfileController.open(other)
		return
	end
	setTarget(other) -- touch: first tap also selects + shows the prompt
	arm(other)
end

-- LIFECYCLE -----------------------------------------------------------------

function PlayerProfileController:Init()
	local gui = player:WaitForChild("PlayerGui")
	buildWorldGuis(gui)
	local ok = findCard(gui)
	dprint("Init done (card found:", ok, ")")

	-- "panel" group: opening any other panel closes this card, and opening this closes them. `modal`
	-- hands the blur to MenuManager. `cue = false` — reveal/close play their own open/close cue.
	MenuManager.register(MENU_ID, {
		group = "panel",
		roots = { cardGui :: Instance },
		modal = true,
		exclusive = "profile", -- the card is the whole screen; MenuManager raises + drops it with us
		freeze = false, -- a lobby overlay: keep walking while you read someone's card
		cue = false,
		setOpen = function(on)
			if not on then
				PlayerProfileController.close()
				return
			end
			local t = pendingTarget
			pendingTarget = nil
			if not t then
				-- Opened with nobody to show (the launcher list, which offers every registered menu).
				-- Hand the slot straight back rather than leaving the registry believing a card is up.
				task.defer(MenuManager.close, MENU_ID, true)
				return
			end
			reveal(t.userId, t.displayName, t.username)
		end,
	})
end

function PlayerProfileController:Start()
	camera = workspace.CurrentCamera
	dprint("Start: hover/click listeners active")

	Network.onClient("DuelChallengeResult", onDuelResult)
	Network.onClient("PartyInviteResult", onPartyResult)

	local acc = 0
	RunService.RenderStepped:Connect(function(dt)
		-- Leaving the lobby closes the card outright.
		if not inLobby() then
			if cardOpen then
				MenuManager.close(MENU_ID, true) -- silent: the player didn't dismiss it, they left the lobby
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
		if InputMode.isTouch() then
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
			if armedTarget == target then
				dprint("double-click -> open", target.Name)
				PlayerProfileController.open(target)
			else
				dprint("first click on", target.Name, "(click again to open)")
				arm(target)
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
