--@title: GiftPickerController
--[[@description: Who to gift to: the authored StarterGui.ModalUI.GiftPicker, one authored Slot per
	other player in this server (headshot + name). `Choose(title, onPick)` is the general form — the
	picker only asks WHO, and the caller decides what that means. Two callers today: an inventory item
	(Open, which fires ItemGiftRequest) and the stock shop's shelf ability (a Robux gift product).

	Owns the whole gifting story on the client — the picker, the sender's answer, and the notice the
	RECIPIENT gets, which has to arrive whether or not any panel is open. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local ItemConfig = require(Config.ItemConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local UI = require(SharedUI:WaitForChild("UI"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))

local GiftPickerController = {}

local MENU_ID = "GiftPicker"
local SLOT_STAGGER = 0.04

local REFUSAL = {
	["not-giftable"] = "That item can't be gifted",
	["none-owned"] = "You don't have one to give",
	["recipient-full"] = "They can't hold any more of those",
	["player-left"] = "They left the server",
	["not-yourself"] = "Pick someone else",
}

local player = Players.LocalPlayer

local panel: Frame?
local list: ScrollingFrame?
local template: ImageButton?
local titleLabel: TextLabel?

local pending: { title: string, pick: (Player) -> () }? -- what the pick is FOR; nil while closed

local function setText(node: Instance?, value: string)
	if not node then
		return
	end
	if node:IsA("TextLabel") then
		(node :: TextLabel).Text = value
	end
	for _, child in node:GetDescendants() do
		if child:IsA("TextLabel") then
			child.Text = value
		end
	end
end

local function headshot(image: ImageLabel, userId: number)
	task.spawn(function()
		local ok, content = pcall(function()
			return Players:GetUserThumbnailAsync(userId, Enum.ThumbnailType.HeadShot, Enum.ThumbnailSize.Size150x150)
		end)
		if ok and type(content) == "string" and image.Parent then
			image.Image = content
		end
	end)
end

local function others(): { Player }
	local out: { Player } = {}
	for _, p in Players:GetPlayers() do
		if p ~= player then
			table.insert(out, p)
		end
	end
	table.sort(out, function(a, b)
		return a.DisplayName:lower() < b.DisplayName:lower()
	end)
	return out
end

local function fill()
	if not (list and template) then
		return
	end
	for _, child in list:GetChildren() do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end
	for i, other in others() do
		local slot = (template :: ImageButton):Clone()
		slot.Name = "Slot"
		slot.Visible = true
		slot.LayoutOrder = i
		setText(slot:FindFirstChild("Txt[Shadow]"), other.DisplayName)
		local head = slot:FindFirstChild("Head")
		if head and head:IsA("ImageLabel") then
			headshot(head, other.UserId)
		end
		UIAnim.bindButton(slot)
		local userId = other.UserId
		slot.Activated:Connect(function()
			local job = pending
			if not job then
				return
			end
			-- Resolved at press time, not at fill time: the roster refresh is a repaint, and a slot
			-- clicked in the same frame someone left would otherwise hand over a stale Player.
			local target = Players:GetPlayerByUserId(userId)
			if not target then
				return Notice.flash(REFUSAL["player-left"])
			end
			UiSound.play(UiSound.TICK, 0.3, 1.35)
			MenuManager.close(MENU_ID)
			job.pick(target)
		end)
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

-- Ask who, then hand the chosen player to `onPick`. The picker knows nothing about what is being
-- given — an inventory item and a Robux gift product both end here.
function GiftPickerController.Choose(title: string, onPick: (Player) -> ())
	if not panel then
		return
	end
	if #others() == 0 then
		return Notice.flash("Nobody else is in this server yet")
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
	GiftPickerController.Choose(`Gift {item.name}`, function(target)
		Network:FireServer("ItemGiftRequest", itemId, target.UserId)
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

	local scroll = panel:FindFirstChild("List")
	local slot = scroll and scroll:FindFirstChild("Slot")
	if not (scroll and scroll:IsA("ScrollingFrame") and slot and slot:IsA("ImageButton")) then
		warn("[GiftPicker] layout incomplete (List.Slot); gifting is disabled")
		panel = nil
		return
	end
	list = scroll :: ScrollingFrame
	template = (slot :: ImageButton):Clone()
	slot:Destroy()

	titleLabel = panel:FindFirstChild("GifterName") :: TextLabel?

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
		modal = true,
		freeze = false,
		setOpen = function(on)
			local p = panel
			if not p then
				return
			end
			if on then
				fill()
				p.Visible = true
				UIAnim.riseIn(p)
				UiSound.play(UiSound.OPEN, 0.5)
			else
				UIAnim.sinkOut(p, nil, function()
					if not MenuManager.isOpen(MENU_ID) then
						p.Visible = false
						pending = nil
					end
				end)
				UiSound.play(UiSound.CLOSE, 0.5)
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

	Network.OnClientEvent("InventoryResult"):Connect(function(action, ok, reason, extra)
		if action == "gift" then
			local item = if type(extra) == "table" then ItemConfig.get(extra.itemId) else nil
			if ok then
				Notice.flash(`Sent {if item then item.name else "it"} to {extra.to}`)
			else
				Notice.flash(REFUSAL[reason] or `Gift failed ({tostring(reason)})`)
			end
		elseif action == "gifted" and type(extra) == "table" then
			local item = ItemConfig.get(extra.itemId)
			Notice.flash(`{extra.from} gifted you {if item then item.name else "an item"}!`)
			UiSound.play(UiSound.OPEN, 0.5)
		end
	end)

	-- The Robux half. These signals had no listener at all, so a gift that the server refused (no gift
	-- product for that item, regional price level, one already in flight) failed in silence.
	Monetization.OnGiftSent:Connect(function(recipientName, itemName)
		Notice.flash(`Sent {itemName} to {recipientName}`)
	end)
	Monetization.OnGiftReceived:Connect(function(gifterName, _itemType, itemName)
		Notice.flash(`{gifterName} gifted you {itemName}!`)
		UiSound.play(UiSound.OPEN, 0.5)
	end)
	Monetization.OnGiftFailed:Connect(function(recipientName, itemName, reason)
		Notice.flash(`Gift of {itemName} to {recipientName} failed: {reason}`)
	end)
	Monetization.OnGiftValidationFailed:Connect(function(itemName, reason)
		Notice.flash(`Can't gift {itemName}: {reason}`)
	end)
end

return GiftPickerController
