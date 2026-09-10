--!strict
--@title: PlayerInfoPanel
--[[@description:
	The card that opens beside the leaderboard when a row is clicked: the authored
	StarterGui.Leaderboard.PlayerInfo, showing that player's headshot + name and the things you can do
	to them (challenge, party invite, friend request, profile, avatar, gift, block). Bound and driven by
	LeaderboardController — it is part of the board's ScreenGui, so it goes wherever the board goes. ]]

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local StarterGui = game:GetService("StarterGui")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local UIAnim = Import("UIAnim")
local UiSound = Import("UiSound")
local DisplayName = Import("Scripts/DisplayName")
local PlayerThumb = Import("Scripts/PlayerThumb")
local Zones = Import("Scripts/Zones")
local Network = Import("Scripts/Network")
local PlayerProfileController = Import("PlayerProfileController")
local StockShopController = Import("StockShopController")

local PlayerInfoPanel = {}

local me = Players.LocalPlayer

local panel: Frame?
local avatar: ImageLabel?
local nameLabel: TextLabel?
local userLabel: TextLabel?
local viewed: Player? = nil
local zoneConn: RBXScriptConnection? = nil

-- Whoever closes the card also has to release the row it lit up, so the board hands us a callback
-- rather than this module reaching back into it.
local onClosed: (() -> ())? = nil

-- Anything that needs them here and now: no self-actions, and nobody who has left or driven off.
local function present(p: Player?): boolean
	if not (p and p.Parent and p ~= me) then
		return false
	end
	local zone = (p :: Player):GetAttribute(Zones.ATTR)
	return type(zone) ~= "string" or Zones.isLobbySide(zone)
end

local function closeBoardFor(action: () -> ())
	PlayerInfoPanel.hide()
	action()
end

-- Roblox's own prompts refuse anyone without a real account, and a Studio test player ("Player1", a
-- negative UserId) is exactly that: SetCore throws inside CoreGui where no pcall of ours can catch it,
-- and InspectPlayerFromUserId logs an invalid-userId error. The rows that need one hide instead.
local function hasAccount(p: Player?): boolean
	return p ~= nil and (p :: Player).UserId > 0
end

-- `lobby` needs them standing in the lobby with us; `mine` is one of the two that also make sense on
-- our own row; `account` is a Roblox prompt that only works on a real account. Everything else is
-- shown for any other player.
type Action = { name: string, lobby: boolean?, mine: boolean?, account: boolean?, run: (Player) -> () }

local ACTIONS: { Action } = {
	{
		-- No toast here: DuelController answers every challenge, "Challenge sent" included.
		name = "Challenge",
		lobby = true,
		run = function(p)
			Network:FireServer("DuelChallengeRequest", { targetUserId = p.UserId })
		end,
	},
	{
		-- No toast here either: PartyController answers every invite, refusals included, and this one
		-- said "Invite sent" over the top of a server that had just refused it.
		name = "InvteToParty", -- authored spelling; renaming it in Studio breaks the design, not this
		lobby = true,
		run = function(p)
			Network:FireServer("PartyInviteRequest", { targetUserId = p.UserId })
		end,
	},
	{
		name = "AddFriend",
		account = true,
		run = function(p)
			StarterGui:SetCore("PromptSendFriendRequest", p)
		end,
	},
	{
		name = "ViewProfile",
		mine = true,
		run = function(p)
			-- The profile card is an exclusive screen: it blanks the chrome this board is part of, so the
			-- board leaves under its own animation first rather than being blinked out from under us.
			closeBoardFor(function()
				PlayerProfileController.openUserId(p.UserId, p.DisplayName, p.Name)
			end)
		end,
	},
	{
		name = "ViewAvatar",
		mine = true,
		account = true,
		run = function(p)
			GuiService:InspectPlayerFromUserId(p.UserId)
		end,
	},
	{
		-- The recipient is already known, so the ability shelf opens as a gift shelf for them: the
		-- backpack only holds crates and consumables, which is not what someone means by "send them
		-- something" — and a player with an empty bag got a refusal instead of a shop.
		name = "SendGift",
		lobby = true,
		run = function(p)
			closeBoardFor(function()
				StockShopController.OpenForGift(p.UserId, p.DisplayName)
			end)
		end,
	},
	{
		name = "Block",
		account = true,
		run = function(p)
			StarterGui:SetCore("PromptBlockPlayer", p)
		end,
	},
}

-- The card slides out from under the board and leaves the way it came, rather than popping into being
-- beside it. Short travel on purpose: this is a card emerging, not a panel crossing the screen.
local EMERGE = 34
local CARD_IN = { 0.62, 5.2 }
local CARD_FROM = 0.94

-- Which side the board is on, measured rather than hardcoded, so moving the card in Studio can't leave
-- it flying the wrong way. Before it has ever been laid out, assume the board is to its right.
local function emergeOffset(): Vector2
	local card = panel
	if not card then
		return Vector2.new(EMERGE, 0)
	end
	local parent = card.Parent
	local board = if parent then parent:FindFirstChild("Main") else nil
	if board and board:IsA("GuiObject") and card.AbsoluteSize.X > 1 then
		local behind = if board.AbsolutePosition.X < card.AbsolutePosition.X then -EMERGE else EMERGE
		return Vector2.new(behind, 0)
	end
	return Vector2.new(EMERGE, 0)
end

local rows: { [string]: Frame } = {}

local function refreshRows()
	local p = viewed
	for _, action in ACTIONS do
		local row = rows[action.name]
		if row then
			local shown = if action.lobby then present(p) elseif action.mine then p ~= nil else p ~= nil and p ~= me
			row.Visible = shown and (not action.account or hasAccount(p))
		end
	end
end

local function bindRow(row: Frame, action: Action)
	local hit = row:FindFirstChild("TextButton")
	if not (hit and hit:IsA("GuiButton")) then
		warn(`[PlayerInfo] {action.name} has no TextButton; the action is dead`)
		return
	end
	-- No `lift`: the rows are UIListLayout children, which ignore Position outright.
	UIAnim.bindButton(hit, { target = row, hover = 1.05, press = 0.95 })
	hit.Activated:Connect(function()
		local p = viewed
		if not p or (action.lobby and not present(p)) then
			return
		end
		UiSound.play(UiSound.TICK, 0.5)
		action.run(p)
	end)
end

function PlayerInfoPanel.bind(frame: Frame, closed: (() -> ())?): boolean
	panel, onClosed = frame, closed
	local header = frame:FindFirstChild("Header")
	local holder = if header then header:FindFirstChild("PlayerHolder") else nil
	avatar = if holder then holder:FindFirstChild("Avatar") :: ImageLabel? else nil
	nameLabel = if header then header:FindFirstChild("PlayerName") :: TextLabel? else nil
	userLabel = if header then header:FindFirstChild("Username") :: TextLabel? else nil
	if not (avatar and nameLabel and userLabel) then
		warn("[PlayerInfo] Header.PlayerHolder.Avatar / PlayerName / Username missing; the card is disabled")
		panel = nil
		return false
	end

	table.clear(rows)
	local list = frame:FindFirstChild("Buttons")
	for _, action in ACTIONS do
		local row = if list then list:FindFirstChild(action.name) else nil
		if row and row:IsA("Frame") then
			rows[action.name] = row
			bindRow(row, action)
		else
			warn(`[PlayerInfo] Buttons.{action.name} missing; that action is unavailable`)
		end
	end

	frame.Visible = false
	return true
end

function PlayerInfoPanel.viewing(): Player?
	return viewed
end

function PlayerInfoPanel.show(p: Player)
	if not (panel and avatar and nameLabel and userLabel) then
		return
	end
	local swapping = viewed ~= nil and viewed ~= p
	viewed = p
	if zoneConn then
		zoneConn:Disconnect()
	end
	-- They can climb onto a kart or leave while the card is up; the actions go with them.
	zoneConn = p:GetAttributeChangedSignal(Zones.ATTR):Connect(refreshRows)
	PlayerThumb.set(avatar :: ImageLabel, p.UserId)
	DisplayName.fit(nameLabel)
	DisplayName.fit(userLabel)
	;(nameLabel :: TextLabel).Text = p.DisplayName
	;(userLabel :: TextLabel).Text = DisplayName.user(p.Name)
	refreshRows()
	local card = panel :: Frame
	if swapping then
		-- Already up for someone else: flying it out and back reads as the card leaving, when all that
		-- changed is who is in it.
		UIAnim.punch(card, 1.04)
	else
		card.Visible = true -- slideIn only moves; the last slideOut left it hidden
		UIAnim.slideIn(card, emergeOffset(), { preset = CARD_IN, scale = CARD_FROM })
	end
end

function PlayerInfoPanel.hide()
	if not (panel and viewed) then
		return
	end
	viewed = nil
	if zoneConn then
		zoneConn:Disconnect()
		zoneConn = nil
	end
	UIAnim.slideOut(panel :: Frame, emergeOffset())
	if onClosed then
		onClosed()
	end
end

function PlayerInfoPanel.toggle(p: Player)
	if viewed == p then
		PlayerInfoPanel.hide()
	else
		PlayerInfoPanel.show(p)
	end
end

return PlayerInfoPanel
