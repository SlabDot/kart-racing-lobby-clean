--!nonstrict
--@title: StreakRecoverController
--[[@description:
	The "You lost your win streak" offer: the authored StarterGui.ModalUI.RecoverStreak modal, opened
	once when the player lands back in the lobby with a `LostStreak` on their profile. The button
	charges the Volts rung PriceConfig.StreakRecover says the server will ask (StreakRecoverService);
	closing it declines — the offer does not come back until the next lost streak.

	Also fills the LobbyHUD.Main.Streak badge (flame + count) from the WinStreak attribute; the badge
	hides at zero.

	Layout lives in Studio; this fills the streak number + price and wires the two buttons.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local Zones = require(Shared.Zones)
local PriceConfig = require(ReplicatedStorage.Config.PriceConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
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

local player = Players.LocalPlayer

local panel: Frame?
local scrim: Frame?
local streakLabel: TextLabel?
local priceLabel: TextLabel?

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
	f.Active = true
	f.Visible = false
	f.ZIndex = SCRIM_Z
	f.Parent = under
	return f
end

local function lostStreak(): number
	return tonumber(DataController:Get("LostStreak")) or 0
end

local function refresh()
	if streakLabel then
		streakLabel.Text = tostring(lostStreak())
	end
	if priceLabel then
		local done = tonumber(DataController:Get("StreakRecoveries")) or 0
		priceLabel.Text = Money.comma(PriceConfig.streakRecoverCost(done))
	end
end

-- The lobby badge only reads the WinStreak PUBLIC attribute, not the replica: the attribute is
-- published with the profile and updates with it, so the badge works before DataController is ready.
local function bindHudBadge()
	local hud = UI.wait("LobbyHUD", 10)
	local badge = hud and hud:FindFirstChild("Streak", true)
	local title = badge and badge:FindFirstChild("Title", true)
	if not (badge and badge:IsA("GuiObject") and title and title:IsA("TextLabel")) then
		warn("[StreakRecover] LobbyHUD.Main.Streak badge missing; the streak count is not shown")
		return
	end
	local function paint()
		local streak = tonumber(player:GetAttribute("WinStreak")) or 0
		title.Text = tostring(streak)
		badge.Visible = streak > 0
	end
	player:GetAttributeChangedSignal("WinStreak"):Connect(paint)
	paint()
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
}

local function onResult(ok: boolean, reason: any)
	if ok then
		Notice.ok("Streak recovered!")
		MenuManager.close(MENU_ID)
	else
		Notice.fail(FAIL_TEXT[reason] or "Could not recover your streak")
	end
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
		DataController:OnChange("StreakRecoveries", refresh)
		-- A rejoin can land with the offer already on the profile; the Lobby enter below never fires
		-- for the zone we boot into.
		if lostStreak() > 0 then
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
