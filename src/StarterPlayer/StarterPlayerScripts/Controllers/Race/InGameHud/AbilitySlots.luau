--@title: InGameHud.AbilitySlots
--[[@description:
	The bottom-centre "InGameAbilityShow" row: one card per equipped ability slot. Each card shows the
	ability's name, fires it on click/tap (AbilityActivateRequest, same path AbilityHUD's cards used),
	and dims under a cooldown veil until the slot is ready again. The keyboard cast path and the world
	VFX still live in AbilityClient / AbilityHUD; this is only the on-screen loadout + touch fire target.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local AbilityConfigs = Import("Scripts/Abilities")
local DataController = Import("DataController")
local SlotConfig = Import("Scripts/Abilities/Util/AbilitySlotConfig")
local SlotState = Import("AbilitySlotState")
local AbilityIcon = Import("AbilityIcon")
local AbilityCard = Import("AbilityCard")
local Keybinds = Import("Keybinds")
local UIAnim = Import("UIAnim")
local UiSound = Import("UiSound")
local PressFx = require(script.Parent:WaitForChild("PressFx"))

local AbilitySlots = {}

local player = Players.LocalPlayer

local READY_COLOR = Color3.fromRGB(120, 255, 190)
local DENY_COLOR = Color3.fromRGB(255, 90, 90)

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
	veil: Frame,
	veilFill: Frame,
	veilText: TextLabel,
	abilityId: string?,
	cooling: boolean,
	cdEndsAt: number,
	cdTotal: number,
}

local slots: { Slot } = {}
local activeCount = 0
-- Set by mount() from the HUD ctx so the keybind hints honour the same touch detection (+ MobileHudForce).
local isTouchFn: (() -> boolean)? = nil

-- Active input family for the key badge: gamepad on console / after a pad press, keyboard otherwise.
local function keyDevice(): string
	if string.sub(UserInputService:GetLastInputType().Name, 1, 7) == "Gamepad" then
		return "gamepad"
	end
	if UserInputService.GamepadEnabled and not UserInputService.KeyboardEnabled then
		return "gamepad"
	end
	return "keyboard"
end

-- The card's key hint: shown only on PC/console for an equipped, active slot (touch fires by tapping the
-- card, so a key badge there is meaningless). The bind is per SLOT (ability1/2/3), not per ability.
local function paintKeybind(i: number)
	local slot = slots[i]
	if not (slot and slot.keybind) then
		return
	end
	local touch = if isTouchFn then isTouchFn() else false
	local shown = (not touch) and slot.abilityId ~= nil and i <= activeCount
	slot.keybind.Visible = shown
	if shown and slot.keybindText then
		slot.keybindText.Text = Keybinds.label("ability" .. i, keyDevice())
	end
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
	local loadout: any = nil
	pcall(function() loadout = DataController:Get("EquippedAbilities") end)
	local id: any = if type(loadout) == "table" then loadout[i] else nil
	if (type(id) ~= "string" or #id == 0) and i == 1 then
		pcall(function() id = DataController:Get("EquippedAbility") end)
	end
	return if type(id) == "string" and #id > 0 then id else nil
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

local function castCue(accepted: boolean)
	if accepted then
		UiSound.playWithFallback(CAST_CUE, CAST_FALLBACK, 0.5, 1.1)
	else
		UiSound.playWithFallback(DENY_CUE, DENY_FALLBACK, 0.3, 0.85)
	end
end

local function fireSlot(i: number)
	local slot = slots[i]
	if not slot then return end
	local id = equippedFor(i)
	if not id or not AbilityConfigs.get(id) then return end
	if os.clock() < slot.cdEndsAt then
		castCue(false) -- dropped here, so no server verdict is coming to answer the tap
		return
	end
	local req = findRemote("AbilityActivateRequest")
	if req then
		req:FireServer(id)
	end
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

local function onCoolStart(slot: Slot)
	slot.veil.Visible = true
	slot.veilFill.Size = UDim2.fromScale(1, 1)
	slot.veilText.TextTransparency = 0
	UIAnim.springTo(slot.label, { TextTransparency = 0.5 })
	setGlow(slot, false)
	setKeybindLive(slot, false)
end

local function onCoolEnd(slot: Slot)
	slot.veil.Visible = false
	UIAnim.springTo(slot.label, { TextTransparency = 0 })
	setGlow(slot, true)
	setKeybindLive(slot, true)
	if slot.abilityId then
		punchCard(slot, 1.14)
		UIAnim.flash(slot.frame, READY_COLOR)
	end
end

-- Swap a card to its ability's tier. The authored bar ships one tier's art on every slot, so a Mythic
-- and a starter looked identical mid-race. The palette is RarityConfig.CardArt — the "NEW ABILITY
-- COLORS" sheet verbatim — so a card here is the sheet's card, not an approximation of it. Tier comes
-- from AbilityIcon (equipped skin first, then the ability's own), the same source the garage cards use.
-- Only colour + rotation move: transparency belongs to the cooldown + ready animations above, and
-- writing it here would fight them. An empty slot keeps Common's silver, the sheet's own blank look.
-- Tier art + its shine, through the shared AbilityCard painter so this card and the picker's cannot
-- drift apart. Tier comes from AbilityIcon (equipped skin first, then the ability's own), the same
-- source the garage cards use; an empty slot keeps Common's silver, the sheet's own blank look.
-- Restarted per repaint, and staggered per slot so the row does not breathe as one block.
local function paintRarity(slot: Slot, index: number)
	if slot.shine then
		slot.shine()
	end
	slot.shine = AbilityCard.dress(slot.frame, AbilityIcon.rarity(slot.abilityId), AbilityCard.phaseFor(index))
end

local function renderSlot(i: number)
	local slot = slots[i]
	local id = equippedFor(i)
	local changed = slot.abilityId ~= id
	slot.abilityId = id
	slot.label.Text = AbilityIcon.name(id) or "—"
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
	paintRarity(slot, i)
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

local function applyActive()
	local revealed: { GuiObject } = {}
	for i, slot in slots do
		local show = i <= activeCount
		if show and not slot.frame.Visible then
			table.insert(revealed, slot.body)
		end
		slot.frame.Visible = show
	end
	-- Unlocking a slot mid-match deals the new card in rather than snapping it into the row.
	if #revealed > 0 then
		UIAnim.staggerIn(revealed, 0.06)
	end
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

local function startCooldown(abilityId: string, dur: number)
	for _, slot in slots do
		if slot.abilityId == abilityId then
			slot.cdTotal = dur
			slot.cdEndsAt = os.clock() + dur
		end
	end
end

-- Build the cooldown readout over a card: a dark sheet that RETREATS UPWARD as the ability recharges
-- (so the card relights from the bottom) plus a seconds label. The authored design has no cooldown
-- ring, so this is the whole readout — a static veil would only say "no", never "how long".
local function buildVeil(body: Frame): (Frame, Frame, TextLabel)
	local veil = Instance.new("Frame")
	veil.Name = "Cooldown"
	veil.Size = UDim2.fromScale(1, 1)
	veil.Position = UDim2.fromScale(0.5, 0.5)
	veil.AnchorPoint = Vector2.new(0.5, 0.5)
	veil.BackgroundTransparency = 1
	veil.ClipsDescendants = true -- so the draining sheet is cut at the card's edge, not the screen's
	veil.BorderSizePixel = 0
	veil.ZIndex = 60
	veil.Visible = false
	local corner = Instance.new("UICorner")
	local authored = body:FindFirstChildOfClass("UICorner")
	corner.CornerRadius = if authored then authored.CornerRadius else UDim.new(0.18, 0)
	corner.Parent = veil

	local fill = Instance.new("Frame")
	fill.Name = "Fill"
	fill.AnchorPoint = Vector2.new(0.5, 0)
	fill.Position = UDim2.fromScale(0.5, 0)
	fill.Size = UDim2.fromScale(1, 1)
	fill.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
	fill.BackgroundTransparency = 0.45
	fill.BorderSizePixel = 0
	fill.ZIndex = 60
	fill.Parent = veil

	local text = Instance.new("TextLabel")
	text.Size = UDim2.fromScale(1, 1)
	text.BackgroundTransparency = 1
	text.Font = Enum.Font.GothamBlack
	text.TextColor3 = Color3.fromRGB(255, 255, 255)
	text.TextScaled = true
	text.Text = ""
	text.ZIndex = 61
	text.Parent = veil
	veil.Parent = body
	return veil, fill, text
end

function AbilitySlots.mount(ctx: any)
	local show = ctx.find("AbilityBar")
	if not show then
		warn("[InGameHud.AbilitySlots] AbilityBar missing; ability row disabled")
		return
	end
	isTouchFn = ctx.isTouch -- set before the first render so the touch gate is right from frame one

	local frames: { Frame } = {}
	for _, child in show:GetChildren() do
		if child:IsA("Frame") and child.Name == "Ability" then
			table.insert(frames, child)
		end
	end
	-- Never present more cards than the loadout supports, even if the design ships extras.
	local maxSlots = math.min(#frames, SlotConfig.MAX_SLOTS)

	for i = 1, maxSlots do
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
		local veil, veilFill, veilText = buildVeil(body)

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
			fireSlot(idx)
		end)
		-- Scale the card's ART (not the card) so the AbilityBar's UIListLayout doesn't reflow on every
		-- press. Ability cards have no named shine layer → PressFx animates scale only.
		local fx = PressFx.attach(body, { pressScale = 0.9 })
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

		slots[i] = {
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
			veilFill = veilFill,
			veilText = veilText,
			abilityId = nil,
			cooling = false,
			cdEndsAt = 0,
			cdTotal = 0,
		}
	end

	-- Hide/relabel the key badges when the device flips (touch<->pc, keyboard<->gamepad) or a rebind lands.
	ctx.onDevice(paintAllKeybinds)
	Keybinds.onChanged(paintAllKeybinds)
	UserInputService.LastInputTypeChanged:Connect(paintAllKeybinds)
	UserInputService.GamepadConnected:Connect(paintAllKeybinds)
	UserInputService.GamepadDisconnected:Connect(paintAllKeybinds)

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

	bindRemote("AbilityActivateResult", function(success, abilityId, _reason, cdRemain)
		if type(abilityId) ~= "string" or #abilityId == 0 then return end
		-- Confirm the cast on the card that fired it (and squash-reject a refused one) — the server's
		-- verdict is otherwise invisible on a keyboard cast, where the button never even moved.
		local owned = false
		for _, slot in slots do
			if slot.abilityId == abilityId then
				owned = true
				pressKeybind(slot, not not success)
				if success then
					punchCard(slot, 1.18)
				else
					punchCard(slot, 0.94)
					UIAnim.flash(slot.frame, DENY_COLOR)
				end
			end
		end
		if owned then
			castCue(not not success)
		end
		if not success then return end
		local cfg = AbilityConfigs.get(abilityId)
		if not cfg then return end
		local dur = if type(cdRemain) == "number" and cdRemain > 0 then cdRemain else math.max(0.05, cfg.Cooldown)
		startCooldown(abilityId, dur)
	end)
	bindRemote("AbilityCooldownSet", function(abilityId, dur)
		if type(abilityId) ~= "string" or #abilityId == 0 then return end
		local d = tonumber(dur)
		if d and d > 0 then
			startCooldown(abilityId, d)
		end
	end)

	-- Only the drain itself is per-frame; entering and leaving cooldown are edge-triggered, so the
	-- springs they start aren't restarted (and fought) every frame.
	RunService.RenderStepped:Connect(function()
		local now = os.clock()
		for _, slot in slots do
			local remain = slot.cdEndsAt - now
			local cooling = remain > 0
			if cooling ~= slot.cooling then
				slot.cooling = cooling
				if cooling then onCoolStart(slot) else onCoolEnd(slot) end
			end
			if cooling then
				slot.veilFill.Size = UDim2.fromScale(1, math.clamp(remain / math.max(slot.cdTotal, 0.001), 0, 1))
				slot.veilText.Text = if remain >= 1 then tostring(math.ceil(remain)) else string.format("%.1f", remain)
				-- Fade the count out over the last beat so the card comes back clean, not with a "0" on it.
				slot.veilText.TextTransparency = if remain < 0.35 then 1 - remain / 0.35 else 0
			end
		end
	end)
end

return AbilitySlots
