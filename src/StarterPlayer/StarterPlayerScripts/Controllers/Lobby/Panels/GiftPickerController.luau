--@title: GiftPickerController
--[[@description: Who to gift to: the authored StarterGui.ModalUI.GiftPicker, one authored Slot per
	other player in this server (avatar + level + name + a GIFT button). `Choose(title, onPick)` is the
	general form — the picker only asks WHO, and the caller decides what that means. Two callers today:
	an inventory item (Open, which fires ItemGiftRequest) and the stock shop's shelf ability (a Robux
	gift product).

	Owns the whole gifting story on the client — the picker, the sender's answer, and the notice the
	RECIPIENT gets, which has to arrive whether or not any panel is open. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local NoticeConfig = require(Config.NoticeConfig)
local Network = require(Shared.Network)
local Log = require(Shared.Log)
local ItemConfig = require(Config.ItemConfig)
local IconConfig = require(Config.IconConfig)
local DisplayName = require(Shared.DisplayName)

local Controllers = script:FindFirstAncestor("Controllers")
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local UI = require(SharedUI:WaitForChild("UI"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local ShadowText = require(SharedUI:WaitForChild("ShadowText"))

local GiftPickerController = {}

local MENU_ID = "GiftPicker"
local SLOT_STAGGER = 0.04

-- The picker always opens ON TOP of something it belongs to -- a shelf card in the stock shop, the
-- item close-up in the backpack -- so it layers rather than replaces. Both of those are authored at
-- ZIndex 1 inside ModalUI, and equal ZIndex leaves the render order to child order, which is how the
-- picker ended up UNDER the shop. Above SelectorUI's 41 so it wins there too.
local SCRIM_Z, PICKER_Z = 55, 56
-- Roblox cannot blur a GUI -- only the 3D world (BlurEffect) -- so "push the shop back" is a scrim.
local SCRIM_COLOR = Color3.fromRGB(8, 9, 14)
local SCRIM_ALPHA = 0.45

-- STUDIO ONLY. Solo play is a one-player server, so the picker had nothing to list and the whole
-- flow was untestable. Real user ids, so the headshots are real too; the send still goes to the
-- server, which refuses a userId that isn't here ("player-left"). Never listed in a live server.
local MOCK = {
	{ userId = 1, name = "Roblox", user = "Roblox" },
	{ userId = 156, name = "builderman", user = "builderman" },
	{ userId = 261, name = "Shedletsky", user = "Shedletsky" },
	{ userId = 262, name = "Matt Dusek", user = "Matt_Dusek" },
}

local REFUSAL = NoticeConfig.Reason.Gift

local player = Players.LocalPlayer

local panel: Frame?
local scrim: Frame?
local list: ScrollingFrame?
local template: ImageButton?
local titleLabel: TextLabel?

local pending: { title: string, pick: (number, string) -> () }? -- what the pick is FOR; nil while closed

local setText = ShadowText.set

local function avatarUrl(userId: number): string
	return `rbxthumb://type=AvatarHeadShot&id={userId}&w=150&h=150`
end

-- Dims whatever the picker opened over, and swallows the presses aimed at it: Active means a stray
-- click on a shelf card behind the picker can't buy an ability the player can no longer see properly.
-- A sibling of the picker rather than a child, because it has to cover the WHOLE screen and the panel
-- it hangs off is a small centred card.
local function ensureScrim(under: Instance): Frame
	local existing = under:FindFirstChild("GiftScrim")
	if existing and existing:IsA("Frame") then
		return existing
	end
	local f = Instance.new("Frame")
	f.Name = "GiftScrim"
	f.Size = UDim2.fromScale(1, 1)
	f.BackgroundColor3 = SCRIM_COLOR
	f.BackgroundTransparency = SCRIM_ALPHA
	f.BorderSizePixel = 0
	f.Visible = false
	f.ZIndex = SCRIM_Z
	f.Parent = under
	return f
end

type Candidate = { userId: number, name: string, user: string }

-- Everyone but you, as plain (userId, name): a Studio mock has no Player to hand around, and the
-- send only ever needed the id.
local function others(): { Candidate }
	local out: { Candidate } = {}
	local seen: { [number]: boolean } = { [player.UserId] = true }
	for _, p in Players:GetPlayers() do
		if not seen[p.UserId] then
			seen[p.UserId] = true
			table.insert(out, { userId = p.UserId, name = p.DisplayName, user = p.Name })
		end
	end
	if RunService:IsStudio() then
		for _, m in MOCK do
			if not seen[m.userId] then
				table.insert(out, m)
			end
		end
	end
	table.sort(out, function(a, b)
		return a.name:lower() < b.name:lower()
	end)
	return out
end

-- Public on every player (DataService.PUBLIC_ATTRS), so a row can show it without asking the server.
-- Studio mocks have no Player, and a badge reading "0" reads as a real level — hide it instead.
local function paintLevel(slot: ImageButton, userId: number)
	local badge = slot:FindFirstChild("Level", true)
	if not (badge and badge:IsA("GuiObject")) then
		return
	end
	local p = Players:GetPlayerByUserId(userId)
	local level = p and tonumber(p:GetAttribute("Level"))
	badge.Visible = (level or 0) > 0
	if level then
		setText(badge:FindFirstChild("Level"), tostring(level))
	end
end

local function fill()
	if not (list and template) then
		return
	end
	-- Only the rows: the list also holds authored PaddingTop/PaddingBottom spacers and the layout.
	for _, child in list:GetChildren() do
		if child:IsA("ImageButton") and child ~= template then
			child:Destroy()
		end
	end
	for i, other in others() do
		local slot = (template :: ImageButton):Clone()
		slot.Name = "Slot"
		slot.Visible = true
		slot.LayoutOrder = i
		DisplayName.fit(slot:FindFirstChild("DisplayName", true))
		DisplayName.fit(slot:FindFirstChild("Username", true))
		setText(slot:FindFirstChild("DisplayName", true), DisplayName.text(other.name))
		setText(slot:FindFirstChild("Username", true), DisplayName.user(other.user))
		local avatar = slot:FindFirstChild("Avatar", true)
		if avatar and avatar:IsA("ImageLabel") then
			avatar.Image = avatarUrl(other.userId)
		end
		paintLevel(slot, other.userId)

		local function choose()
			local job = pending
			if not job then
				return
			end
			UiSound.play(UiSound.TICK, 0.3, 1.35)
			MenuManager.close(MENU_ID)
			job.pick(other.userId, other.name)
		end
		-- The row's GIFT button sits ON the row and swallows its own presses, so both have to be bound
		-- for "tap anywhere on the person" and "press the button" to mean the same thing. `Main` is the
		-- authored hit target where there is one; flattened art (see the shop cards) makes the visible
		-- button the button itself, and looking only for `Main` there binds nothing — so the press
		-- lands on the row and the button never lights up.
		local gift = slot:FindFirstChild("Main", true) or slot:FindFirstChildWhichIsA("GuiButton", true)
		if gift and gift:IsA("GuiButton") then
			-- The wrapper is what moves, EXCEPT when the button is a direct child of the row: the row is
			-- bound on its own below, and springing it from two bindings at once fights itself.
			local widget: GuiObject = if gift.Parent == slot then gift else gift.Parent :: GuiObject
			local glow = widget:FindFirstChild("Glow")
			UIAnim.bindButton(gift, {
				target = widget,
				lights = if glow and glow:IsA("GuiObject") then { glow } else nil,
			})
			gift.Activated:Connect(choose)
		end
		UIAnim.bindButton(slot)
		slot.Activated:Connect(choose)
		slot.Parent = list
		-- Rows FADE in, staggered — they are UIListLayout children, so scaling one shoves the rest.
		UIAnim.fadeTree(slot, 1, 0)
		task.delay(SLOT_STAGGER * (i - 1), function()
			if slot.Parent then
				UIAnim.fadeTree(slot, 0, 0.16)
			end
		end)
	end
end

-- Ask who, then hand the chosen (userId, name) to `onPick`. The picker knows nothing about what is
-- being given — an inventory item and a Robux gift product both end here.
function GiftPickerController.Choose(title: string, onPick: (number, string) -> ())
	-- Never fail silently: a gift button that does nothing when pressed is indistinguishable from a
	-- dead button, and the two causes (panel missing, nobody to give to) need different fixes.
	if not panel then
		warn("[GiftPicker] Choose called but the picker never initialised — ModalUI.GiftPicker missing?")
		return Notice.fail(NoticeConfig.Text.GiftingOff, { icon = IconConfig.GIFT })
	end
	if #others() == 0 then
		return Notice.fail(NoticeConfig.Text.NobodyHere, { icon = IconConfig.GIFT })
	end
	pending = { title = title, pick = onPick }
	setText(titleLabel, title)
	MenuManager.open(MENU_ID)
end

function GiftPickerController.Open(itemId: string)
	local item = ItemConfig.get(itemId)
	if not item then
		return
	end
	GiftPickerController.Choose(`Gift {item.name}`, function(userId)
		Network:FireServer("ItemGiftRequest", itemId, userId)
	end)
end

function GiftPickerController:Init()
	local found = UI.wait("GiftPicker", 10)
	if not (found and found:IsA("Frame")) then
		warn("[GiftPicker] ModalUI.GiftPicker missing; gifting is disabled")
		return
	end
	panel = found :: Frame
	panel.Visible = false
	panel.ZIndex = PICKER_Z
	scrim = ensureScrim(panel.Parent :: Instance)

	local scroll = panel:FindFirstChild("PlayerList")
	local slot = scroll and scroll:FindFirstChild("Slot")
	if not (scroll and scroll:IsA("ScrollingFrame") and slot and slot:IsA("ImageButton")) then
		warn("[GiftPicker] layout incomplete (PlayerList.Slot); gifting is disabled")
		panel = nil
		return
	end
	list = scroll :: ScrollingFrame
	-- The authored Slot STAYS in the tree as the template, hidden. Cloning it and destroying the
	-- original meant any second pass through Init found no template and disabled the picker outright.
	template = slot :: ImageButton
	template.Visible = false
	-- The rest of the authored lineup is filler showing the designer what six rows look like.
	for _, child in list:GetChildren() do
		if child:IsA("ImageButton") and child ~= template then
			child:Destroy()
		end
	end

	-- Recursive: the heading is authored inside PlayerList's top pad so it scrolls with the rows, and
	-- a shallow lookup left the picker showing the art's placeholder instead of naming the gift.
	titleLabel = panel:FindFirstChild("GifterName", true) :: TextLabel?

	local exit = panel:FindFirstChild("ExitButton")
	if exit and exit:IsA("GuiButton") then
		UIAnim.bindButton(exit)
		exit.Activated:Connect(function()
			MenuManager.close(MENU_ID)
		end)
	end

	-- Its own id, layered over the item close-up: closing the picker returns to the item you were
	-- about to give away rather than dropping you back in the lobby.
	MenuManager.register(MENU_ID, {
		roots = { panel :: Instance, scrim :: Instance },
		modal = true,
		layered = true, -- goes with the panel underneath when a grouped one opens (see MenuDef.layered)
		freeze = false,
		setOpen = function(on)
			local p = panel
			if not p then
				return
			end
			if on then
				fill()
				if scrim then
					-- Fades UP to the authored alpha rather than snapping: the shop dropping back is the
					-- thing that says "this is on top of that", and a hard cut reads as a screen swap.
					scrim.Visible = true
					UIAnim.fadeTree(scrim, 1, 0)
					UIAnim.fadeTree(scrim, 0, 0.15)
				end
				p.Visible = true
				UIAnim.riseIn(p)
			else
				if scrim then
					local s = scrim
					UIAnim.fadeTree(s, 1, 0.15, function()
						if not MenuManager.isOpen(MENU_ID) then
							s.Visible = false
						end
					end)
				end
				UIAnim.sinkOut(p, nil, function()
					if not MenuManager.isOpen(MENU_ID) then
						p.Visible = false
						pending = nil
					end
				end)
			end
		end,
	})
end

function GiftPickerController:Start()
	if not panel then
		return
	end

	local function onRoster()
		if MenuManager.isOpen(MENU_ID) then
			fill()
		end
	end
	Players.PlayerAdded:Connect(onRoster)
	Players.PlayerRemoving:Connect(onRoster)

	Network.onClient("InventoryResult", function(action, ok, reason, extra)
		if action == "gift" then
			local item = if type(extra) == "table" then ItemConfig.get(extra.itemId) else nil
			if ok then
				Notice.ok(NoticeConfig.fill(NoticeConfig.Say.GiftSent, { item = if item then item.name else "It", who = extra.to }), { icon = item and item.image or IconConfig.GIFT })
			else
				Notice.fail(REFUSAL[reason] or NoticeConfig.Text.GiftFailed, { icon = item and item.image or IconConfig.GIFT })
			end
		elseif action == "gifted" and type(extra) == "table" then
			local item = ItemConfig.get(extra.itemId)
			-- `ambient`: somebody ELSE's action, landing on a clock this player is not watching. It waits
			-- in the backpack either way, so a race is not the moment to interrupt for it.
			Notice.ok(NoticeConfig.fill(NoticeConfig.Say.GiftReceived, { who = extra.from, item = if item then item.name else "an item" }), { icon = item and item.image or IconConfig.GIFT, ambient = true })
			UiSound.play(UiSound.OPEN, 0.5)
		end
	end)

	-- The Robux half. These signals had no listener at all, so a gift that the server refused (no
	-- product for that item, regional price level, one already in flight) failed in silence.
	--
	-- Held for promptSettle, like every other Robux payoff: the receipt lands while Roblox's own
	-- purchase dialog may still be covering the screen, and a toast fired under it has expired by the
	-- time the player can see it.
	Monetization.OnGiftSent:Connect(function(recipientName, itemName)
		task.delay(Monetization.promptSettle(), function()
			Notice.ok(NoticeConfig.fill(NoticeConfig.Say.GiftSent, { item = itemName, who = recipientName }), { icon = IconConfig.GIFT })
		end)
	end)
	Monetization.OnGiftReceived:Connect(function(gifterName, _itemType, itemName)
		Notice.ok(NoticeConfig.fill(NoticeConfig.Say.GiftReceived, { who = gifterName, item = itemName }), { icon = IconConfig.GIFT, ambient = true })
		UiSound.play(UiSound.OPEN, 0.5)
	end)
	-- Only ever "Purchase cancelled" — the player closed the Robux dialog. RED: the gift did not happen,
	-- and the colour is what says so at a glance.
	Monetization.OnGiftFailed:Connect(function(recipientName, itemName, reason)
		Log.print(`[GiftPicker] gift of {itemName} to {recipientName} failed: {reason}`)
		task.delay(Monetization.promptSettle(), function()
			Notice.fail(NoticeConfig.fill(NoticeConfig.Say.GiftCancelled, { who = recipientName }), { icon = IconConfig.GIFT })
		end)
	end)
	-- Unlike the inventory path above, this `reason` IS a sentence written for the player ("X already
	-- owns that", the regional-pricing refusal). Saying it beats a generic "can't be sent" that leaves
	-- them pressing the same dead button.
	Monetization.OnGiftValidationFailed:Connect(function(itemName, reason)
		Log.print(`[GiftPicker] can't gift {itemName}: {reason}`)
		Notice.fail(reason or NoticeConfig.Text.CantGiftThat, { icon = IconConfig.GIFT })
	end)
end

return GiftPickerController
