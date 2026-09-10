--!nonstrict
--@title: StreakRecoverController
--[[@description:
	The "You lost your win streak" offer: the authored StarterGui.ModalUI.RecoverStreak modal, opened
	once when the player lands back in the lobby with a `LostStreak` on their profile. The button
	charges the Volts rung PriceConfig.StreakRecover says the server will ask (StreakRecoverService),
	and BuyRobux next to it buys the same rung for Robux; closing it declines, but the offer itself
	stands until it is bought or the streak is rebuilt.

	The LobbyHUD.Main.Streak badge is the way BACK to that offer, which otherwise has none — close the
	modal and the streak was gone for good. It shows ONLY while a recovery is really on the table,
	wears the count that was lost, and reopens this modal when clicked. It also grows in steps with
	the size of that streak (SIZE_TIERS): losing 40 should not look like losing 3.

	Layout lives in Studio; this fills the streak number + price and wires the buttons.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local Zones = require(Shared.Zones)
local PriceConfig = require(ReplicatedStorage.Config.PriceConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local Money = require(SharedUI:WaitForChild("Money"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local Transitions = require(SharedUI:WaitForChild("Transitions"))

local StreakRecoverController = {}

local MENU_ID = "StreakRecover"

-- Same layer plan as ItemDetail: the scrim dims the lobby chrome, the card sits on it.
local SCRIM_Z, CARD_Z = 45, 46
local SCRIM_COLOR = Color3.fromRGB(8, 9, 14)
local SCRIM_ALPHA = 0.45

-- The offer must not land on top of the win screen's exit — it waits for the lobby, then breathes.
local OFFER_DELAY = 1

-- HOW MUCH BIGGER A BIG LOSS LOOKS. Stepped, not continuous: a handful of sizes can be eyeballed
-- against the art and each step is a moment the player can actually notice crossing, where a smooth
-- ramp just drifts. Read top-down, so the first rung the streak clears wins.
local SIZE_TIERS = {
	{ from = 50, scale = 1.45 },
	{ from = 25, scale = 1.28 },
	{ from = 10, scale = 1.14 },
}

local function tierScale(streak: number): number
	for _, tier in SIZE_TIERS do
		if streak >= tier.from then
			return tier.scale
		end
	end
	return 1
end

local player = Players.LocalPlayer

local panel: Frame?
local scrim: Frame?
local streakLabel: TextLabel?
local priceLabel: TextLabel?
local robuxButton: GuiObject?
local robuxLabel: TextLabel?

-- The LobbyHUD badge. Held apart from the modal's own nodes because it binds on its own thread and
-- must survive the modal being missing entirely.
local badgeRoot: GuiObject?
local badgeScale: UIScale?

-- One offer per loss: raised when LostStreak lands, spent the moment the modal opens, so a garage
-- round trip (a fresh Lobby enter) cannot re-pop a card the player already closed.
local armed = false

local function ensureScrim(under: Instance): Frame
	local existing = under:FindFirstChild("StreakScrim")
	if existing and existing:IsA("Frame") then
		return existing
	end
	local f = Instance.new("Frame")
	f.Name = "StreakScrim"
	f.Size = UDim2.fromScale(1, 1)
	f.BackgroundColor3 = SCRIM_COLOR
	f.BackgroundTransparency = SCRIM_ALPHA
	f.BorderSizePixel = 0
	f.Visible = false
	f.ZIndex = SCRIM_Z
	f.Parent = under
	return f
end

local function lostStreak(): number
	return tonumber(DataController:Get("LostStreak")) or 0
end

local function rung(): number
	return tonumber(DataController:Get("StreakRecoverRung")) or 0
end

-- Both halves climb the SAME rung: the Robux price is the dashboard's (region + subscriber discount
-- already applied), and a rung with no product made hides the button rather than quoting nothing.
local function paintRobux()
	local button = robuxButton
	if not button then
		return
	end
	local price = Monetization.streakRobux(rung())
	button.Visible = price ~= nil
	if price and robuxLabel then
		robuxLabel.Text = Money.robuxSpaced(price)
	end
end

local function refresh()
	if streakLabel then
		streakLabel.Text = tostring(lostStreak())
	end
	if priceLabel then
		priceLabel.Text = Money.comma(PriceConfig.streakRecoverCost(rung()))
	end
	paintRobux()
end

-- WHAT THE BADGE IS WORTH, and 0 when there is nothing to sell. Mirrors StreakRecoverService's own
-- gate (`lost <= current` is refused): win again before recovering and the dead streak is worth less
-- than the live one, so the button would be refused on press. A badge that opens a panel the server
-- will not honour is worse than no badge.
local function recoverable(): number
	local lost = lostStreak()
	local current = tonumber(DataController:Get("WinStreak")) or 0
	return if lost > current then lost else 0
end

local function paintBadge()
	local root = badgeRoot
	if not root then
		return
	end
	local lost = recoverable()
	-- Down for the whole matchmaking focus, the same one that takes PLAY and the hotbar: standing on a
	-- pad is a state the lobby chrome clears for, and a badge that opens a modal over it is a way back
	-- into the lobby from a screen that is no longer offering one.
	root.Visible = lost > 0 and not UI.contextActive("matchmaking")
	if lost <= 0 then
		return -- leave the size alone; it is re-set on the way back in
	end
	if badgeScale then
		badgeScale.Scale = tierScale(lost)
	end
end

-- The badge is authored as pure art with no button in it, so the click target is built here — same
-- shape as ensureScrim. Full-bleed and transparent, one ZIndex above the circle it covers (the
-- ScreenGui is Sibling-scoped, so a direct child of the badge only has to clear its siblings).
local function ensureHit(badge: GuiObject, over: GuiObject): TextButton
	local existing = badge:FindFirstChild("RecoverHit")
	if existing and existing:IsA("TextButton") then
		return existing
	end
	local hit = Instance.new("TextButton")
	hit.Name = "RecoverHit"
	hit.Size = UDim2.fromScale(1, 1)
	hit.BackgroundTransparency = 1
	hit.AutoButtonColor = false
	hit.Text = ""
	hit.ZIndex = over.ZIndex + 1
	hit.Parent = badge
	return hit
end

local function ensureScale(inst: GuiObject): UIScale
	local existing = inst:FindFirstChildOfClass("UIScale")
	if existing then
		return existing
	end
	local s = Instance.new("UIScale")
	s.Parent = inst
	return s
end

-- Reads the replica rather than the WinStreak attribute the count used to ride: LostStreak is profile
-- data with no public attribute behind it, so there is no version of this that works before
-- DataController is ready. The badge simply stays down until it is.
local function bindHudBadge()
	local hud = UI.wait("LobbyHUD", 10)
	local badge = hud and hud:FindFirstChild("Streak", true)
	local circle = badge and badge:FindFirstChild("MainCircle")
	local title = circle and circle:FindFirstChild("Title")
	if not (badge and badge:IsA("GuiObject") and circle and circle:IsA("GuiObject")
		and title and title:IsA("TextLabel")) then
		warn("[StreakRecover] LobbyHUD.Main.Streak badge missing; the recover shortcut is not shown")
		return
	end
	badgeRoot = badge
	-- The TIER scale rides the circle; the hover/press scale rides the badge (UIAnim owns that one).
	-- Roblox honours one UIScale per object, so the two must not share a node or the hover would
	-- stamp on the tier every time the pointer left.
	badgeScale = ensureScale(circle :: GuiObject)
	badge.Visible = false -- the art ships visible; nothing is recoverable until the profile says so

	local hit = ensureHit(badge, circle :: GuiObject)
	UIAnim.bindButton(hit, { target = badge })
	hit.Activated:Connect(function()
		UiSound.play(UiSound.OPEN, 0.45)
		MenuManager.open(MENU_ID)
	end)

	-- Its own OnReady, not the modal's: this must still light up on a board whose RecoverStreak frame
	-- failed to bind, and OnReady is per-caller.
	UI.onChanged(paintBadge)

	DataController:OnReady(function()
		DataController:OnChange("LostStreak", paintBadge)
		DataController:OnChange("WinStreak", paintBadge)
		paintBadge()
	end)
end

local function offer()
	if not (armed and panel) then
		return
	end
	armed = false
	task.delay(OFFER_DELAY, function()
		if lostStreak() > 0 and player:GetAttribute(Zones.ATTR) == Zones.Zone.Lobby then
			MenuManager.open(MENU_ID)
		end
	end)
end

local FAIL_TEXT = {
	["not-enough-volts"] = "Not enough Volts",
	["nothing-to-recover"] = "Nothing to recover",
	-- The receipt landed after the streak was already back: the Robux came home as Volts.
	["refunded"] = "Streak already back; paid back in Volts",
}

-- Held for promptSettle: a Robux receipt lands while Roblox's own dialog may still be covering the
-- screen, and a toast fired under it has expired by the time the player can see it. 0 on the Volts
-- path, where no prompt was opened.
local function onResult(ok: boolean, reason: any)
	task.delay(Monetization.promptSettle(), function()
		if ok then
			Notice.ok("Streak recovered!")
			MenuManager.close(MENU_ID)
		else
			Notice.fail(FAIL_TEXT[reason] or "Could not recover your streak")
		end
	end)
end

function StreakRecoverController:Init()
	local found = UI.wait("RecoverStreak", 10)
	if not (found and found:IsA("Frame")) then
		warn("[StreakRecover] ModalUI.RecoverStreak missing; the streak offer is disabled")
		return
	end
	panel = found :: Frame
	panel.Visible = false
	panel.ZIndex = CARD_Z
	scrim = ensureScrim(panel.Parent :: Instance)

	local iconHolder = panel:FindFirstChild("IconHolder")
	streakLabel = if iconHolder then iconHolder:FindFirstChild("Level") :: TextLabel? else nil
	local buttons = panel:FindFirstChild("ButtonsHolder")
	local buy = buttons and buttons:FindFirstChild("BuyTier3")
	priceLabel = if buy then buy:FindFirstChild("Price") :: TextLabel? else nil

	-- The clone kept GiftingFrame's empty drop-table box; there is nothing to fill it with here.
	local contents = panel:FindFirstChild("Contents")
	if contents and contents:IsA("GuiObject") then
		contents.Visible = false
	end

	if buy and buy:IsA("GuiButton") then
		UIAnim.bindButton(buy)
		buy.Activated:Connect(function()
			UiSound.play(UiSound.TICK, 0.3, 1.35)
			Network:FireServer("StreakRecoverRequest")
		end)
	else
		warn("[StreakRecover] RecoverStreak.ButtonsHolder.BuyTier3 missing; the offer cannot be bought")
	end

	local robux = buttons and buttons:FindFirstChild("BuyRobux")
	if robux and robux:IsA("GuiButton") then
		robuxButton = robux
		robuxLabel = robux:FindFirstChild("Title") :: TextLabel?
		robux.Visible = false -- the art ships visible; nothing is priced until the storefront lands
		UIAnim.bindButton(robux)
		robux.Activated:Connect(function()
			UiSound.play(UiSound.TICK, 0.3, 1.35)
			Monetization.expectPrompt()
			Network:FireServer("StreakRecoverRequest", "robux")
		end)
		Monetization.onStorefront(paintRobux)
	end

	local exit = panel:FindFirstChild("ExitButton")
	if exit and exit:IsA("GuiButton") then
		UIAnim.bindButton(exit)
		exit.Activated:Connect(function()
			MenuManager.close(MENU_ID)
		end)
	end

	MenuManager.register(MENU_ID, {
		roots = { panel :: Instance, scrim :: Instance },
		modal = true,
		layered = true,
		freeze = false,
		setOpen = function(on)
			local p = panel
			if not p then
				return
			end
			if on then
				refresh()
				if scrim then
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
					end
				end)
			end
		end,
	})
end

function StreakRecoverController:Start()
	-- Off the Start thread: UI.wait can ride out LobbyHUD still replicating, and the badge is
	-- independent of the modal, so a missing RecoverStreak frame must not take it down.
	task.spawn(bindHudBadge)
	if not panel then
		return
	end

	Network.onClient("StreakRecoverResult", onResult)

	DataController:OnReady(function()
		DataController:OnChange("LostStreak", function(new)
			local lost = tonumber(new) or 0
			armed = lost > 0
			if lost <= 0 and MenuManager.isOpen(MENU_ID) then
				MenuManager.close(MENU_ID) -- recovered (the toast already said so) or spent by a new race
			else
				refresh()
			end
		end)
		DataController:OnChange("StreakRecoverRung", refresh)
		-- A fresh loss with an older, bigger streak still parked leaves LostStreak untouched, so the
		-- offer has to be re-armed off the streak that just died instead.
		DataController:OnChange("WinStreak", function(new)
			if (tonumber(new) or 0) == 0 and lostStreak() > 0 then
				armed = true
			end
		end)
		-- A rejoin can land with the offer already on the profile; the Lobby enter below never fires
		-- for the zone we boot into. Only while the loss is still the last thing that happened, though:
		-- the offer now outlives the race that made it, and popping it on every join would be nagging.
		if lostStreak() > 0 and (tonumber(DataController:Get("WinStreak")) or 0) == 0 then
			armed = true
			offer()
		end
	end)

	Transitions.register("StreakRecover", {
		zones = { Transitions.Zone.Lobby },
		enter = offer,
	})
end

return StreakRecoverController
