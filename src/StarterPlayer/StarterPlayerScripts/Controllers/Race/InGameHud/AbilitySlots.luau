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
local RarityConfig = Import("Config/RarityConfig")
local Keybinds = Import("Keybinds")
local UIAnim = Import("UIAnim")
local PressFx = require(script.Parent:WaitForChild("PressFx"))

local AbilitySlots = {}

local player = Players.LocalPlayer

local READY_COLOR = Color3.fromRGB(120, 255, 190)
local DENY_COLOR = Color3.fromRGB(255, 90, 90)

type Slot = {
	frame: Frame,
	base: Frame, -- the card's inner frame: everything scaled/punched goes here, so the row never reflows
	label: TextLabel,
	icon: ImageLabel?,
	glow: GuiObject?,
	glowPulse: (() -> ())?,
	keybind: TextLabel?, -- authored per-card key hint (PC/console only; abilities aren't keybound on touch)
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
	if shown then
		slot.keybind.Text = Keybinds.label("ability" .. i, keyDevice())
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

local function fireSlot(i: number)
	local slot = slots[i]
	if not slot then return end
	local id = equippedFor(i)
	if not id or not AbilityConfigs.get(id) then return end
	if os.clock() < slot.cdEndsAt then return end
	local req = findRemote("AbilityActivateRequest")
	if req then
		req:FireServer(id)
	end
end

-- The authored glow behind a card is the "ready" tell. It fades in and breathes while the slot can
-- fire, and fades out (pulse stopped) while cooling or empty — where the old code hard-toggled
-- Visible. The whole subtree is faded, not just the wrapper: BgGlow is an opaque frame carrying a
-- child image, so driving one node's transparency would leave the other half of the glow solid.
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

local function onCoolStart(slot: Slot)
	slot.veil.Visible = true
	slot.veilFill.Size = UDim2.fromScale(1, 1)
	slot.veilText.TextTransparency = 0
	UIAnim.springTo(slot.label, { TextTransparency = 0.5 })
	setGlow(slot, false)
end

local function onCoolEnd(slot: Slot)
	slot.veil.Visible = false
	UIAnim.springTo(slot.label, { TextTransparency = 0 })
	setGlow(slot, true)
	if slot.abilityId then
		UIAnim.punch(slot.base, 1.12)
		UIAnim.flash(slot.base, READY_COLOR)
	end
end

local EMPTY_ACCENT = Color3.fromRGB(120, 126, 140)

-- Tint a card to its ability's rarity. The authored bar is one hard-coded blue for every slot, so a
-- Mythic and a starter looked identical mid-race. Tier comes from AbilityIcon (equipped skin first,
-- then the ability's own), the same source the garage cards use, so the bar and the garage can't disagree.
-- Only the gradients/one glow colour are touched — transparency belongs to the cooldown + ready
-- animations below, and writing it here would fight them.
local function paintRarity(slot: Slot)
	local base = slot.base
	local id = slot.abilityId
	local rarity = AbilityIcon.rarity(id)
	local accent = if rarity then RarityConfig.color(rarity) else EMPTY_ACCENT

	local function setGradient(node: Instance?, seq: ColorSequence)
		local gradient = node and node:FindFirstChildOfClass("UIGradient")
		if gradient then
			gradient.Color = seq
		end
	end

	local main = base:FindFirstChild("Main")
	if main then
		setGradient(main, RarityConfig.deepGradient(accent)) -- body: dark, so the icon still reads
		setGradient(main:FindFirstChildOfClass("UIStroke"), RarityConfig.rimGradient(accent))
	end
	if slot.glow then
		-- The halo is an opaque white frame; its colour is the tier, its brightness is setGlow's job.
		slot.glow.BackgroundColor3 = accent
		setGradient(slot.glow:FindFirstChild("Main"), RarityConfig.glowGradient(accent))
	end
end

local function renderSlot(i: number)
	local slot = slots[i]
	local id = equippedFor(i)
	local changed = slot.abilityId ~= id
	slot.abilityId = id
	local cfg = id and AbilityConfigs.get(id) or nil
	slot.label.Text = cfg and cfg.Name or "—"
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
	paintRarity(slot)
	setGlow(slot, not slot.cooling)
	-- Swapping the equipped ability mid-session (loadout change, slot unlock) pops the new card in so the
	-- change is visible on a HUD the player isn't looking directly at.
	if changed and id then
		UIAnim.punch(slot.base, 1.14)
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
			table.insert(revealed, slot.base)
		end
		slot.frame.Visible = show
	end
	-- Unlocking a slot mid-match deals the new card in rather than snapping it into the row.
	if #revealed > 0 then
		UIAnim.staggerIn(revealed, 0.06)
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
local function buildVeil(base: Frame): (Frame, Frame, TextLabel)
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
	corner.CornerRadius = UDim.new(0.18, 0)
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
	veil.Parent = base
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
		local base = frame:FindFirstChild("Base") :: Frame
		local label = base and base:FindFirstChild("Ability") :: TextLabel
		if not (base and label) then
			continue
		end
		local mainFrame = base:FindFirstChild("Main")
		local icon = mainFrame and mainFrame:FindFirstChild("AbilityIcon") :: ImageLabel?
		local glow = base:FindFirstChild("BgGlow") :: GuiObject?
		local keybind = base:FindFirstChild("AbilityKeybind") :: TextLabel?
		local veil, veilFill, veilText = buildVeil(base)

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
		-- Scale the card's INNER frame (not the card) so the AbilityBar's UIListLayout doesn't reflow on
		-- every press. Ability cards have no named shine layer → PressFx animates scale only.
		local fx = PressFx.attach(base, { pressScale = 0.9 })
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
			base = base,
			label = label,
			icon = icon,
			glow = glow,
			glowPulse = nil,
			keybind = keybind,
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
					if key == "EquippedAbilities" or key == "EquippedAbility" then
						renderAll()
					end
				end)
			end)
		else
			pcall(function() DataController:OnChange("EquippedAbilities", renderAll) end)
			pcall(function() DataController:OnChange("EquippedAbility", renderAll) end)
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
		for _, slot in slots do
			if slot.abilityId == abilityId then
				if success then
					UIAnim.punch(slot.base, 1.2)
				else
					UIAnim.punch(slot.base, 0.94)
					UIAnim.flash(slot.base, DENY_COLOR)
				end
			end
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
