--!strict
--@title: LobbyGuideController
--[[@description:
	Draws whichever lobby beat the server put on the player (the LobbyGuide attribute, written by
	Services/Round/Tutorial/LobbyGuideService): chevrons running from the player to Armin's shelf
	ring, then the click icon on the HUD's PLAY button.

	TWO KINDS OF BEAT, and the step says which. A WORLD beat (`landmark`) is the beam below. A UI beat
	(`ui`) is a button on a screen the player is already looking at, so it draws no beam at all -- the
	icon goes on the node itself, the way the shelf's own card is pointed at once the wall is open.

	ONE STRAIGHT BEAM, deliberately. It points at the thing; it does not walk you there. A
	PathfindingService version of this existed and was worse -- a route is a chain of beams, every
	joint restarts the chevron tiling, and short legs mangle it. A single beam has no joints, needs no
	re-routing as the player moves, and re-aims itself off its two attachments for free.

	The straight line does pass through lobby geometry on the long queue run. That is the accepted
	trade for a trail that reads cleanly.

	STREAMING. Lobby parts arrive late and are REPLACED each time they re-enter range, so the target is
	re-resolved whenever the attribute changes and re-armed off DescendantAdded -- never once at boot.
]]

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
-- By path, not Import(): the Step type below is read off this module, and Import() hands back `any`.
local LobbyGuideConfig = require(game:GetService("ReplicatedStorage").Config:WaitForChild("LobbyGuideConfig"))
local NoticeConfig = Import("Config/NoticeConfig")
local Notice = Import("Notice")
local Network = Import("Scripts/Network")
local IconConfig = Import("Config/IconConfig")
local Pointer = Import("Pointer")
local TutorialText = Import("TutorialText")
local MenuManager = Import("MenuManager")
local UI = Import("UI")
local GarageData = Import("GarageData")
local DataController = Import("DataController")
local Log = Import("Scripts/Log")

local LobbyGuideController = {}

local player = Players.LocalPlayer
local BEAM_NAME = "LobbyGuideBeam"
local CFG = LobbyGuideConfig.Beam
-- How often the target is re-checked: it is only a FindFirstChild and a distance compare, and it
-- exists so walking toward a different queue station re-aims at the nearer pad.
local RECHECK = 1

local liveStep: string? = nil
local liveTarget: BasePart? = nil
local pointedNode: GuiObject? = nil
-- Pointer.attention's stop() is the ONLY thing that ends the pulse -- Pointer.clear takes the icon down
-- and leaves the node breathing. Dropping this handle is what kept the bought card animating under the
-- icon that had already moved to the close plate.
local stopAttention: (() -> ())? = nil
-- The item the live beat sent them to buy, HELD past the beat itself: the server advances to the queue
-- step the moment they own it, and the player is still standing in front of the open wall.
local shopItem: string? = nil
-- ...and the menu it lives in, held for the same reason. Asked whether the shelf is still up: the
-- panel's own Visible outlives its close animation, and MenuManager flips on the press.
local shopMenu: string? = nil
local closingAt: number? = nil
-- THE HOLD. `lockedAt` is when it started (LobbyGuideConfig.LockSeconds is measured off it) and
-- `lockSpent` is set when that ran out, so a beat that has already been let go is never re-locked.
-- `frozen` remembers the humanoid's real speeds so the thaw restores THEM rather than zeroes.
local lockedAt: number? = nil
local lockSpent = false
local frozen: { hum: Humanoid, walk: number, jumpPower: number, jumpHeight: number }? = nil
local beam: Beam? = nil
local originAttachment: Attachment? = nil
local targetAttachment: Attachment? = nil
local looping = false

local function rootPart(): BasePart?
	local character = player.Character
	return character and character:FindFirstChild("HumanoidRootPart") :: BasePart?
end

local function liveStepDef(): LobbyGuideConfig.Step?
	return if liveStep then LobbyGuideConfig.stepById(liveStep) else nil
end

-- A UI BEAT HAS NO BEAM. "Press Play" is a button on the HUD, not a place in the lobby, so the icon
-- goes straight on it and nothing is drawn in the world. `Main` where the art wraps a hit target in a
-- frame (the lobby PLAY plate does), and nil while the screen is hidden -- the button is blanked under
-- the results screen, and an icon parked on it there points at nothing.
local function resolveUiNode(step: LobbyGuideConfig.Step): GuiObject?
	local ui = step.ui
	if not ui then
		return nil
	end
	local screen = UI.get(ui.screen)
	local found = screen and screen:FindFirstChild(ui.node, true)
	if not found then
		return nil
	end
	if not (found:IsA("GuiObject") and found.Visible) then
		return nil
	end
	local main = found:FindFirstChild("Main")
	return if main and main:IsA("GuiObject") and main.Visible then main else found
end

-- The part to aim at: the CLOSEST descendant carrying the step's part name, because a landmark like
-- "QUEUE 1" is a folder of eight stations and the useful one is the one they are standing nearest.
-- Returns nil while the lobby chunk is still streaming in.
local function resolveTarget(step: LobbyGuideConfig.Step, root: BasePart): BasePart?
	local landmark = if step.landmark then Workspace:FindFirstChild(step.landmark, true) else nil
	if not landmark then
		return nil
	end
	if landmark:IsA("BasePart") and not step.part then
		return landmark
	end
	local best: BasePart? = nil
	local bestDistance = math.huge
	for _, descendant in landmark:GetDescendants() do
		if descendant:IsA("BasePart") and (not step.part or descendant.Name == step.part) then
			local distance = (descendant.Position - root.Position).Magnitude
			if distance < bestDistance then
				best, bestDistance = descendant, distance
			end
		end
	end
	if best then
		return best
	end
	return if landmark:IsA("Model") then landmark.PrimaryPart else nil
end

-- Nothing here holds the wall open: a player who closes it themselves (or has it closed for them)
-- clears `closingAt`, and this then finds its arming stale and does nothing.
local function armAutoClose(item: string)
	local armed = closingAt
	task.delay(LobbyGuideConfig.ShopCloseDelay, function()
		if closingAt ~= armed or shopItem ~= item then
			return
		end
		local StockShop = Import("StockShopController")
		if StockShop.IsOpen() then
			StockShop.close()
		end
	end)
end

-- The refusal SAYS SO, wherever one is still made. A button that does nothing reads as broken, which
-- is a worse first minute than a button that tells you why. With LobbyGuideConfig.HoldLobby off this
-- fires for nothing client-side, and the remote below is the server's own half.
local lastRefusalAt = 0
local function refused(what: string?)
	-- Throttled: a player mashing the hotbar would otherwise stack a column of identical toasts.
	if os.clock() - lastRefusalAt < 2 then
		return
	end
	lastRefusalAt = os.clock()
	Notice.fail(NoticeConfig.Text.TutorialFirst, { icon = IconConfig.FLAG })
	Log.printf("[LobbyGuide] refused %s: a beat is still live", tostring(what))
end

-- ARMED ONLY WHERE IT HAS A JOB, which with the holds off is the last beat alone: THE BEAT ANSWERS ITS
-- OWN PANEL where it names a mode, so pressing PLAY queues outright rather than handing a player who
-- has raced once a wall of nine modes. In the guard and not on the button, because it is the only door
-- every way in goes through -- the press, and the pad's ButtonX, which opens the picker directly.
-- MenuManager holds exactly one open guard, so a beat with nothing to say leaves the slot empty.
--
-- Inside, the step is read at call time rather than captured: the guard outlives the step that raised it.
local function holdMenus(step: LobbyGuideConfig.Step?)
	if not (step and (LobbyGuideConfig.HoldLobby or step.queueMode)) then
		MenuManager.setOpenGuard(nil)
		return
	end
	MenuManager.setOpenGuard(function(id: string): boolean
		local live = liveStepDef()
		if live and live.allowMenu == id then
			if live.queueMode then
				Import("PlayMenuController").Queue(live.queueMode)
				return false
			end
			return true
		end
		if not LobbyGuideConfig.HoldLobby then
			return true
		end
		refused(id)
		return false
	end)
end

local function humanoid(): Humanoid?
	local character = player.Character
	return character and character:FindFirstChildOfClass("Humanoid")
end

-- Pin the character where it stands. Both jump properties, because which one the humanoid obeys is a
-- Workspace setting; writing the inactive one is free and means this does not break if it changes.
local function freeze()
	if frozen then
		return
	end
	local hum = humanoid()
	-- Never capture a zero as "their real speed": something else already owns this humanoid (a kart
	-- mount, another panel), and restoring our capture later would write its freeze back over them.
	if not hum or hum.WalkSpeed <= 0 then
		return
	end
	frozen = { hum = hum, walk = hum.WalkSpeed, jumpPower = hum.JumpPower, jumpHeight = hum.JumpHeight }
	hum.WalkSpeed, hum.JumpPower, hum.JumpHeight = 0, 0, 0
end

local function thaw()
	local held = frozen
	frozen = nil
	-- Only if it is still the character we pinned: a respawn we missed already handed the player a
	-- humanoid with its own speeds, and writing ours onto it would be the restore doing the damage.
	if held and held.hum.Parent then
		held.hum.WalkSpeed, held.hum.JumpPower, held.hum.JumpHeight =
			held.walk, held.jumpPower, held.jumpHeight
	end
end

-- ONE PURCHASE, ONE BEAT. While the guided shelf is open and unbought there is nowhere else to be:
-- the panel refuses every close (MenuManager's guard covers the X, the close key and the pad's B at
-- once) and the character is pinned so they cannot simply walk out from under it.
--
-- Never a hold without an end: LockSeconds releases everything and marks the hold spent, because at
-- that point whatever is wrong is worse than the player being free.
local function setLock(on: boolean)
	if not LobbyGuideConfig.LockUntilBought or lockSpent then
		on = false
	end
	if on == (lockedAt ~= nil) then
		return
	end
	if on then
		lockedAt = os.clock()
		MenuManager.setCloseGuard("StockShop", function()
			return false
		end)
		freeze()
		Log.printf("[LobbyGuide] holding the purchase: panel locked and player pinned")
	else
		lockedAt = nil
		MenuManager.setCloseGuard("StockShop", nil)
		thaw()
	end
end

-- Called from the same 1s sweep that re-aims the beam, so the hold cannot outlive its ceiling even if
-- nothing else about the beat changes.
local function expireLock()
	if not lockedAt or lockSpent then
		return
	end
	if os.clock() - lockedAt < LobbyGuideConfig.LockSeconds then
		return
	end
	lockSpent = true
	setLock(false)
	Log.printf("[LobbyGuide] purchase hold timed out after %ds; letting the player go",
		LobbyGuideConfig.LockSeconds)
	Notice.ok(NoticeConfig.Text.ShopAlwaysOpen, { icon = IconConfig.SHOP })
end

-- THE BEAM ENDS AT THE SHELF; the click icon carries it the rest of the way. Once the wall is open the
-- player is looking at twenty cards, and "the one you were sent here for" is not something a beam
-- outside the UI can say.
--
-- Pointer is a SINGLETON shared with the ability picker and the tutorial's touch cues. Every icon this
-- raises is taken down through its own stop(), so the pulse can never outlive the beat that asked for
-- it; a system that took the icon over meanwhile re-points it on its own sweep.
-- THE WHEEL BEAT ENDS IN TWO PANELS, not one. The icon starts on the hotbar's Backpack button (the
-- step's own `ui` node), moves onto the wheel's tile once the grid is up, and onto the card's Open
-- button once the tile is clicked -- the same walk the shelf beat does from the ring to the card.
-- nil at any stage means "nothing better than the button", and the caller falls back to it.
--
-- Lazily required: both panels load well after this controller, and pulling the backpack into this
-- module's boot to point at it once is the wrong trade.
local function itemNode(item: string): GuiObject?
	local Detail = Import("ItemDetailController")
	local onCard = Detail and Detail.actionNode(item)
	if onCard then
		return onCard
	end
	local Backpack = Import("BackpackController")
	return Backpack and Backpack.tileFor(item)
end

-- Which strip the spray tiles were last brought into view for, so the guide scrolls once per visit
-- rather than every recheck -- the player is allowed to scroll the strip themselves after that.
local sprayShown: Instance? = nil

-- THE SPRAY BEAT IS TWO BUTTONS DEEP: the hotbar button, then the SPRAYS door inside the garage. It
-- stops there. Each stage is read off where the garage actually IS rather than off anything this file
-- was told, so a player who walks half of it themselves is picked up wherever they stopped.
--
-- THE TILE ITSELF IS NEVER POINTED AT. An icon parked on one tile of a strip reads as "this exact
-- square is the answer" for a beat whose answer is really "put a colour on your kart" -- and it sat on
-- top of the art it was asking them to look at. The strip is SCROLLED to their spray instead, which
-- says the same thing without covering it.
--
-- AND IT STOPS THE MOMENT THE SPRAY GOES ON. No icon on the X yet: the kart they just painted is the
-- payoff, and an arrow over it is onboarding talking across the one moment it spent four beats
-- building. The way out is its own beat (`garageExit`), which the server holds back for SprayLookDelay
-- so it arrives after the look rather than over it.
local function sprayNode(): GuiObject?
	local Showcase = Import("KartShowcaseController")
	if not (Showcase and Showcase.IsOpen()) then
		sprayShown = nil -- garage shut: the next open scrolls again
		return nil
	end
	local S = Import("GarageState")
	local kart = S and S.currentKart()
	if not kart then
		return nil
	end
	local kartId = kart.Id
	if GarageData.equippedSkinOf(kartId) ~= "Default" then
		return nil -- worn: the kart has the screen now
	end
	local onStrip = S.card and S.card.stage == "customise" and S.subMode == "paint"
	if not onStrip then
		sprayShown = nil -- they left the strip; the next visit scrolls again
		return S.railPaint
	end
	-- ON THE STRIP: no icon, just bring their spray into view. Scoped to the FOCUSED kart because that
	-- is what the strip is listing -- a wheel spray is unlocked on one kart (docs/trading.md), and the
	-- guide grants one on the equipped kart when the wheel did not (LobbyGuideService.ensureSprayToWear).
	if sprayShown ~= S.kartScroll then
		for _, tile in S.kartTiles do
			local id = tile.paintId
			if type(id) == "string" and id ~= "Default" and GarageData.ownsSkin(id, kartId) then
				sprayShown = S.kartScroll
				Import("GarageRefresh").scrollToTile(tile.btn or tile.slot)
				break
			end
		end
	end
	return nil
end

-- ...AND THEN THE WAY OUT, once that look is over. The garage's own X, found where the garage is
-- rather than through resolveUiNode: a UI beat is dropped while any menu is open, and this one is only
-- ever asked with the garage up. nil once it is shut, which is also how the beat answers.
local function garageExitNode(): GuiObject?
	local Showcase = Import("KartShowcaseController")
	if not (Showcase and Showcase.IsOpen()) then
		return nil
	end
	local screen = UI.get("KartsGarage")
	local widget = screen and screen:FindFirstChild("CloseButton", true)
	if not (widget and widget:IsA("GuiObject") and widget.Visible) then
		return nil
	end
	-- The authored X is a FRAME wrapping the real ImageButton (GarageHud binds `Main`, not the frame).
	local main = widget:FindFirstChild("Main")
	return if main and main:IsA("GuiObject") and main.Visible then main else widget
end

local function updatePointer()
	local step = liveStepDef()
	local liveItem = step and step.shopItem
	if liveItem then
		shopMenu = step and step.allowMenu
	end
	-- Lazily: the ability wall is a lobby panel that loads well after this controller, and requiring it
	-- at the top would pull the whole shop into this module's boot.
	local StockShop = if liveItem or shopItem then Import("StockShopController") else nil
	-- BOTH, because the two disagree for a beat at each end of a close: the panel stays Visible through
	-- its exit animation while MenuManager flips on the press itself. Waiting on Visible alone left the
	-- click icon sitting on the X for a second after it was clicked, which reads as a button that did
	-- not take -- and the player presses it again.
	local open = StockShop ~= nil
		and StockShop.IsOpen()
		and (shopMenu == nil or MenuManager.isOpen(shopMenu))
	if not open then
		shopItem, closingAt = liveItem, nil
	else
		shopItem = liveItem or shopItem
	end

	local node: GuiObject? = nil
	local item = shopItem
	-- Spotlight the SHELF's card and nothing else: dimming the lobby around the PLAY button would put
	-- a full-screen wash over a world the player can walk around in.
	local inShelf = open and item ~= nil -- ...and true for the wheel's tile below, for the same reason
	-- The hold is exactly "the guided shelf is open and the thing is not bought yet". Both halves are
	-- already computed here, so it can never disagree with what the icon is pointing at.
	setLock(open and item ~= nil and not GarageData.owns("Abilities", item))
	if open and item then
		if GarageData.owns("Abilities", item) then
			-- BOUGHT, and the beat is already over server-side. Pointing at the card again would read as
			-- "buy it again", so the icon moves to the way OUT -- and the panel closes itself for a player
			-- who does not recognise the X, because the next beat's arrow is out in the lobby.
			node = StockShop.closeNode()
			if not closingAt then
				closingAt = os.clock() + LobbyGuideConfig.ShopCloseDelay
				armAutoClose(item)
			end
		else
			closingAt = nil
			node = StockShop.reveal(item)
		end
	end
	-- An INVENTORY beat, which lives inside a panel of its own: the wheel's tile, then the Open button
	-- on its card. Asked before the UI branch below, which is the same beat's hotbar button and only
	-- right while nothing is open.
	if not node and step and step.item then
		node = itemNode(step.item :: string)
		inShelf = inShelf or node ~= nil
	end
	-- ...and the garage beat, which is the same shape one panel deeper.
	if not node and step and step.sprays then
		node = sprayNode()
		inShelf = inShelf or node ~= nil
	end
	if not node and step and step.garageExit then
		node = garageExitNode()
		inShelf = inShelf or node ~= nil
	end
	-- A UI beat, once nothing louder wants the icon. Dropped while ANY menu is up: the picker opens
	-- over the button, and an icon still tapping away underneath it is pointing through a panel.
	if not node and step and step.ui and not MenuManager.anyOpen() then
		node = resolveUiNode(step)
	end
	if node and node == pointedNode and Pointer.isOn(node) then
		return
	end
	if stopAttention then
		stopAttention()
		stopAttention, pointedNode = nil, nil
	end
	if node then
		-- Spotlit in the shelf, where the wall is twenty cards and a first-timer has no way to tell
		-- which one the beat meant. Legal there because they are stood still in a menu.
		stopAttention = Pointer.attention(node, { spotlight = inShelf })
		pointedNode = node
	end
end

local function clearVisuals()
	if beam then
		beam:Destroy()
		beam = nil
	end
	if originAttachment then
		originAttachment:Destroy()
		originAttachment = nil
	end
	if targetAttachment then
		targetAttachment:Destroy()
		targetAttachment = nil
	end
end

local function draw(root: BasePart, target: BasePart)
	clearVisuals()

	local from = Instance.new("Attachment")
	from.Name = BEAM_NAME .. "Origin"
	from.Position = Vector3.new(0, CFG.Height, 0)
	from.Parent = root

	local to = Instance.new("Attachment")
	to.Name = BEAM_NAME .. "Target"
	to.Parent = target
	-- World, not local: the lift has to be world-up, and a target like the shop ring is a rotated union
	-- whose own Y is not.
	to.WorldPosition = target.Position + Vector3.new(0, target.Size.Y * 0.5 + CFG.TargetHeight, 0)

	local made = Instance.new("Beam")
	made.Name = BEAM_NAME
	made.Attachment0, made.Attachment1 = from, to
	made.Texture = LobbyGuideConfig.ArrowTexture
	made.TextureMode = Enum.TextureMode.Wrap
	-- A WHOLE NUMBER OF CHEVRONS, so the far end lands on a complete arrow instead of a clipped one.
	-- Rounded on the RATIO: stretching a chevron to 1.5x and squashing it to 0.75x look equally wrong,
	-- but plain rounding always picks the stretch.
	local span = (to.WorldPosition - from.WorldPosition).Magnitude
	local ideal = CFG.Width * LobbyGuideConfig.ArrowAspect
	local exact = math.max(span, ideal) / ideal
	local lower = math.max(1, math.floor(exact))
	local tiles = if math.abs(math.log(exact / lower)) <= math.abs(math.log(exact / (lower + 1)))
		then lower
		else lower + 1
	made.TextureLength = span / tiles
	-- CFG.Speed is STUDS/s; Beam.TextureSpeed is tiles/s.
	made.TextureSpeed = CFG.Speed / made.TextureLength
	made.Width0, made.Width1 = CFG.Width, CFG.Width
	made.Color = ColorSequence.new(CFG.Color)
	made.Transparency = NumberSequence.new(CFG.Transparency)
	made.FaceCamera = true
	made.LightEmission = 1
	made.LightInfluence = 0
	-- Straight. CurveSize control points run along each attachment's LOOK vector rather than up, so on
	-- a target like the shop ring (look vector horizontal) any curve bows the ribbon sideways.
	made.CurveSize0, made.CurveSize1 = 0, 0
	made.ZOffset = 0.1
	made.Parent = root

	originAttachment, targetAttachment, beam = from, to, made
	liveTarget = target
end

-- Re-asserted rather than shown once: the race cue retires every teaching overlay on the way out of
-- the race, which lands after this beat's banner has already gone up on the return to the lobby.
local function keepBanner(step: LobbyGuideConfig.Step?)
	if step and step.banner and not TutorialText.isShowing() then
		TutorialText.show(step.banner, nil, { gradient = false })
	end
end

-- The beam re-aims itself off its attachments, so this is not an update loop: it only watches for the
-- target being replaced by streaming, destroyed, or beaten by a nearer one.
local function ensureLoop()
	if looping then
		return
	end
	looping = true
	task.spawn(function()
		while liveStep do
			local root = rootPart()
			local step = liveStepDef()
			-- QUIET BEHIND A PANEL. The beats no longer hold the lobby shut, so the player opens the
			-- garage, the backpack or the settings mid-beat -- and a beam still running underneath one
			-- is pointing at a lobby they cannot see (in the garage, at a lobby 2000 studs behind the
			-- camera). It comes down and is drawn again on the way out, which is the whole deal the
			-- beat now offers: it waits. updatePointer drops the click icon for the same reason.
			if MenuManager.anyOpen() then
				if beam then
					liveTarget = nil
					clearVisuals()
				end
			elseif root and step and not step.ui then
				local target = resolveTarget(step, root)
				local stale = beam == nil
					or (liveTarget ~= nil and liveTarget.Parent == nil)
					or (originAttachment ~= nil and originAttachment.Parent ~= root)
				if target and (target ~= liveTarget or stale) then
					draw(root, target)
				end
			end
			-- Here as well as off MenuManager: the wall rebuilds its cards on a shelf rotation, so the
			-- node the icon is parked on can be destroyed under it while the panel stays open.
			updatePointer()
			keepBanner(step)
			expireLock()
			task.wait(RECHECK)
		end
		looping = false
		liveTarget = nil
		clearVisuals()
		updatePointer()
	end)
end

local function refresh()
	local stepId = player:GetAttribute(LobbyGuideConfig.ATTR)
	if typeof(stepId) ~= "string" or stepId == "" then
		liveStep = nil
		-- Dropped with the beat, which the server also clears whenever the player is not lobby-side --
		-- so a race or training lifts this on its own rather than needing to know about it.
		holdMenus(nil)
		TutorialText.hide()
		updatePointer()
		return
	end
	local step = LobbyGuideConfig.stepById(stepId)
	if not step then
		Log.printf("[LobbyGuide] unknown step %q", stepId)
		return
	end
	holdMenus(step)
	if stepId ~= liveStep then
		liveStep = stepId
		liveTarget = nil
		clearVisuals()
		-- Held for the whole beat, not timed: the sentence should still be up when they arrive. It
		-- REPLACES the toast -- the same instruction twice on one screen reads as two instructions.
		if step.banner then
			TutorialText.show(step.banner, nil, { gradient = false })
		else
			TutorialText.hide()
			Notice.ok(step.label, { icon = if step.shopItem then IconConfig.SHOP else IconConfig.FLAG, ambient = true })
		end
	end
	ensureLoop()
end

function LobbyGuideController:Init() end

function LobbyGuideController:Start()
	player:GetAttributeChangedSignal(LobbyGuideConfig.ATTR):Connect(refresh)
	-- The server refuses things this side never sees: the training pad and the queue pads are
	-- walk-into triggers, so the only thing the player would otherwise notice is a pad that did
	-- nothing.
	Network.onClient("LobbyGuideBlocked", refused)
	-- Immediate, where the loop below is only the safety net: the icon has to be on the card by the
	-- time the open animation settles, not up to a second later.
	MenuManager.observe(function()
		updatePointer()
	end)
	-- Same reason: the icon has to leave the card the instant the purchase lands, not on the next sweep.
	DataController:OnReady(function()
		DataController:OnChange("OwnedAbilities", updatePointer)
	end)
	player.CharacterAdded:Connect(function()
		task.wait(0.5)
		-- The humanoid we pinned is gone, so the capture describes nothing. Dropped rather than
		-- restored: writing old speeds onto a fresh character is how a freeze outlives its panel.
		frozen = nil
		if lockedAt then
			freeze()
		end
		liveTarget = nil
		clearVisuals()
		refresh()
	end)
	refresh()
end

return LobbyGuideController
