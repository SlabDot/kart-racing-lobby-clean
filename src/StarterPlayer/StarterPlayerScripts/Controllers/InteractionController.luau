--@title: InteractionController
--[[@description: Lobby "press Q" proximity prompts. Raises the card each pad carries in the world
	(pad > PadHolder > JumpPadPrompt) for parts tagged "LobbyInteract" (attrs Title/Prompt/Action/Range)
	and opens the panel a controller registered via registerPanel(action, fn). The card is also a button,
	which is the whole interaction on touch — where it reads "TAP" and there is no key to arm.
	Code-driven contexts
	(setContext, e.g. training kart switch on M) arm the key silently — no on-screen hint. ]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local GuiService = game:GetService("GuiService")
local Workspace = game:GetService("Workspace")

local Templates = ReplicatedStorage:WaitForChild("Assets"):WaitForChild("Templates")

local Shared = script.Parent:WaitForChild("Shared")
local MenuManager = require(Shared:WaitForChild("MenuManager"))
local UIAnim = require(Shared:WaitForChild("UIAnim"))
local InputMode = require(Shared:WaitForChild("InputMode"))
local Keybinds = require(Shared:WaitForChild("Keybinds"))

local TAG = "LobbyInteract"
local PROMPT_NAME = "JumpPadPrompt" -- the authored billboard, one under each tagged pad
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

-- The pad half of a prompt key. Circle is the default: it is free in-kart (ability 3 moved to Cross)
-- and cannot collide with its menu-back duty, because isSuppressed() stands every prompt down while a
-- panel is open. A prompt is proximity-gated -- only ever one is armed -- so one shared button is
-- normally enough.
--
-- kart-switch is the exception, and deliberately: it opens the GARAGE, which is D-pad ← from the lobby
-- (GamepadNavController). Reaching the same screen with the same button in both places is worth more
-- than the tidiness of one prompt button, and the lobby shortcut stands down while you hold a kart, so
-- the two can never both answer a press.
local PAD_KEY = Enum.KeyCode.ButtonB
local ACTION_PAD_KEYS: { [string]: Enum.KeyCode } = {
	["kart-switch"] = Enum.KeyCode.DPadLeft,
}
local function padKeyFor(action: string?): Enum.KeyCode
	return (action and ACTION_PAD_KEYS[action]) or PAD_KEY
end

local InteractionController = {}

-- The training hint bar names the same two keys this arms, and a bar that disagrees with the pad you
-- are stood on is worse than no bar.
function InteractionController.promptKeys(action: string?): (Enum.KeyCode, Enum.KeyCode)
	return keyFor(action), padKeyFor(action)
end

local player = Players.LocalPlayer
local panels: { [string]: (BasePart?) -> () } = {}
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
local activePart: BasePart? = nil

-- Is a prompt armed right now? Anything else claiming Circle in the same zone has to stand down while
-- one is up, or a single press fires both (leaving training AND opening the pad you are stood on).
-- Declared HERE, below the two locals it reads: a function body above them would capture globals.
function InteractionController.hasPrompt(): boolean
	return activeAction ~= nil and not isSuppressed()
end

-- Each pad gets its OWN card, hung off the `PadHolder` part inside it: drag the holder, that's where the
-- card floats — the Studio view IS the game view. The card itself is cloned from
-- ReplicatedStorage.Assets.Templates.JumpPadPrompt (BillboardGui > Template > Background / JumpPad / View /
-- Point > Point), so a new pad needs a holder and nothing else. Code only writes the three strings,
-- switches one on and animates it: never Size, and Position only as the entry offset off `rest`.
type Prompt = {
	gui: BillboardGui,
	card: Frame,
	title: TextLabel,
	verb: TextLabel,
	key: TextLabel,
	rest: UDim2,
}

-- The card rises into its authored position from DROP pixels below as it pops in.
local DROP = 22

local prompts: { [BasePart]: Prompt } = {}
local active: Prompt? = nil
local exiting: Prompt? = nil -- still playing its pop-out; must not be switched off under it
local stopPulse: (() -> ())? = nil

-- Two paths can open the same card (its own button, and the screen-rect hit test below), and a touch
-- that satisfies both must still open one panel.
local lastPress = 0
local function pressOpen(action: string, part: BasePart?)
	if os.clock() - lastPress < 0.3 then
		return
	end
	lastPress = os.clock()
	InteractionController.open(action, part)
end

-- Client-side only: the card is decoration, so it is built where it is read rather than replicated from
-- the server. A pad with no `PadHolder` hangs its card off the pad itself.
local function spawnPrompt(pad: BasePart): BillboardGui?
	local template = Templates:FindFirstChild(PROMPT_NAME)
	if not (template and template:IsA("BillboardGui")) then
		warn(`[InteractionController] ReplicatedStorage.Assets.Templates.{PROMPT_NAME} missing — no interact prompts`)
		return nil
	end
	local gui = template:Clone()
	gui.Enabled = false
	gui.Parent = pad:FindFirstChild("PadHolder") or pad
	return gui
end

-- Re-resolved rather than cached forever: the lobby streams, and a pad that has been out and back carries
-- a NEW billboard.
local function resolve(pad: BasePart): Prompt?
	local cached = prompts[pad]
	if cached and cached.gui:IsDescendantOf(pad) then
		return cached
	end
	prompts[pad] = nil
	local gui = pad:FindFirstChild(PROMPT_NAME, true)
	if not (gui and gui:IsA("BillboardGui")) then
		gui = spawnPrompt(pad)
	end
	if not (gui and gui:IsA("BillboardGui")) then
		return nil
	end
	-- Three gates stand between a press and a billboard, and the art ships all three shut: the gui hands
	-- input to its buttons only while Active is on, and a world gui is hit through a RAYCAST at the part
	-- it hangs off -- the transparent PadHolder, which has CanQuery disabled. Miss either and the button
	-- below is present, visible and simply never fires. Same trap WorldPanelInput documents for the
	-- surface panels; re-applied per resolve because a streamed-back pad is a new part.
	gui.Active = true
	if gui.Parent and gui.Parent:IsA("BasePart") then
		(gui.Parent :: BasePart).CanQuery = true
	end
	local card = gui:FindFirstChild("Template")
	local title = card and card:FindFirstChild("JumpPad")
	local verb = card and card:FindFirstChild("View")
	local point = card and card:FindFirstChild("Point")
	local key = point and point:FindFirstChild("Point")
	if not (card and title and verb and key) then
		warn(`[InteractionController] {gui:GetFullName()} needs Template > JumpPad / View / Point.Point`)
		return nil
	end
	-- The press target: a transparent overlay over the authored card, above everything so a label can't
	-- eat it. Live on EVERY device rather than only on touch -- device detection is a moving target
	-- (Studio's emulator still reports a mouse, so it reads keyboard), and a card gating its own hit area
	-- on it spends that session untappable. A click does what Q does; only the badge differs.
	local hit = card:FindFirstChild("TapHit") :: TextButton
	if not hit then
		hit = Instance.new("TextButton")
		hit.Name = "TapHit"
		hit.Size = UDim2.fromScale(1, 1)
		hit.BackgroundTransparency = 1
		hit.Text = ""
		hit.ZIndex = 50
		hit.Parent = card
	end
	-- A re-resolve of a card that is still the same instance must not stack a second opener on it.
	if not hit:GetAttribute("Bound") then
		hit:SetAttribute("Bound", true)
		hit.Activated:Connect(function()
			if isSuppressed() or prompts[pad] ~= active then
				return
			end
			local action = pad:GetAttribute("Action")
			if type(action) == "string" then
				pressOpen(action, pad)
			end
		end)
	end
	local prompt: Prompt = {
		gui = gui,
		card = card :: Frame,
		title = title :: TextLabel,
		verb = verb :: TextLabel,
		key = key :: TextLabel,
		rest = (card :: Frame).Position,
	}
	gui.Enabled = false
	prompt.card.Visible = false
	prompts[pad] = prompt
	return prompt
end

-- `instant` skips the exit spring for a hide that must be gone THIS frame (a panel opening over it).
local function hideCard(instant: boolean?)
	local prompt = active
	if not prompt then
		return
	end
	if stopPulse then
		stopPulse()
		stopPulse = nil
	end
	active = nil
	if instant then
		prompt.card.Visible = false
		prompt.gui.Enabled = false
		return
	end
	exiting = prompt
	UIAnim.springTo(prompt.card, { Position = prompt.rest + UDim2.fromOffset(0, DROP) })
	UIAnim.popOut(prompt.card, function()
		if active ~= prompt then
			prompt.gui.Enabled = false
		end
		if exiting == prompt then
			exiting = nil
		end
	end)
end

local function showCard(pad: BasePart, prompt: string, action: string?)
	local shown = resolve(pad)
	if not shown then
		return
	end
	shown.title.Text = tostring(pad:GetAttribute("Title") or pad.Name)
	shown.verb.Text = prompt
	-- The card is a world BillboardGui with a plain text key, so a pad button is named by the shape the
	-- platform prints on it rather than by an engine glyph image ("ButtonB" would mean nothing).
	shown.key.Text = if InputMode.isTouch()
		then "TAP"
		else Keybinds.buttonLabel(if InputMode.isGamepad() then padKeyFor(action) else keyFor(action))
	if active == shown then
		return
	end
	hideCard(true)
	active = shown
	exiting = if exiting == shown then nil else exiting
	shown.gui.Enabled = true
	shown.card.Position = shown.rest + UDim2.fromOffset(0, DROP)
	UIAnim.popIn(shown.card)
	UIAnim.springTo(shown.card, { Position = shown.rest })
	stopPulse = UIAnim.pulse(shown.key.Parent :: GuiObject, 1.09, 1.3)
end

-- Every other pad's card stays off, and each tagged pad gets its card built the first time it is seen.
-- Cheap (a handful of pads) and self-healing after streaming.
local function sweep()
	for _, pad in CollectionService:GetTagged(TAG) do
		if pad:IsA("BasePart") then
			local prompt = resolve(pad)
			if prompt and prompt ~= active and prompt ~= exiting and prompt.gui.Enabled then
				prompt.gui.Enabled = false
			end
		end
	end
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

-- Did this press land on the card that is up? Asked here rather than left to the card's own button
-- because reaching that button depends on a chain of properties on the billboard AND on the part under
-- it, any one of which the art can ship shut -- and a shop you cannot open on a phone is not worth that
-- fragility. The caller has already dropped anything gameProcessed, so a press that the HUD took (the
-- lobby PLAY button overlaps this card) never gets here.
--
-- Input positions and gui rects do not always agree on whether the topbar inset is counted, so the
-- press is tried against the rect shifted both ways. Harmless: only one card is ever up, and the worst
-- an inset-sized slack does is make the target a little generous, which on a phone is a gift.
local function pressedCard(input: InputObject): boolean
	local prompt = active
	if not (prompt and prompt.card.Visible and prompt.gui.Enabled) then
		return false
	end
	local pad = activePart
	local camera = Workspace.CurrentCamera
	if pad and camera then
		local _, onScreen = camera:WorldToViewportPoint(pad.Position)
		if not onScreen then
			return false -- the card is behind us; its rect means nothing
		end
	end
	local topLeft, size = prompt.card.AbsolutePosition, prompt.card.AbsoluteSize
	if size.X <= 0 or size.Y <= 0 then
		return false
	end
	local inset = GuiService:GetGuiInset()
	local at = Vector2.new(input.Position.X, input.Position.Y)
	for _, point in { at, at + inset, at - inset } do
		if
			point.X >= topLeft.X
			and point.X <= topLeft.X + size.X
			and point.Y >= topLeft.Y
			and point.Y <= topLeft.Y + size.Y
		then
			return true
		end
	end
	return false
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

-- For anything else that wants Q: whether a prompt has claimed it this frame.
function InteractionController.armedKey(): Enum.KeyCode?
	if isSuppressed() or not activeAction then
		return nil
	end
	return keyFor(activeAction)
end

-- Panels call this when they close so prompts resume + Q re-arms.
function InteractionController.notifyClosed()
	suppressed = false
end

-- Panels opened outside the Q flow (e.g. hotbar buttons) call this to hide prompts while up.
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
		if input.KeyCode == keyFor(activeAction) or (pad and input.KeyCode == padKeyFor(activeAction)) then
			pressOpen(activeAction, activePart)
		elseif
			(input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1)
			and pressedCard(input)
		then
			pressOpen(activeAction, activePart)
		end
	end)
end

return InteractionController
