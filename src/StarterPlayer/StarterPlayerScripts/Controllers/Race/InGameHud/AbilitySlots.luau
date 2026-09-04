--@title: InGameHud.AbilitySlots
--[[@description:
	The bottom-centre "InGameAbilityShow" row: one card per equipped ability slot. Each card shows the
	ability's name, fires it on click/tap (AbilityActivateRequest, same path AbilityHUD's cards used),
	and dims under a cooldown veil until the slot is ready again. The keyboard cast path and the world
	VFX still live in AbilityClient / AbilityHUD; this is only the on-screen loadout + touch fire target.

	The same row is authored TWICE: once bottom-centre, and once inside the touch pad beside the drift
	button, for the Stick Only layout that frees the pedal slots. InGameHud picks (setLayout); the rest
	of this file only ever talks to the live one.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local AbilityConfigs = Import("Scripts/Abilities")
local DataController = Import("DataController")
local SlotConfig = Import("Scripts/Abilities/Util/AbilitySlotConfig")
local NoticeConfig = Import("Config/NoticeConfig")
local IconConfig = Import("Config/IconConfig")
local SlotState = Import("AbilitySlotState")
local AbilityIcon = Import("AbilityIcon")
local AbilityCard = Import("AbilityCard")
local InputMode = Import("InputMode")
local InputGather = Import("InputGather")
local Keybinds = Import("Keybinds")
local PadHint = Import("PadHint")
local UIAnim = Import("UIAnim")
local UiSound = Import("UiSound")
local Notice = Import("Notice")
local MatchScene = Import("Scripts/MatchScene")
local Log = Import("Scripts/Log")
local MatchLayer = Import("Scripts/MatchLayer")
local Pointer = Import("Pointer")
local VfxKit = Import("Scripts/Abilities/Util/VfxKit")
local PressFx = require(script.Parent:WaitForChild("PressFx"))
local AbilityPredict = Import("AbilityPredict")
local StockAccess = Import("StockAccess")
local GridSelector = Import("GridSelector")
local StockShopConfig = Import("Config/StockShopConfig")
local CastGate = Import("Scripts/Abilities/Util/CastGate")

local AbilitySlots = {}

local player = Players.LocalPlayer

local READY_COLOR = Color3.fromRGB(120, 255, 190)
local DENY_COLOR = Color3.fromRGB(255, 90, 90)

-- Floor for the race HUD's own container, one step above VfxKit's victim overlays. Read that constant
-- rather than repeating 12 here: the two numbers only mean anything relative to each other.
local HUD_MIN_ORDER = VfxKit.VICTIM_OVERLAY_ORDER + 1

-- The press answering itself. An ability's own audio (where it has any) belongs to its Apply and lands
-- later, from the world — a keyboard cast was otherwise silent until the VFX caught up. Both resolve by
-- name and fall back to the same id the manifest holds, so the bar is audible even before Fill Sounds
-- has run. Under ~1s each — a cue longer than the press is still playing when the next one fires.
local CAST_CUE, CAST_FALLBACK = "Ability Cast", "rbxassetid://93559396055838"
local DENY_CUE, DENY_FALLBACK = "Ability Denied", "rbxassetid://79421786645116"

-- Card kick: critically damped ({1, n}), so it returns dead instead of wobbling past its resting size.
-- UIAnim's default POP is loose on purpose and reads as cartoonish on a card this small — the cast wants
-- a hit, not a bounce. The amplitudes stay honest: the bounce was the problem, not the travel.
local CARD_SPRING = { 1, 9 }

-- Key badge motion, all multipliers of the authored UIScale on the Keybind frame.
local KEY_PRESS = 0.82 -- struck: the badge goes down...
local KEY_POP = 1.28 -- ...as its letter comes up
local KEY_REST = 0.92 -- sat back while the ability recharges
local KEY_DIM = 0.55 -- and faded this far toward invisible

-- Out slower than in: the sheet landing is the refusal, its lift is the card coming back.
local VEIL_FADE_IN, VEIL_FADE_OUT = 0.08, 0.2

-- The icon greys out under the sheet and comes back to full colour with the ability. ImageColor3
-- MULTIPLIES, so this drains the artwork rather than replacing it — the shape still reads.
local ICON_READY = Color3.fromRGB(255, 255, 255)
local ICON_COOLING = Color3.fromRGB(154, 155, 155)

-- The card's fill, rim and name are authored WHITE and coloured by their rarity UIGradient, which
-- multiplies — so draining these drains the whole card without touching the gradient AbilityCard.dress
-- owns. A half-transparent veil alone left a bright Mythic card still reading as usable at a glance,
-- which is exactly the mistake a tutorial hold has to be impossible to make.
local CARD_READY = Color3.fromRGB(255, 255, 255)
local CARD_COOLING = Color3.fromRGB(112, 114, 120)

type Slot = {
	frame: Frame,
	body: Frame, -- the card's Main art: everything scaled/punched goes here, so the row never reflows
	outer: GuiObject?, -- the rim, a SIBLING of Main — punched alongside it or the card moves in halves
	label: TextLabel,
	icon: ImageLabel?,
	glow: GuiObject?,
	glowPulse: (() -> ())?,
	shine: (() -> ())?, -- restarted on every repaint: a new tier rotates the rim the shine slides along
	keybind: Frame?, -- authored per-card key hint (PC/console only; abilities aren't keybound on touch)
	keybindText: TextLabel?,
	veil: Frame?,
	veilText: TextLabel?,
	-- THE LOAN CLOCK. A card holding an ability the stock shelf is only LENDING wears the picker's own
	-- badge, counting down to the reset that takes it back. `loanUntil` is a server-clock stamp; nil means
	-- the ability is owned outright and the card says nothing.
	loanBadge: GuiObject?,
	loanClock: TextLabel?,
	loanUntil: number?,
	expired: boolean, -- the loan ran out MID-RACE: the card keeps its slot and stops firing
	-- This card HAS held a loan since the last time its ability changed. Kept because the shelf
	-- stops answering for an ability it no longer carries, which is indistinguishable from
	-- "never was a loan" -- see renderSlot.
	wasLoan: boolean,
	abilityId: string?,
	cooling: boolean,
	cdEndsAt: number,
	held: boolean, -- a tutorial lock rather than a recharge: veiled, but with no countdown to show
	-- os.clock stamp: the ability is still RUNNING, so its recharge hasn't started. The card shows the
	-- number it will count from, standing still, until this passes.
	frozenUntil: number,
}

-- TWO authored racks, one live. `bar` is the bottom-centre row; `pad` is the cards drawn INTO the touch
-- pad beside the drift button, which only fit once the pedals are gone (Stick Only). Everything below
-- reads `slots`, so the paint / cast / cooldown paths never learn there is more than one — see setLayout.
local barSlots: { Slot } = {}
local padSlots: { Slot } = {}
local slots: { Slot } = barSlots
local padLayout = false
local activeCount = 0
-- Set by mount() from the HUD ctx so the keybind hints honour the same touch detection (+ MobileHudForce).
local isTouchFn: (() -> boolean)? = nil

-- MIRROR MODE — while spectating, the row shows the WATCHED racer's rack instead of ours. Their
-- loadout and cooldowns arrive as kart attributes (AbilityService stamps them; a spectator gets none of
-- the per-driver remotes), and the cards go inert: nothing here can be cast.
local SLOT_ATTR = { "Ability1", "Ability2", "Ability3" }
local SLOT_CD_ATTR = { "Cd1Until", "Cd2Until", "Cd3Until" }
-- Set only by a tutorial hold: this slot is LOCKED, not recharging, so the veil shows no countdown.
local SLOT_HOLD_ATTR = { "Cd1Held", "Cd2Held", "Cd3Held" }
-- Set while an ability is in use (a balloon float): the countdown parks until this passes.
local SLOT_FROZEN_ATTR = { "Cd1Frozen", "Cd2Frozen", "Cd3Frozen" }
-- Held as a userId, not a Model: streaming can swap the kart model out from under us mid-race, and a
-- captured reference would leave the row stuck empty until the spectator cycled away and back.
local mirrorUserId: number? = nil

local function mirrorAttr(list: { string }, i: number): any
	local uid = mirrorUserId
	local kart = if uid then MatchScene.findByOwner(uid) else nil
	local name = list[i]
	return if kart and name then kart:GetAttribute(name) else nil
end

-- Active input family for the key badge. Touch never shows one (you tap the card), so the touch mode
-- falls through to keyboard and paintKeybind hides the badge instead.
local function keyDevice(): string
	return if InputMode.isGamepad() then "gamepad" else "keyboard"
end

-- The card's key hint: shown only on PC/console for an equipped, active slot (touch fires by tapping the
-- card, so a key badge there is meaningless). The bind is per SLOT (ability1/2/3), not per ability.
-- The pad glyph overlay on a chip, created on demand. A gamepad bind is drawn as the engine's own
-- button artwork rather than Keybinds.label's text, which is Xbox-lettered — "X" on a DualSense names
-- Cross while the bind is Square, so the letter is worse than no hint at all.
local GLYPH_NAME = "_PadGlyph"

local function padGlyph(chip: GuiObject): ImageLabel
	local existing = chip:FindFirstChild(GLYPH_NAME)
	if existing and existing:IsA("ImageLabel") then
		return existing
	end
	local img = Instance.new("ImageLabel")
	img.Name = GLYPH_NAME
	img.BackgroundTransparency = 1
	img.AnchorPoint = Vector2.new(0.5, 0.5)
	img.Position = UDim2.fromScale(0.5, 0.5)
	img.Size = UDim2.fromScale(1, 1)
	img.SizeConstraint = Enum.SizeConstraint.RelativeYY
	img.ZIndex = chip.ZIndex + 5
	img.Visible = false
	img.Parent = chip
	return img
end

local function paintKeybind(i: number)
	local slot = slots[i]
	if not (slot and slot.keybind) then
		return
	end
	local touch = if isTouchFn then isTouchFn() else false
	-- No badge while mirroring: the key would be a lie, the ability isn't ours to cast.
	local shown = (not touch) and mirrorUserId == nil and slot.abilityId ~= nil and i <= activeCount
	slot.keybind.Visible = shown
	if not (shown and slot.keybindText) then
		return
	end
	local device = keyDevice()
	local image = ""
	if device == "gamepad" then
		local first = Keybinds.get("ability" .. i, "gamepad")[1]
		image = if first then PadHint.glyphFor(first :: any) else ""
	end
	local glyph = padGlyph(slot.keybind)
	glyph.Image = image
	glyph.Visible = image ~= ""
	-- The authored label stays the fallback: a pad button with no artwork (and every keyboard bind)
	-- still reads as text rather than as an empty chip.
	slot.keybindText.Text = if image ~= "" then "" else Keybinds.label("ability" .. i, device)
end

local function paintAllKeybinds()
	for i in slots do
		paintKeybind(i)
	end
end

local function findRemote(name: string): RemoteEvent?
	local events = ReplicatedStorage:FindFirstChild("Events")
	local r = events and events:FindFirstChild(name)
	return if r and r:IsA("RemoteEvent") then r else nil
end

-- Bind a remote now, or as soon as it replicates (AbilityService creates these after client boot).
local function bindRemote(name: string, fn: (...any) -> ())
	local r = findRemote(name)
	if r then
		r.OnClientEvent:Connect(fn)
		return
	end
	local events = ReplicatedStorage:FindFirstChild("Events")
	if not events then return end
	local conn: RBXScriptConnection
	conn = events.ChildAdded:Connect(function(child)
		if child:IsA("RemoteEvent") and child.Name == name then
			conn:Disconnect()
			child.OnClientEvent:Connect(fn)
		end
	end)
end

local function equippedFor(i: number): string?
	if mirrorUserId then
		local id = mirrorAttr(SLOT_ATTR, i)
		return if type(id) == "string" and #id > 0 then id else nil
	end
	local loadout: any = nil
	pcall(function() loadout = DataController:Get("EquippedAbilities") end)
	-- Once the array exists it is the whole truth. Falling back to the legacy EquippedAbility on an
	-- empty SLOT (not just a missing array) put the pre-swap ability back on card 1, which then cast
	-- an id the server refused as not-equipped.
	if type(loadout) == "table" then
		local id = loadout[i]
		return if type(id) == "string" and #id > 0 then id else nil
	end
	if i == 1 then
		local id: any = nil
		pcall(function() id = DataController:Get("EquippedAbility") end)
		return if type(id) == "string" and #id > 0 then id else nil
	end
	return nil
end

-- Kick the card. Its art is three SIBLING layers — the name, the Outer rim, and the Main fill that holds
-- the icon — under a frame the AbilityBar's UIListLayout measures. Punching only Main twitched the fill
-- while the rim and the name held still, which is what made a cast look like nothing happened; punching
-- each of them moves the card as one piece and still leaves the frame alone, so the row never reflows.
-- The icon rides Main deliberately: it is anchored (0,0), so its own UIScale would swell it out of its
-- top-left corner instead of about the card's centre.
local function punchCard(slot: Slot, mult: number)
	UIAnim.punch(slot.body, mult, CARD_SPRING)
	if slot.outer then
		UIAnim.punch(slot.outer, mult, CARD_SPRING)
	end
	UIAnim.punch(slot.label, mult, CARD_SPRING)
end

-- THE TUTORIAL POINTER. WHEN to show it is owned here, because this is the only module that knows
-- whether a card is castable right now — a breathing card on a slot the server is refusing is worse
-- than no pointer at all. WHAT it looks like belongs to Shared/Pointer, which the picker uses too, so
-- the same instruction cannot read as two different UIs depending on where you meet it.
--
-- Never the glow: setGlow already pulses that, and pulse drives UIScale directly, so a second one on
-- the same node fights it.
local highlightSlot: number? = nil
-- One handle for the pulse AND the click icon; Pointer.attention owns both.
local attentionStop: (() -> ())? = nil

-- THE ARROW lives in Shared/Pointer: it is the same arrow the ability picker uses, and the tracking
-- and motion it needs are identical in both places. What stays HERE is the only part that is this
-- module's business -- deciding whether a card is worth pointing at at all.
local function applyHighlight()
	if attentionStop then
		attentionStop()
		attentionStop = nil
	end
	-- Never point at a card that isn't ours to press: while mirroring, the row is a spectator readout.
	local slot = if highlightSlot and not mirrorUserId then slots[highlightSlot] else nil
	if not (slot and slot.abilityId and not slot.cooling and slot.frame.Visible) then
		return
	end
	-- The icon tracks the card FRAME, but the pulse rides its sibling ART layers: a UIListLayout
	-- measures the frame, so scaling that reflows the whole row.
	local nodes: { GuiObject } = { slot.body, slot.label }
	if slot.outer then
		table.insert(nodes, slot.outer)
	end
	attentionStop = Pointer.attention(slot.frame, { pulse = nodes })
end

-- nil clears. Suspends itself while that slot is cooling and resumes when it comes back, so a lesson
-- that outlives a cast still points at the right card.
function AbilitySlots.highlight(slot: number?)
	highlightSlot = slot
	applyHighlight()
end

local function castCue(accepted: boolean)
	if accepted then
		UiSound.playWithFallback(CAST_CUE, CAST_FALLBACK, 0.5, 1.1)
	else
		UiSound.playWithFallback(DENY_CUE, DENY_FALLBACK, 0.3, 0.85)
	end
end

-- The server's cast gate (AbilityService.tryActivate), asked locally: lobby free-roam, the parked
-- start grid and the post-race lock all refuse every press, so the cards must not glow as ready
-- there — a glowing card on a phone is an invitation to tap it and be told "wait".
local function castingBlocked(): boolean
	return CastGate.blocked(player, MatchScene.findByOwner(player.UserId)) ~= nil
end

-- Takes its own rack rather than reading the live one: the card that was pressed knows which rack it
-- belongs to, and a press can only reach a visible card anyway.
local function fireSlot(rack: { Slot }, i: number)
	local slot = rack[i]
	if not slot or mirrorUserId then return end -- someone else's rack: the card is a readout, not a button
	if InputGather.uiLocked then return end -- a loadout picker is up; nothing is chosen to cast yet
	local id = equippedFor(i)
	if not id or not AbilityConfigs.get(id) then return end
	-- The card is veiled (lobby / start grid / post-race): answer the press here with the same
	-- squash a server refusal wears, instead of a round trip that ends in the identical verdict.
	if castingBlocked() then
		AbilitySlots.deny(id, nil)
		return
	end
	-- The loan ran out with this ability still in the rack. Refused HERE as well as on the server: a
	-- cast is client-predicted, so without this the player gets the VFX and the sound for something the
	-- server has already thrown away.
	if slot.expired then
		AbilitySlots.deny(id, nil)
		Notice.fail(NoticeConfig.fill(NoticeConfig.Say.StockExpired, { ability = AbilityIcon.name(id) or id }),
			{ icon = IconConfig.ABILITY })
		return
	end
	if os.clock() < slot.cdEndsAt then
		AbilitySlots.deny(id, slot.cdEndsAt - os.clock())
		return
	end
	-- The card's own cooldown is re-read off the kart attribute every frame, so for the length of a
	-- round trip it still reads ready. The predicted cast books its own -- ask that too, or a mashed
	-- card re-runs the driver-side Apply once per frame until the server answers.
	local predictedLeft = AbilityPredict.readyIn(id)
	if predictedLeft > 0 then
		AbilitySlots.deny(id, predictedLeft)
		return
	end
	local req = findRemote("AbilityActivateRequest")
	if not req then return end
	-- The same snapshot a keyed press takes: the HUD has no kart state of its own, so the capture
	-- reads the one the driving loop bound. A tap that sent only an aim instant cast every ability's
	-- neutral variant -- no drift nitro, no airborne stomp -- on the surface most players use.
	local act = AbilityPredict.captureAct()
	local cfg = AbilityConfigs.get(id)
	-- Marked predicted only if the self half actually played: a predicted cast's server echo is dropped,
	-- so recording one that never ran would lose the cast on both sides.
	local played = AbilityPredict.eligible(cfg) and AbilityPredict.playSelf(id, act, nil)
	req:FireServer(id, act, AbilityPredict.begin(id, played == true))
end

-- The authored glow behind a card is the "ready" tell. It fades in and breathes while the slot can
-- fire, and fades out (pulse stopped) while cooling or empty — where the old code hard-toggled
-- Visible. Faded as a tree so a glow authored as an image inside a wrapper doesn't half-fade.
local function setGlow(slot: Slot, ready: boolean)
	local glow = slot.glow
	if not glow then
		return
	end
	local live = ready and slot.abilityId ~= nil
	glow.Visible = slot.abilityId ~= nil
	UIAnim.fadeTree(glow, if live then 0 else 1)
	if live then
		if not slot.glowPulse then
			slot.glowPulse = UIAnim.pulse(glow, 1.08, 1.6)
		end
	elseif slot.glowPulse then
		slot.glowPulse()
		slot.glowPulse = nil
	end
end

-- The key badge carries its ability's state on its own art rather than riding the card's: it sits
-- back, dimmed, for as long as the ability is recharging, and pops when the key means something
-- again. The veil on the card says HOW LONG; this says "not this key, not yet".
local function setKeybindLive(slot: Slot, live: boolean)
	local keybind = slot.keybind
	if not keybind then
		return
	end
	UIAnim.fadeTree(keybind, if live then 0 else KEY_DIM, 0.18)
	if live then
		UIAnim.punch(keybind, 1.12)
	else
		UIAnim.scaleTo(keybind, KEY_REST)
	end
end

-- A cast presses the badge IN while its letter pops OUT — the two travelling opposite ways is what
-- reads as a key being struck, where scaling both together just reads as the badge resizing. A
-- refusal squashes them the same way instead, so the two verdicts never look alike.
local function pressKeybind(slot: Slot, accepted: boolean)
	local keybind = slot.keybind
	if not keybind then
		return
	end
	UIAnim.punch(keybind, if accepted then KEY_PRESS else 0.9)
	if slot.keybindText then
		UIAnim.punch(slot.keybindText, if accepted then KEY_POP else 0.88)
	end
end

-- The cue and the squash answer every refused press; the toast only names the reason once in a while.
-- Mashing a key while a 20s ability recharges is ordinary play, and a card per press would paper the
-- screen with news the player already has.
local COOLDOWN_TOAST_GAP = 5
local lastCooldownToast = -math.huge

local function isHeldAbility(abilityId: string?): boolean
	for _, slot in slots do
		if slot.abilityId == abilityId and slot.held then
			return true
		end
	end
	return false
end

local function cooldownToast(abilityId: string?, remain: number?)
	-- A TUTORIAL HOLD SAYS NOTHING, and it is tested before the throttle so a silent refusal does not
	-- spend the window a real cooldown line needs. Cd*Held is only ever set by a lesson, so this is the
	-- first race and nowhere else — and there the coach is already on screen naming the ability this
	-- beat is for, so a card is a second voice for a press the squash, the red flash and the deny cue
	-- have all answered. It must not fall through to the line below either: a lesson lock is not a
	-- cooldown, and the seconds the server would report are the current top-up rather than a wait the
	-- player can plan around.
	if isHeldAbility(abilityId) then
		return
	end
	local now = os.clock()
	if now - lastCooldownToast < COOLDOWN_TOAST_GAP then
		return
	end
	lastCooldownToast = now
	local name = AbilityIcon.name(abilityId) or "That ability"
	Notice.fail((if remain and remain > 0
		then NoticeConfig.fill(NoticeConfig.Say.AbilityReady, { name = name, time = string.format("%.1f", remain) })
		else NoticeConfig.fill(NoticeConfig.Say.AbilityNotReady, { name = name })), { icon = IconConfig.HOURGLASS })
end

-- A press the local gate dropped before the server ever heard it: no AbilityActivateResult is coming to
-- answer it, so the refusal has to be staged here — the same squash + cue a server refusal wears, so the
-- two verdicts look alike. Public because it is also the KEYBOARD path's only surface: AbilityClient
-- owns that press and can't move a card.
-- The cast landed on this card: clear any tutorial pointer it was carrying and play the accept. Called
-- at the PRESS for a predicted cast and at the reply otherwise, so the two look identical.
--
-- The lesson was "press THIS one", and they did: drop the pointer on the local verdict rather than
-- waiting for the server's next cue. That cue is a poll behind (TutorialService samples at 0.5s, plus
-- the round trip), which is the second or two of card still breathing after a cast that made the
-- pointer and the cooldown look like they disagreed.
function AbilitySlots.confirm(abilityId: string)
	local lit = if highlightSlot then slots[highlightSlot] else nil
	if lit and lit.abilityId == abilityId then
		highlightSlot = nil
		applyHighlight()
	end
	local owned = false
	for _, slot in slots do
		if slot.abilityId == abilityId then
			owned = true
			pressKeybind(slot, true)
			punchCard(slot, 1.18)
		end
	end
	if owned then
		castCue(true)
	end
end

-- The server's verdict was no, on a card that never squashed locally.
local function denyCard(abilityId: string)
	local owned = false
	for _, slot in slots do
		if slot.abilityId == abilityId then
			owned = true
			pressKeybind(slot, false)
			punchCard(slot, 0.94)
			UIAnim.flash(slot.frame, DENY_COLOR)
		end
	end
	if owned then
		castCue(false)
	end
end

function AbilitySlots.deny(abilityId: string?, remain: number?)
	castCue(false)
	for _, slot in slots do
		if slot.abilityId ~= nil and (abilityId == nil or slot.abilityId == abilityId) then
			pressKeybind(slot, false)
			punchCard(slot, 0.94)
			UIAnim.flash(slot.frame, DENY_COLOR)
		end
	end
	cooldownToast(abilityId, remain)
end

local function paintCooling(slot: Slot, on: boolean)
	if slot.icon then
		slot.icon.ImageColor3 = if on then ICON_COOLING else ICON_READY
	end
	local tint = if on then CARD_COOLING else CARD_READY
	slot.body.BackgroundColor3 = tint
	local rim = slot.body:FindFirstChildOfClass("UIStroke")
	if rim then
		rim.Color = tint
	end
	slot.label.TextColor3 = tint
end

-- The sheet is the card's own art, so it arrives and leaves by fading rather than blinking on.
local function setVeil(slot: Slot, on: boolean)
	paintCooling(slot, on)
	local veil = slot.veil
	if not veil then
		return
	end
	if on then
		veil.Visible = true
		UIAnim.fadeTree(veil, 0, VEIL_FADE_IN)
	else
		UIAnim.fadeTree(veil, 1, VEIL_FADE_OUT, function()
			veil.Visible = false
		end)
	end
end

local function onCoolStart(slot: Slot)
	setVeil(slot, true)
	setGlow(slot, false)
	setKeybindLive(slot, false)
	applyHighlight()
end

local function onCoolEnd(slot: Slot)
	setVeil(slot, false)
	setGlow(slot, true)
	setKeybindLive(slot, true)
	if slot.abilityId then
		punchCard(slot, 1.14)
		UIAnim.flash(slot.frame, READY_COLOR)
	end
	applyHighlight()
end

-- Swap a card to its ability's tier. The authored bar ships one tier's art on every slot, so a Mythic
-- and a starter looked identical mid-race. Tier art + its shine go on through the shared AbilityCard
-- painter, so this card and the picker's cannot drift apart; tier comes from AbilityIcon (equipped
-- skin first, then the ability's own), the same source the garage cards use, and an empty slot falls
-- back to Common. Only colour + rotation move: transparency belongs to the cooldown + ready animations
-- above, and writing it here would fight them.
-- Restarted per repaint. NOT staggered per slot: the tier scroll runs on one shared clock, so two
-- slots holding the same tier read as that tier rather than as two colours.
-- mm:ss, the same shape the picker's tiles count down in -- one clock, spelled one way, wherever a
-- loaned ability shows up.
local function loanText(seconds: number): string
	local left = math.max(0, math.floor(seconds))
	return string.format("%02d:%02d", left // 60, left % 60)
end

-- The badge is the PICKER's authored art, cloned in rather than re-drawn here: a loan has to look the
-- same on the card you picked and the card you race with, and there is only one copy of that art in
-- the game (GridSelector clears the authored samples out of its grid at bind). Attached on first need
-- and then reused -- most cards never hold a loan at all.
--
-- It is the one thing here that gets POSITIONED in code, because this card has no authored slot for
-- it. TOP RIGHT: the authored badge hangs off the top LEFT of a picker tile, which on this card is
-- where the keybind hint lives -- so the anchor is mirrored and the same overhang kept on the far
-- side. Parented to the card, not to Main: it sits above the cooldown veil (so the clock stays
-- readable on a recharging card) and holds still while a cast punches the art underneath it.
local LOAN_POS = UDim2.fromScale(1.143, -0.135)
local LOAN_ANCHOR = Vector2.new(1, 0)
local LOAN_Z = 60 -- over Cooldown (50), under the Keybind hint (115)

local function paintLoan(slot: Slot)
	local on = slot.loanUntil ~= nil
	if on and not slot.loanBadge then
		local badge = GridSelector.loanBadge()
		if badge then
			badge.Name = "LoanBadge"
			badge.AnchorPoint = LOAN_ANCHOR
			badge.Position = LOAN_POS
			badge.ZIndex = LOAN_Z
			for _, d in badge:GetDescendants() do
				if d:IsA("GuiObject") then
					d.ZIndex = LOAN_Z + 1
				end
			end
			badge.Parent = slot.frame
			slot.loanBadge = badge
			local clock = badge:FindFirstChild("Completed", true)
			slot.loanClock = if clock and clock:IsA("TextLabel") then clock else nil
		end
	end
	if slot.loanBadge then
		slot.loanBadge.Visible = on
	end
	if on and slot.loanClock then
		slot.loanClock.Text = loanText((slot.loanUntil :: number) - StockAccess.now())
	end
end

-- IN A RACE, where a loan cannot be taken back. The shelf may turn over mid-match, but what a
-- player started the race with is theirs until it ends (StockShopService freezes it), so nothing
-- here may grey a card for an expiry the server is still honouring.
local function racing(): boolean
	return MatchLayer.isMatch(player:GetAttribute("MatchId"))
end

-- Bought outright, so no shelf has any say over it.
local function ownsOutright(id: string?): boolean
	local owned = DataController:Get("OwnedAbilities")
	return id ~= nil and type(owned) == "table" and table.find(owned, id) ~= nil
end

-- Lent, and not already bought, and lent INTO THIS RACE. A shelved ability the player owns outright is
-- theirs for good, so a countdown on it would say the opposite -- and the shelf does not lend into
-- ranked or the tutorial at all (StockShopConfig.lendsIn, the same rule the server enforces), so a
-- clock there would promise something no cast is going to honour.
--
-- Never while MIRRORING: the row is showing the watched racer's rack, and their loans are not ours to
-- read. A clock off our own shelf on their card would be a made-up number.
local function loanStampFor(id: string?): number?
	if not id or mirrorUserId or not StockAccess.has(id) then
		return nil
	end
	local owned = DataController:Get("OwnedAbilities")
	if type(owned) == "table" and table.find(owned, id) then
		return nil
	end
	local scene = MatchScene.scene(player:GetAttribute("MatchId"))
	local mode = scene and scene:GetAttribute("Mode")
	if not StockShopConfig.lendsIn(
		if typeof(mode) == "string" then mode else nil,
		player:GetAttribute("InTutorial") == true) then
		return nil
	end
	return StockAccess.resetsAt()
end

local function paintRarity(slot: Slot)
	if slot.shine then
		slot.shine()
	end
	slot.shine = AbilityCard.dress(slot.frame, AbilityIcon.rarity(slot.abilityId))
end

local function renderSlot(i: number)
	local slot = slots[i]
	local id = equippedFor(i)
	local changed = slot.abilityId ~= id
	slot.abilityId = id
	slot.label.Text = AbilityIcon.name(id) or "—"
	paintCooling(slot, slot.cooling) -- a repaint mustn't relight a cooling card
	if slot.icon then
		slot.icon.BackgroundTransparency = 1
		local image = AbilityIcon.image(id)
		if type(image) == "string" and #image > 0 then
			slot.icon.Image = image
			slot.icon.ImageTransparency = 0
		else
			-- No image asset (some abilities are emoji-only): hide the placeholder rather than show it.
			slot.icon.Image = ""
			slot.icon.ImageTransparency = 1
		end
	end
	local stamp = loanStampFor(id)
	-- Re-armed on every repaint: a card that changes ability is a fresh question, and the expiry the
	-- old one may have hit says nothing about the new one.
	--
	-- AND THE STAMP GOING AWAY IS ITSELF AN EXPIRY. A reset does not just move the clock to zero --
	-- it takes the ability off the shelf, and loanStampFor then answers nil, which reads exactly
	-- like an ability the player owns. The card lost its badge, its clock and `expired` in one
	-- repaint and went back to firing: predicted VFX on every press, no cooldown, and a server
	-- refusal each time, which is the "unlimited use" it looked like. `wasLoan` is the memory that
	-- closes it -- cleared only by the card changing ability, by the player buying it, or by
	-- mirroring someone else's rack, which are the three ways nil honestly means "not a loan".
	if changed or mirrorUserId ~= nil or ownsOutright(id) then
		slot.wasLoan = false
	end
	slot.wasLoan = slot.wasLoan or stamp ~= nil
	slot.loanUntil = stamp
	slot.expired = not racing()
		and (if stamp ~= nil then StockAccess.secondsLeft() <= 0 else slot.wasLoan)
	paintLoan(slot)
	paintRarity(slot)
	setGlow(slot, not slot.cooling)
	-- Swapping the equipped ability mid-session (loadout change, slot unlock) pops the new card in so the
	-- change is visible on a HUD the player isn't looking directly at.
	if changed and id then
		punchCard(slot, 1.14)
	end
	paintKeybind(i)
end

local function renderAll()
	for i in slots do
		renderSlot(i)
	end
end

-- How many cards the row presents: our unlocked slot count normally, and while mirroring the last slot
-- the watched racer actually carries — their rack is theirs, not a function of what we've unlocked.
local function visibleCount(): number
	if not mirrorUserId then
		return activeCount
	end
	local last = 0
	for i in slots do
		if equippedFor(i) then
			last = i
		end
	end
	return last
end

local function applyActive()
	local revealed: { GuiObject } = {}
	local count = visibleCount()
	for i, slot in slots do
		local show = i <= count
		if show and not slot.frame.Visible then
			table.insert(revealed, slot.body)
		end
		slot.frame.Visible = show
	end
	-- Unlocking a slot mid-match deals the new card in rather than snapping it into the row.
	if #revealed > 0 then
		UIAnim.staggerIn(revealed, 0.06)
	end
	applyHighlight() -- a card that just appeared (or went) changes whether the pointer can be drawn
end

-- Called by the HUD coordinator when the bar itself flies in at the start of a race: deal the equipped
-- cards one after another as it travels, so the loadout you just picked arrives card by card instead of
-- as a finished row. Each card is dealt as a GROUP — the three sibling art layers scale together on one
-- beat (punchCard's reasoning: scaling only Main twitches the fill while the rim and name hold still),
-- while the TILT rides the card frame, which carries all three at once. Rotation can't reflow the row
-- the way a scale on the frame would: it doesn't change AbsoluteSize.
local DEAL_GAP = 0.16 -- paced to the bar's own (slow) glide, so the cards land one at a time
local DEAL_SCALE = 0.6 -- dealt from small, not nudged from nearly-full
local DEAL_TILT = 10 -- degrees, alternating down the row, so it reads as dealt rather than stamped
local DEAL_SPRING = { 0.5, 2.6 } -- matches the bar's own settle; loose enough to land with a bounce

-- Put the row back to a clean loadout before it is dealt in. The bar is hidden between races, not
-- rebuilt, so a race left mid-cooldown would otherwise deal its cards in still veiled and counting.
function AbilitySlots.reset()
	for _, slot in slots do
		slot.cdEndsAt, slot.cooling, slot.held, slot.frozenUntil = 0, false, false, 0
		if slot.veil then
			slot.veil.Visible = false
			UIAnim.clearFade(slot.veil) -- park the authored sheet back at its own transparency
		end
		setKeybindLive(slot, true)
	end
	highlightSlot = nil -- a lesson never survives the race it was taught in
	applyHighlight()
	renderAll() -- glow, icon, name and tier all follow the equipped loadout from here
end

-- Point the row at another racer (entering spectate) or back at our own loadout (nil). The cards keep
-- their art and cooldown behaviour; only where the data comes from changes.
function AbilitySlots.setMirror(userId: number?)
	if mirrorUserId == userId then
		return
	end
	mirrorUserId = userId
	for _, slot in slots do
		slot.cdEndsAt, slot.held, slot.frozenUntil = 0, false, 0
	end
	applyActive()
	renderAll()
	paintAllKeybinds()
end

-- The watched rack, re-read each frame while mirroring: attributes are a spectator's only channel, and
-- a cast lands there as a silent write with no event to bind instead.
local function pollMirror()
	local kart = if mirrorUserId then MatchScene.findByOwner(mirrorUserId) else nil
	local now = workspace:GetServerTimeNow()
	local changed = false
	for i, slot in slots do
		local id = kart and kart:GetAttribute(SLOT_ATTR[i])
		if (if type(id) == "string" and #id > 0 then id else nil) ~= slot.abilityId then
			changed = true
		end
		local endsAt = kart and kart:GetAttribute(SLOT_CD_ATTR[i])
		local remain = if type(endsAt) == "number" then endsAt - now else 0
		slot.cdEndsAt = if remain > 0 then os.clock() + remain else 0
		slot.held = remain > 0 and kart ~= nil and kart:GetAttribute(SLOT_HOLD_ATTR[i]) == true
		local freezeAt = kart and kart:GetAttribute(SLOT_FROZEN_ATTR[i])
		local freeze = if type(freezeAt) == "number" then freezeAt - now else 0
		slot.frozenUntil = if freeze > 0 then os.clock() + freeze else 0
	end
	if changed then
		applyActive()
		renderAll()
	end
end

function AbilitySlots.dealIn()
	local groups = {}
	for i, slot in slots do
		if i > activeCount or not slot.frame.Visible then
			continue
		end
		local pieces = { slot.body, slot.label }
		if slot.outer then
			table.insert(pieces, slot.outer)
		end
		table.insert(groups, { nodes = pieces, spin = slot.frame })
	end
	if #groups > 0 then
		UIAnim.staggerIn(groups, DEAL_GAP, { scale = DEAL_SCALE, tilt = DEAL_TILT, preset = DEAL_SPRING })
	end
end

-- ONE WRITER. The kart attributes are the whole truth for what a slot is doing, read fresh every
-- frame — the same channel, and now the same code path, that a spectator's row already used.
--
-- There used to be three writers: AbilityActivateResult, AbilityCooldownSet, and this. Each was
-- "authoritative" over some cases and deferential in others, arbitrated by a rule about which value
-- was larger and how recently a remote had spoken. That is what the flicker WAS. A remote is a
-- one-shot with its own latency, so the two channels routinely disagreed for a moment, and the
-- arbitration decided the disagreement differently depending on which arrived first — a card would
-- count down, jump to blank when the mirror won, then show a number again when the next push landed.
--
-- No arbitration is needed, because the server writes the attribute BEFORE it fires the remote on
-- every path (setCooldown/setHold both publish first). Reading them each frame is three GetAttribute
-- calls per slot and leaves nothing to disagree with: the remotes now only drive FEEDBACK — the
-- punch, the cue, the refusal toast — which is what they were always good for.
local warnedNoKart = false
local sawKart = false
local missingSince: number? = nil
local lastLayer: string? = nil

-- How long the kart may be absent mid-layer before the row's countdown is worth complaining about.
local KART_GAP_WARN = 5

-- In a match or in training the player owns a kart; in the lobby ("") they do not.
local function kartLayer(): string?
	local layer = player:GetAttribute(MatchLayer.KART_ATTR)
	return if typeof(layer) == "string" and layer ~= "" then layer else nil
end

local function syncOwn()
	local layer = kartLayer()
	if layer ~= lastLayer then
		lastLayer, sawKart, warnedNoKart, missingSince = layer, false, false, nil
	end
	local kart = MatchScene.findByOwner(player.UserId)
	if not kart then
		-- The row keeps its last known state rather than flashing ready: a missing kart is a
		-- streaming/respawn gap, not the server saying every ability is available. Stale means we were
		-- reading a kart and LOST it -- the layer lands long before the kart exists (Match.setLayer at
		-- activation, TrainingService before the spawn), so "layer, no kart" is the normal way in.
		if sawKart and activeCount > 0 then
			missingSince = missingSince or os.clock()
			if not warnedNoKart and os.clock() - missingSince > KART_GAP_WARN then
				warnedNoKart = true
				-- Gated: this is the client-visible shadow of a streaming/respawn gap that MatchStreaming
				-- already names on the server, where it can actually be acted on.
				Log.print("[InGameHud.AbilitySlots] no local kart in the scene index; ability cooldowns are stale")
			end
		end
		return
	end
	sawKart, missingSince, warnedNoKart = true, nil, false
	local serverNow = workspace:GetServerTimeNow()
	local now = os.clock()
	for i, slot in slots do
		local endsAt = kart:GetAttribute(SLOT_CD_ATTR[i])
		local remain = if type(endsAt) == "number" then endsAt - serverNow else 0
		slot.cdEndsAt = if remain > 0 then now + remain else 0
		slot.held = remain > 0 and kart:GetAttribute(SLOT_HOLD_ATTR[i]) == true
		local freezeAt = kart:GetAttribute(SLOT_FROZEN_ATTR[i])
		local freeze = if type(freezeAt) == "number" then freezeAt - serverNow else 0
		slot.frozenUntil = if freeze > 0 then now + freeze else 0
	end
end

-- The cooldown readout is the card's own art: a `Cooldown` sheet over a `Timer` label, authored per
-- card and left Visible in the design so it can be built there — so the first thing mount does is
-- switch it off. Nothing is constructed here; the sheet fades, the label counts.
local function findVeil(frame: Frame): (Frame?, TextLabel?)
	local veil = frame:FindFirstChild("Cooldown")
	if not (veil and veil:IsA("Frame")) then
		warn("[InGameHud.AbilitySlots] card has no authored Cooldown; slot shows no timer")
		return nil, nil
	end
	veil.Visible = false
	return veil, veil:FindFirstChildWhichIsA("TextLabel", true)
end

-- The pad's rack, in slot order. Found by NAME under the pad rather than by path: the designer groups
-- the second and third cards under a layout frame of their own, which is theirs to move.
local PAD_CARDS = { "FirstAbility", "SecondAbility", "ThirdAbility" }

local function padFrames(pad: Instance?): { Frame }
	local out: { Frame } = {}
	for _, name in PAD_CARDS do
		local f = pad and pad:FindFirstChild(name, true)
		if not (f and f:IsA("Frame")) then
			break -- a rack with a hole in it would put slot 3's ability on slot 2's card
		end
		table.insert(out, f)
	end
	return out
end

local function buildRack(frames: { Frame }, rack: { Slot })
	-- Never present more cards than the loadout supports, even if the design ships extras.
	for i = 1, math.min(#frames, SlotConfig.MAX_SLOTS) do
		local frame = frames[i]
		local body = frame:FindFirstChild("Main") :: Frame
		local label = frame:FindFirstChild("Ability") :: TextLabel
		if not (body and label) then
			continue
		end
		local icon = body:FindFirstChild("AbilityIcon") :: ImageLabel?
		local outer = frame:FindFirstChild("Outer") :: GuiObject?
		local glow = frame:FindFirstChild("Glow") :: GuiObject?
		local keybind = frame:FindFirstChild("Keybind") :: Frame?
		-- The badge's label carries an authoring holdover for a name ("SHIFT" holding a "Q"), so it is
		-- found by class, not by name.
		local keybindText = keybind and keybind:FindFirstChildWhichIsA("TextLabel", true)
		local veil, veilText = findVeil(frame)

		-- Record the badge as sitting at its authored transparency. An unprimed tree fades in from the
		-- far end on its first run, so the first cooldown would snap the badge half-out before dimming.
		if keybind then
			UIAnim.fadeTree(keybind, 0, 0)
		end

		-- UIAnim.flash hangs its own UIStroke on whatever it is given, and both Main and Outer already
		-- carry an authored one — so the deny/ready rim goes on the card frame, rounded to match it.
		if not frame:FindFirstChildOfClass("UICorner") then
			local bodyCorner = body:FindFirstChildOfClass("UICorner")
			local corner = Instance.new("UICorner")
			corner.CornerRadius = if bodyCorner then bodyCorner.CornerRadius else UDim.new(0.146, 0)
			corner.Parent = frame
		end

		-- Transparent click target over the whole card (the authored card is inert art). Sits above the
		-- cooldown veil so a tap still registers, and fireSlot drops it while cooling.
		local hit = Instance.new("TextButton")
		hit.Name = "FireHit"
		hit.Size = UDim2.fromScale(1, 1)
		hit.BackgroundTransparency = 1
		hit.Text = ""
		hit.Active = true
		hit.ZIndex = 70
		hit.Parent = frame
		local idx = i
		hit.Activated:Connect(function()
			fireSlot(rack, idx)
		end)
		-- Scale the card's ART (not the card) so the row's UIListLayout doesn't reflow on every press —
		-- all three sibling layers together, for the same reason punchCard moves all three. The rim is
		-- the card's own stroke (AbilityCard paints the rarity gradient onto it), which is not one of the
		-- shine names PressFx knows, so it is handed over: the press only touches its thickness.
		local fx = PressFx.attach(body, {
			pressScale = 0.9,
			with = if outer then { outer, label } else { label },
			shine = body:FindFirstChildOfClass("UIStroke"),
		})
		hit.InputBegan:Connect(function(io)
			if io.UserInputType == Enum.UserInputType.Touch or io.UserInputType == Enum.UserInputType.MouseButton1 then
				fx.down()
			end
		end)
		hit.InputEnded:Connect(function(io)
			if io.UserInputType == Enum.UserInputType.Touch or io.UserInputType == Enum.UserInputType.MouseButton1 then
				fx.up()
			end
		end)

		rack[i] = {
			frame = frame,
			body = body,
			outer = outer,
			label = label,
			icon = icon,
			glow = glow,
			glowPulse = nil,
			keybind = keybind,
			keybindText = keybindText,
			veil = veil,
			veilText = veilText,
			abilityId = nil,
			cooling = false,
			cdEndsAt = 0,
			held = false,
			frozenUntil = 0,
			expired = false,
			wasLoan = false,
		}
	end
end

-- Move the loadout onto the touch pad's cards (or back to the bottom-centre bar). Only WHICH rack is
-- live changes: the cooldowns are re-read off the kart the next frame either way, so nothing is carried
-- across. Refused unless the pad can show every card the bar could — a short pad rack would leave a
-- slot the player owns with nothing to press.
local warnedShortPad = false

function AbilitySlots.setLayout(pad: boolean)
	local want = pad and #padSlots > 0 and #padSlots >= #barSlots
	if pad and not want and not warnedShortPad then
		warnedShortPad = true
		warn("[InGameHud.AbilitySlots] the touch pad authors fewer ability cards than the bar; keeping the bar")
	end
	if want == padLayout then
		return
	end
	padLayout = want
	for _, slot in (if want then barSlots else padSlots) do
		slot.frame.Visible = false
	end
	slots = if want then padSlots else barSlots
	AbilitySlots.reset()
	applyActive()
end

function AbilitySlots.mount(ctx: any)
	local bar = ctx.find("AbilityBar")
	if not bar then
		warn("[InGameHud.AbilitySlots] AbilityBar missing; ability row disabled")
		return
	end
	isTouchFn = ctx.isTouch -- set before the first render so the touch gate is right from frame one
	local hudScreen = bar:FindFirstAncestorWhichIsA("ScreenGui")
	-- THE CONTROLS OUTRANK THE DECORATION. A victim overlay (slime, smoke) is a full-screen sheet, and
	-- at its old DisplayOrder it buried this row — including the one card that would have cleared the
	-- thing off your face. Raised, never lowered, so an authored order already above this is left
	-- alone; and only just above VfxKit's, so the race HUD stays well under the modals (40+), the
	-- match backdrop (39) and the results screen (60), which are all still meant to cover it.
	if hudScreen and hudScreen.DisplayOrder < HUD_MIN_ORDER then
		hudScreen.DisplayOrder = HUD_MIN_ORDER
	end

	local barFrames: { Frame } = {}
	for _, child in bar:GetChildren() do
		if child:IsA("Frame") and child.Name == "Ability" then
			table.insert(barFrames, child)
		end
	end
	buildRack(barFrames, barSlots)
	buildRack(padFrames(ctx.find("MobileControls")), padSlots)
	for _, slot in padSlots do
		slot.frame.Visible = false -- the pad ships them visible so they can be authored; the bar leads
	end

	-- Hide/relabel the key badges when the device flips (touch<->pc, keyboard<->gamepad) or a rebind lands.
	ctx.onDevice(paintAllKeybinds)
	Keybinds.onChanged(paintAllKeybinds)

	DataController:OnReady(function()
		renderAll()
		-- Re-render on any loadout change; the array-valued EquippedAbilities only notifies slot 1 via a
		-- per-key OnSet, so prefer the replica's general OnChange (same fix AbilityHUD used).
		local replica: any = nil
		pcall(function() replica = DataController:GetReplica() end)
		if replica and type(replica.OnChange) == "function" then
			pcall(function()
				replica:OnChange(function(_action: any, path: any)
					local key = if type(path) == "table" then path[1] else nil
					-- EquippedAbilitySkins too: a garage skin swap renames/re-arts/re-tiers the card
					-- of an ability that's already equipped, so the row has to repaint.
					if key == "EquippedAbilities" or key == "EquippedAbility" or key == "EquippedAbilitySkins" then
						renderAll()
					end
				end)
			end)
		else
			pcall(function() DataController:OnChange("EquippedAbilities", renderAll) end)
			pcall(function() DataController:OnChange("EquippedAbility", renderAll) end)
			pcall(function() DataController:OnChange("EquippedAbilitySkins", renderAll) end)
		end
	end)

	activeCount = SlotState.get()
	applyActive()
	SlotState.subscribe(function(n: number)
		activeCount = n
		applyActive()
		renderAll()
	end)

	-- THE SHELF MOVED. `loanUntil` is read once per repaint, so without this a card whose ability the
	-- new shelf still carries kept the OLD reset stamp, went `expired` at that instant and stayed
	-- veiled and unfirable for a loan that had actually been renewed.
	StockAccess.onChange(renderAll)

	-- The rack repaired itself out from under the player (StockShopService.reclaim). Ambient, so it is
	-- dropped mid-race and lands only where the swap can actually happen -- the lobby and training.
	bindRemote("AbilityLoanSwapped", function(swaps)
		if type(swaps) ~= "table" then return end
		for _, swap in swaps do
			if type(swap) == "table" and type(swap.lost) == "string" and type(swap.gained) == "string" then
				Notice.toast(NoticeConfig.fill(NoticeConfig.Say.StockSwapped, {
					lost = AbilityIcon.name(swap.lost) or swap.lost,
					gained = AbilityIcon.name(swap.gained) or swap.gained,
				}), {
					ambient = true,
					highlight = AbilityIcon.name(swap.gained),
					highlightRarity = AbilityIcon.rarity(swap.gained),
				})
			end
		end
	end)

	-- A RENTAL ran out (Gameplay/TempAbilityService), which repairs the rack the same way a shelf reset
	-- does. Ambient for the same reason: it can only land where the swap is allowed to happen.
	bindRemote("TempAbilityChanged", function(abilityId, secondsLeft)
		if type(abilityId) ~= "string" or type(secondsLeft) ~= "number" then return end
		renderAll()
		if secondsLeft > 0 then
			return -- the redeem already said so, on the card the player pressed
		end
		Notice.toast(NoticeConfig.fill(NoticeConfig.Say.RentalOver, {
			name = AbilityIcon.name(abilityId) or abilityId,
		}), { ambient = true })
	end)

	bindRemote("AbilityActivateResult", function(success, abilityId, reason, cdRemain, castId)
		if type(abilityId) ~= "string" or #abilityId == 0 then return end
		local wasPredicted = AbilityPredict.wasPredicted(castId)
		AbilityPredict.resolve(castId)
		-- A predicted cast played all of this at the press; doing it again on the reply is the delay
		-- this split exists to remove, played twice.
		if not (success and wasPredicted) then
			if success then
				AbilitySlots.confirm(abilityId)
			else
				denyCard(abilityId)
			end
		end
		-- The server's own cooldown clock said no. Same toast as the local refusal, sharing its throttle.
		-- No cooldown is STARTED here: syncOwn already has it from the kart, which the server stamped
		-- before it sent this. A second writer is what made the card argue with itself.
		if not success and reason == "cooldown" then
			cooldownToast(abilityId, tonumber(cdRemain))
		end
	end)

	-- AbilityCooldownSet is deliberately NOT bound. It carries the same value syncOwn reads a frame
	-- later off the kart, and binding it made this row a second writer racing the first. AbilityClient
	-- still needs it: that module gates the KEYBOARD press and keeps no mirror of its own.

	-- Only the drain itself is per-frame; entering and leaving cooldown are edge-triggered, so the
	-- springs they start aren't restarted (and fought) every frame.
	RunService.RenderStepped:Connect(function()
		local now = os.clock()
		local blocked = false
		if mirrorUserId then
			pollMirror()
		else
			syncOwn()
			blocked = castingBlocked()
		end
		for _, slot in slots do
			local remain = slot.cdEndsAt - now
			-- A blocked zone veils the card like a hold: locked, with no countdown to promise. So does
			-- a press still in the air: the card must answer the tap on the frame it happened, and the
			-- kart attribute it reads is a round trip behind. Held only until the verdict lands, so
			-- this never argues with the ONE WRITER above — it covers the gap where there is no value.
			-- An EXPIRED LOAN veils exactly like a hold: the card keeps its slot for the rest of the
			-- race (the server does not repair a driver's rack mid-match) but nothing will fire, so it
			-- has to look shut rather than ready.
			local cooling = remain > 0 or (blocked and slot.abilityId ~= nil)
				or AbilityPredict.inAir(slot.abilityId) or slot.expired
			if cooling ~= slot.cooling then
				slot.cooling = cooling
				if cooling then onCoolStart(slot) else onCoolEnd(slot) end
			end
			-- Seconds, spelled the way the card spells them ("30s"). A HELD slot shows none: a lesson
			-- lock has no honest countdown — it lasts as long as the lesson does and is topped up
			-- while it runs, so a number there would tick down and then jump back up.
			--
			-- A FROZEN slot shows its recharge STANDING STILL. The ability is still running (you are up
			-- on the balloons), and its recharge is booked from the far end of that: draining the number
			-- through the float is the bar promising time the player is not actually being charged.
			if cooling and slot.veilText then
				local shown = remain - math.max(slot.frozenUntil - now, 0)
				slot.veilText.Text = if slot.held or slot.expired or shown <= 0 then ""
					elseif shown >= 1 then string.format("%ds", math.ceil(shown))
					else string.format("%.1fs", shown)
			end
			-- The loan's own clock, which is not the cooldown's: it runs whether or not the card is
			-- veiled, and it is what turns the card off when it reaches zero.
			if slot.loanUntil then
				local left = slot.loanUntil - StockAccess.now()
				if slot.loanClock then
					slot.loanClock.Text = loanText(left)
				end
				slot.expired = left <= 0 and not racing()
			end
		end
	end)
end

return AbilitySlots
