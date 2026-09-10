--@title: InteractionController
--[[@description: Lobby "press E" proximity prompts. Raises one card, drawn in PlayerGui.WorldPrompts and
	tracking the nearest part tagged "LobbyInteract" (attrs Title/Prompt/Action/Range, plus Key/PadKey
	where the default E / ✕ would collide with a kart's abilities), and opens the panel
	a controller registered via registerPanel(action, fn). The whole card is a button, which is the whole
	interaction on touch — where it reads "TAP" and there is no key to arm. Code-driven contexts
	(setContext, e.g. training kart switch on M) arm the key silently — no on-screen hint. ]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Templates = ReplicatedStorage:WaitForChild("Assets"):WaitForChild("Templates")

-- The local player's KART, for the half of the game where they have no body: read through Karts, which
-- is where a kart's position is allowed to be read from (MatchScene.bodyOf answers "which instance").
local Karts = require(ReplicatedStorage.Scripts.Abilities.Util.Karts)

local Shared = script.Parent:WaitForChild("Shared")
local MenuManager = require(Shared:WaitForChild("MenuManager"))
local UIAnim = require(Shared:WaitForChild("UIAnim"))
local InputMode = require(Shared:WaitForChild("InputMode"))
local Keybinds = require(Shared:WaitForChild("Keybinds"))

local TAG = "LobbyInteract"
local PROMPT_NAME = "JumpPadPrompt" -- the art: a Templates billboard whose Template frame IS the card
local DEFAULT_RANGE = 14
local KEY = Enum.KeyCode.E
-- Per-action key overrides; anything not listed uses KEY. The kart switch (training)
-- is on M by request, so the rest of the lobby prompts stay on E.
local ACTION_KEYS: { [string]: Enum.KeyCode } = {
	["kart-switch"] = Enum.KeyCode.M,
}
-- A pad you drive up to cannot use the default key: E is ability slot 2 and ✕ is slot 3, so one press by
-- the training wheels would cast AND open the shop. `Key` / `PadKey` on the PAD name the KeyCode to use
-- instead -- on the pad rather than on the action, because it is where the pad stands that decides it.
local keyByName: { [string]: Enum.KeyCode }? = nil
local scolded: { [BasePart]: true } = setmetatable({}, { __mode = "k" }) :: any
local function keyOn(part: BasePart?, attr: string): Enum.KeyCode?
	local name = part and part:GetAttribute(attr)
	if type(name) ~= "string" then
		return nil
	end
	if not keyByName then
		local map: { [string]: Enum.KeyCode } = {}
		for _, item in Enum.KeyCode:GetEnumItems() do
			map[item.Name] = item
		end
		keyByName = map
	end
	local key = (keyByName :: any)[name]
	-- Once per pad: the card is redrawn several times a second, and a typo would otherwise scroll the
	-- output past everything else in it.
	if not key and not scolded[part :: BasePart] then
		scolded[part :: BasePart] = true
		warn(`[InteractionController] {(part :: BasePart):GetFullName()} {attr}="{name}" is not a KeyCode`)
	end
	return key
end

local function keyFor(part: BasePart?, action: string?): Enum.KeyCode
	return keyOn(part, "Key") or (action and ACTION_KEYS[action]) or KEY
end

-- The pad half of a prompt key. Circle is the default: it is free in-kart (ability 3 moved to Cross)
-- and cannot collide with its menu-back duty, because isSuppressed() stands every prompt down while a
-- panel is open. A prompt is proximity-gated -- only ever one is armed -- so one shared button is
-- normally enough.
--
-- kart-switch is the exception, and deliberately: it opens the GARAGE, which is D-pad ← from the lobby
-- (GamepadNavController). Reaching the same screen with the same button in both places is worth more
-- than the tidiness of one prompt button, and the lobby shortcut stands down while you hold a kart, so
-- the two can never both answer a press.
-- NOT ButtonB (○ / B). That button means BACK on every console, and MenuManager binds it to closing
-- the top menu -- so a prompt reading "○ to open the Shop" taught the opposite of what the same button
-- does everywhere else in the game, and the shelf it opened was then closed by the button the player
-- had just learned opens things.
--
-- ButtonA (✕) instead, which is what a console player already reaches for to confirm, and what the
-- Garage's own buy / equip / shop widgets are bound to. Every other face and shoulder button is taken
-- in a context this prompt can appear in: X and Y are the lobby PlayMenu / InviteFriends shortcuts,
-- the D-pad is the other four, ButtonSelect toggles the cursor, L1 is PadHint.BACK, and R1/L1 + L2 are
-- drift and brake -- which a lobby CRUISER has armed while standing next to a pad.
--
-- The one cost is that the engine's control module also has ButtonA on jump, so interacting hops the
-- character. A cosmetic hop beats a button that drifts the kart you are sitting in, and beats one that
-- means "back" everywhere else in the game.
local PAD_KEY = Enum.KeyCode.ButtonA
local ACTION_PAD_KEYS: { [string]: Enum.KeyCode } = {
	["kart-switch"] = Enum.KeyCode.DPadLeft,
}
local function padKeyFor(part: BasePart?, action: string?): Enum.KeyCode
	return keyOn(part, "PadKey") or (action and ACTION_PAD_KEYS[action]) or PAD_KEY
end

local InteractionController = {}

-- The training hint bar names the same two keys this arms, and a bar that disagrees with the pad you
-- are stood on is worse than no bar.
function InteractionController.promptKeys(action: string?): (Enum.KeyCode, Enum.KeyCode)
	return keyFor(nil, action), padKeyFor(nil, action)
end

local player = Players.LocalPlayer
local panels: { [string]: (BasePart?) -> () } = {}
type Context = { prompt: string, action: string }
local contexts: { [string]: Context } = {}
-- What an action's card SAYS, when this server makes the pad mean something else than the place file
-- authored (ranked off a hub offers the trip home instead). Set by the owning controller.
local labels: { [string]: { title: string, prompt: string } } = {}

-- Panels that route through MenuManager (every lobby panel + the kart menus, all group "panel")
-- suppress prompts just by being open — no open/close bookkeeping to get out of sync. `suppressed`
-- is only for the training panels, which own their own visibility.
local suppressed = false
local function isSuppressed(): boolean
	return suppressed or MenuManager.groupOpen("panel")
end

local activeAction: string? = nil
local activePart: BasePart? = nil

-- Is a prompt armed right now? Anything else claiming Circle in the same zone has to stand down while
-- one is up, or a single press fires both (leaving training AND opening the pad you are stood on).
-- Declared HERE, below the two locals it reads: a function body above them would capture globals.
function InteractionController.hasPrompt(): boolean
	return activeAction ~= nil and not isSuppressed()
end

-- ONE card, in the PLAYER'S GUI (PlayerGui.WorldPrompts.InteractPrompt), tracking the pad you are stood
-- at rather than hanging off it. A BillboardGui is reached through a RAYCAST at the part it is parented
-- to, so the button on a world card is blocked by whatever art stands in front of it -- which for the
-- shop pads is the prop the card is advertising. In the player's gui the card is an ordinary button: the
-- WHOLE card is pressable, on touch and on mouse, with nothing in the world able to eat the press.
--
-- Only ever one prompt is armed, so one card serves every pad. It is cloned from
-- ReplicatedStorage.Assets.Templates.JumpPadPrompt.Template (Background / JumpPad / View / Point > Point):
-- a new pad needs a tag and its attributes, and no art at all.
type Card = {
	screen: ScreenGui,
	anchor: Frame, -- moved to the pad's screen point every frame; the card animates INSIDE it
	card: Frame,
	title: TextLabel,
	verb: TextLabel,
	key: TextLabel,
}

local FOLDER_NAME = "WorldPrompts"
local SCREEN_NAME = "InteractPrompt"
-- Over the lobby HUD (LobbyUI is -1), under the panels it opens (ModalUI 41, Notice 150). Input follows
-- the same order: below the HUD, any lobby widget the card happens to sit behind eats the press instead,
-- which is the bug this whole card exists to fix.
local DISPLAY_ORDER = 6

-- The card rises into place from DROP pixels below as it pops in.
local DROP = 22
-- Slack around the card, in pixels. A thumb is not a cursor: a press that lands just off the card reads
-- as a press on it.
local TAP_PAD = Vector2.new(28, 22)
-- Width-dominant footprint (docs/responsive-ui): a share of the screen, clamped so it stays readable on a
-- tablet and thumb-sized on a phone. Height follows the art's own aspect.
local WIDTH_SCALE = 0.2
local MIN_WIDTH, MAX_WIDTH = 250, 360
local ASPECT = 3.5556

local card: Card? = nil
local shownPad: BasePart? = nil -- which pad the card is currently up for; nil = down
local targetPart: BasePart? = nil -- the point it tracks: the pad's PadHolder where there is one
local stopPulse: (() -> ())? = nil

-- The button and the key can both answer the same press (a tap that a mouse-emulating device also
-- reports), and a double must still open one panel.
local lastPress = 0
local function pressOpen(action: string, part: BasePart?)
	if os.clock() - lastPress < 0.3 then
		return
	end
	lastPress = os.clock()
	InteractionController.open(action, part)
end

local function sizeCard(c: Card)
	local camera = Workspace.CurrentCamera
	local viewport = if camera then camera.ViewportSize.X else 1280
	local width = math.clamp(viewport * WIDTH_SCALE, MIN_WIDTH, MAX_WIDTH)
	c.card.Size = UDim2.fromOffset(width, width / ASPECT)
end

-- Built on first use rather than at Start: the PlayerGui is there long before the lobby is, and a card
-- nobody has walked up to yet is one the boot has no reason to pay for.
local function ensureCard(): Card?
	local held = card
	if held and held.screen.Parent then
		return held
	end
	local playerGui = player:FindFirstChildOfClass("PlayerGui")
	local template = Templates:FindFirstChild(PROMPT_NAME)
	local art = template and template:FindFirstChild("Template")
	if not (playerGui and art and art:IsA("Frame")) then
		if playerGui then
			warn(`[InteractionController] ReplicatedStorage.Assets.Templates.{PROMPT_NAME}.Template missing — no interact prompts`)
		end
		return nil
	end
	local folder = playerGui:FindFirstChild(FOLDER_NAME)
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = FOLDER_NAME
		folder.Parent = playerGui
	end
	local screen = Instance.new("ScreenGui")
	screen.Name = SCREEN_NAME
	-- A card destroyed by a respawn is one the player walks back to a dead pad (docs: the same trap every
	-- controller-owned screen has).
	screen.ResetOnSpawn = false
	-- The projection below comes from WorldToScreenPoint, which counts the topbar inset, so the overlay
	-- counts it too: one coordinate space, no inset arithmetic anywhere.
	screen.IgnoreGuiInset = false
	screen.DisplayOrder = DISPLAY_ORDER
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	screen.Parent = folder

	local anchor = Instance.new("Frame")
	anchor.Name = "Anchor"
	anchor.BackgroundTransparency = 1
	anchor.Size = UDim2.fromOffset(0, 0)
	anchor.AnchorPoint = Vector2.new(0.5, 0.5)
	anchor.Visible = false
	anchor.Parent = screen

	local shown = art:Clone()
	shown.Name = "Card"
	-- The art ships Interactable OFF, and that flag disables input for the WHOLE subtree: the button below
	-- is present, on top and hit-testable, and still never fires. Cleared here rather than in Studio so a
	-- re-import of the card cannot switch the shop off again.
	shown.Interactable = true
	shown.AnchorPoint = Vector2.new(0.5, 0.5)
	-- Its rest position is the anchor itself, so the pop-in offset and the spring below are the only
	-- things that ever write Position -- the pad's own movement is the ANCHOR's job.
	shown.Position = UDim2.fromOffset(0, 0)
	shown.Visible = true
	shown.Parent = anchor

	local point = shown:FindFirstChild("Point")
	local title = shown:FindFirstChild("JumpPad")
	local verb = shown:FindFirstChild("View")
	local key = point and point:FindFirstChild("Point")
	if not (title and verb and key) then
		warn(`[InteractionController] {art:GetFullName()} needs JumpPad / View / Point.Point`)
		screen:Destroy()
		return nil
	end

	-- The press target: a transparent overlay over the whole card, above everything so a label cannot eat
	-- it, and padded past the art on every side.
	local hit = Instance.new("TextButton")
	hit.Name = "TapHit"
	hit.AnchorPoint = Vector2.new(0.5, 0.5)
	hit.Position = UDim2.fromScale(0.5, 0.5)
	hit.Size = UDim2.new(1, TAP_PAD.X * 2, 1, TAP_PAD.Y * 2)
	hit.BackgroundTransparency = 1
	hit.Text = ""
	hit.ZIndex = 50
	hit.Parent = shown
	hit.Activated:Connect(function()
		local pad = shownPad
		if isSuppressed() or not pad then
			return
		end
		local action = pad:GetAttribute("Action")
		if type(action) == "string" then
			pressOpen(action, pad)
		end
	end)

	local built: Card = {
		screen = screen,
		anchor = anchor,
		card = shown :: Frame,
		title = title :: TextLabel,
		verb = verb :: TextLabel,
		key = key :: TextLabel,
	}
	sizeCard(built)
	local camera = Workspace.CurrentCamera
	if camera then
		camera:GetPropertyChangedSignal("ViewportSize"):Connect(function()
			sizeCard(built)
		end)
	end
	card = built
	return built
end

-- Follows the pad's screen point. Run every frame, not on the prompt poll: at 0.15s the card would drag
-- behind the player's own walk.
local function track()
	local c = card
	local part = targetPart
	if not (c and c.anchor.Visible) then
		return
	end
	local camera = Workspace.CurrentCamera
	if not (part and part.Parent and camera) then
		return
	end
	local at, onScreen = camera:WorldToScreenPoint(part.Position)
	c.card.Visible = onScreen -- behind the camera, or off the edge: the anchor still tracks, the card is just gone
	c.anchor.Position = UDim2.fromOffset(at.X, at.Y)
end

-- `instant` skips the exit spring for a hide that must be gone THIS frame (a panel opening over it).
local function hideCard(instant: boolean?)
	local c = card
	if not (c and shownPad) then
		return
	end
	if stopPulse then
		stopPulse()
		stopPulse = nil
	end
	shownPad = nil
	if instant then
		c.card.Visible = false
		c.anchor.Visible = false
		-- A cut leaves the spring holding the position it was cut at and the fade parked mid-alpha, so the
		-- next entrance would rise from mid-air, half see-through.
		UIAnim.reseat(c.card, "Position")
		UIAnim.clearFade(c.card)
		return
	end
	UIAnim.sinkOut(c.card, DROP, function()
		if not shownPad then
			c.anchor.Visible = false
		end
	end)
end

local function showCard(pad: BasePart, prompt: string, action: string?)
	local c = ensureCard()
	if not c then
		return
	end
	sizeCard(c) -- the camera can be swapped out from under the resize hook (lobby camera handoff)
	local label = if action then labels[action] else nil
	c.title.Text = if label then label.title else tostring(pad:GetAttribute("Title") or pad.Name)
	c.verb.Text = if label then label.prompt else prompt
	-- A plain text key rather than an engine glyph image, so a pad button is named by the shape the
	-- platform prints on it ("ButtonB" would mean nothing).
	c.key.Text = if InputMode.isTouch()
		then "TAP"
		else Keybinds.buttonLabel(if InputMode.isGamepad() then padKeyFor(pad, action) else keyFor(pad, action))
	if shownPad == pad then
		return
	end
	shownPad = pad
	-- Where the card floats is still authored in the world: drag the PadHolder, that is where it sits.
	targetPart = (pad:FindFirstChild("PadHolder") :: BasePart?) or pad
	c.anchor.Visible = true
	track() -- placed before the rise, or the card springs in from wherever the last pad was
	-- riseIn owns Position, scale and the fade under ONE generation stamp. Hand-rolled as popIn plus a
	-- springTo, the entrance raced the hide's still-running Position spring and started from mid-air.
	UIAnim.riseIn(c.card, DROP)
	-- Walking pad to pad never hides the card, so the previous loop is still writing this scale.
	if stopPulse then
		stopPulse()
	end
	stopPulse = UIAnim.pulse(c.key.Parent :: GuiObject, 1.09, 1.3)
end

-- Any card authored onto a pad in the place file is switched off: the prompt is drawn in the player's gui
-- now, and a leftover billboard would sit there as a second copy nobody can press.
local function sweep()
	for _, pad in CollectionService:GetTagged(TAG) do
		local world = pad:FindFirstChild(PROMPT_NAME, true)
		if world and world:IsA("BillboardGui") and world.Enabled then
			world.Enabled = false
		end
	end
end

-- Where the player IS. Their body while they have one -- and they do not while they drive: a kart's
-- driver is drawn by every client and their real character destroyed (PlayerRider.stow), which is why
-- no world prompt had ever appeared in training.
local function playerAt(): Vector3?
	local character = player.Character
	local hrp = character and character:FindFirstChild("HumanoidRootPart")
	if hrp and hrp:IsA("BasePart") then
		return hrp.Position
	end
	return Karts.getPos(Karts.findByOwner(player.UserId))
end

-- nearest tagged part within its range, or nil
local function nearestWorld(): (BasePart?, string?, string?)
	local pos = playerAt()
	if not pos then
		return nil, nil, nil
	end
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
	sweep()
	if isSuppressed() then
		hideCard(true)
		activeAction, activePart = nil, nil
		return
	end
	local part, prompt, action = nearestWorld()
	if part then
		showCard(part, prompt :: string, action)
		activeAction, activePart = action, part
		return
	end
	hideCard()
	-- Code-driven contexts (e.g. training kart switch on M) still arm the key; no on-screen hint is shown.
	local ctx = firstContext()
	activeAction = if ctx then ctx.action else nil
	activePart = nil
end

-- PUBLIC

-- openFn receives the world part that triggered it (nil for code-driven contexts) so an action can
-- read per-part attributes, e.g. which garage tab/item a pedestal points at.
function InteractionController.registerPanel(action: string, openFn: (BasePart?) -> ())
	panels[action] = openFn
end

-- Override the card's authored Title/Prompt for an action; nil title restores them.
function InteractionController.relabel(action: string, title: string?, prompt: string?)
	labels[action] = if title and prompt then { title = title, prompt = prompt } else nil
end

-- Set (prompt ~= nil) or clear (prompt == nil) a code-driven prompt with no world part.
function InteractionController.setContext(id: string, prompt: string?, action: string?)
	if prompt and action then
		contexts[id] = { prompt = prompt, action = action }
		return
	end
	contexts[id] = nil
	-- Disarmed HERE and not left to the 150ms refresh poll: a context is cleared as its zone ends, and
	-- that window is long enough to press its key once more — M opening the garage from the lobby, on
	-- the way out of training.
	if not activePart and not firstContext() then
		activeAction = nil
	end
end

-- For anything else that wants E: whether a prompt has claimed it this frame.
function InteractionController.armedKey(): Enum.KeyCode?
	if isSuppressed() or not activeAction then
		return nil
	end
	return keyFor(activePart, activeAction)
end

-- Panels call this when they close so prompts resume + E re-arms.
function InteractionController.notifyClosed()
	suppressed = false
end

-- Panels opened outside the E flow (e.g. hotbar buttons) call this to hide prompts while up.
function InteractionController.suppress()
	suppressed = true
	hideCard(true)
end

-- No manual suppression is raised here: every registered panel is either a MenuManager "panel" group
-- menu (suppressed by being open) or raises suppress() itself. Latching it here instead left prompts
-- dead after the first open, since a MenuManager close never calls notifyClosed.
function InteractionController.open(action: string, part: BasePart?)
	local openFn = panels[action]
	if not openFn then
		warn(`[InteractionController] no panel registered for action {action}`)
		return
	end
	hideCard(true)
	openFn(part)
end

function InteractionController:Init() end

function InteractionController:Start()
	local acc = 0
	RunService.RenderStepped:Connect(function(dt)
		track()
		acc += dt
		if acc < 0.15 then
			return
		end
		acc = 0
		refresh()
	end)

	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		-- gameProcessed is skipped for the pad, as everywhere else a controller has to reach past it:
		-- the flag rides every face button while anything is selectable, and a prompt has no text entry
		-- to protect. isSuppressed() below is the real gate.
		local pad = string.sub(input.UserInputType.Name, 1, 7) == "Gamepad"
		if (gameProcessed and not pad) or isSuppressed() or not activeAction then
			return
		end
		-- A press ON the card is the button's own business now that it lives in the player's gui; this is
		-- only the key half.
		if input.KeyCode == keyFor(activePart, activeAction)
			or (pad and input.KeyCode == padKeyFor(activePart, activeAction))
		then
			pressOpen(activeAction, activePart)
		end
	end)
end

return InteractionController
