--!strict
--@title: LikeRewardsBoard
--[[@description:
	The lobby TV (Workspace.Lobby.TvRewards) and the LikeRewards SurfaceGui adorned to its Screen: press
	Claim to be walked through joining the group and liking the game, once, for 50 Volts and two Basic
	Skin Wheels.

	Every decision belongs to SocialRewardService -- this presses, raises Roblox's join sheet when told
	to, and toasts whatever came back. The "Error!" beat is a real server answer rather than a client-side
	counter, so it survives a rejoin and cannot be skipped by pressing twice quickly.
]]

local GroupService = game:GetService("GroupService")
local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Config = require(ReplicatedStorage.Config.SocialRewardConfig)
local NoticeConfig = require(ReplicatedStorage.Config.NoticeConfig)
local IconConfig = require(ReplicatedStorage.Config.IconConfig)
local ItemConfig = require(ReplicatedStorage.Config.ItemConfig)
local Network = require(ReplicatedStorage.Scripts.Network)

local Controllers = script:FindFirstAncestor("Controllers")
local Shared = Controllers:WaitForChild("Shared")
local Money = require(Shared:WaitForChild("Money"))
local Notice = require(Shared:WaitForChild("Notice"))
local StateArt = require(Shared:WaitForChild("StateArt"))
local UIAnim = require(Shared:WaitForChild("UIAnim"))
local UiSound = require(Shared:WaitForChild("UiSound"))
local WorldPanelInput = require(Shared:WaitForChild("WorldPanelInput"))
local PlayerData = require(Controllers:WaitForChild("DataController"):WaitForChild("PlayerData"))

local LikeRewardsBoard = {}

local GUI_NAME = "LikeRewards"
local TV_NAME = "TvRewards"
local SCREEN_NAME = "Screen"
local BIND_TRIES = 30
-- Cadence after the fast tries run out; the board is cosmetic, so a slow heartbeat is plenty.
local RETRY_SLOW = 10

local CLAIM_LABEL = "Claim"
local CLAIMED_LABEL = "Claimed"
-- The gradient pair the art ships, spelled separately from the words above: rewording the button must
-- not silently unhook its look.
local ART_LIVE, ART_DONE = "Claim", "Claimed"
local HOVER = 1.05
local PRESS = 0.94

local player = Players.LocalPlayer

local claim: GuiButton? = nil
local label: TextLabel? = nil
local busy = false
local done = false

-- The flow WANTS several presses (join, the like prompt, the payout) and toasts STACK rather than
-- replace, so every extra click left another card on screen saying the same thing. One card per
-- answer per window.
local REPEAT_GAP = 3
local lastState, lastStateAt = "", -math.huge

local function fresh(state: string): boolean
	local now = os.clock()
	local repeated = state == lastState and now - lastStateAt < REPEAT_GAP
	lastState, lastStateAt = state, now
	return not repeated
end

-- The button ships BOTH looks as named gradients on its plate AND its word, so "already claimed" is a
-- switch rather than a recolour. The grey is the garage's Equipped ramp: a reward you have taken is
-- the same state as a kart you are already wearing, and a second grey mixed here would read as a
-- different one.
local function paint(claimed: boolean)
	done = claimed
	if label then
		label.Text = if claimed then CLAIMED_LABEL else CLAIM_LABEL
	end
	StateArt.toggle(claim, not claimed, ART_LIVE, ART_DONE)
	-- A taken reward stops being a button: the only answer a press could still earn is a refusal.
	if claim then
		claim.Interactable = not claimed
	end
end

-- Named off the grant rather than written out, so retuning the reward retunes the toast with it. Says
-- what landed when it can name it, and falls back to the bare confirmation when the grant is empty --
-- a toast is one message, so there is no subtitle left for the list to sit on.
local function claimedLine(result: any): string
	local won: { string } = {}
	if (result.volts or 0) > 0 then
		table.insert(won, `{Money.volts(result.volts)} Volts`)
	end
	if (result.given or 0) > 0 then
		for itemId, qty in Config.Grant.items or {} do
			local item = ItemConfig.get(itemId)
			table.insert(won, `{qty} {item and item.name or itemId}`)
		end
	end
	return if #won > 0
		then NoticeConfig.fill(NoticeConfig.Say.Claimed, { what = table.concat(won, " + ") })
		else NoticeConfig.Text.RewardClaimed
end

local press: () -> ()

-- Membership the server cannot see YET: Player:IsInGroup answers from a cache that outlives the join
-- by up to a minute, so the presses that follow the sheet are spaced out and capped rather than
-- reopening a sheet that would only answer AlreadyMember again.
local SYNC_GAP = 3
local SYNC_TRIES = 4
local joinConfirmed = false
local syncTries = 0

local function retrySync()
	syncTries += 1
	if syncTries > SYNC_TRIES then
		Notice.fail(NoticeConfig.Text.GroupSyncing, { icon = IconConfig.HOURGLASS })
		return
	end
	task.wait(SYNC_GAP)
	lastState = ""
	press()
end

-- Roblox's own join sheet, in front of the game. The browser hop this replaces took a phone out of the
-- app to a login page most players never came back from, and it told us nothing -- the sheet answers
-- with the membership status, so the press that carries on the flow is ours to make rather than theirs
-- to remember.
local function joinFlow()
	local ok, status = pcall(function()
		return GroupService:PromptJoinAsync(Config.GroupId)
	end)

	if not ok then
		Notice.fail(NoticeConfig.Text.JoinGroup, { icon = IconConfig.GIFT })
		-- No sheet on this client, and the only thing left to point at is the page itself.
		pcall(function()
			GuiService:OpenBrowserWindow(Config.groupUrl())
		end)
		return
	end

	if status == Enum.GroupMembershipStatus.Joined or status == Enum.GroupMembershipStatus.AlreadyMember then
		joinConfirmed = true
		-- Clears the server's press cooldown, which an instant AlreadyMember would otherwise land inside.
		task.wait(Config.RateSeconds)
		lastState = ""
		press()
	elseif status == Enum.GroupMembershipStatus.JoinRequestPending then
		UiSound.play(UiSound.TICK, 0.3)
		Notice.ok(NoticeConfig.Text.GroupRequestSent, { icon = IconConfig.GIFT })
	else
		UiSound.play(UiSound.DENIED, 0.35)
		Notice.fail(NoticeConfig.Text.JoinGroup, { icon = IconConfig.GIFT })
	end
end

local function answer(result: any)
	if result.ok then
		UiSound.play(UiSound.REWARD, 0.6)
		Notice.ok(claimedLine(result), { icon = IconConfig.GIFT })
		paint(true)
		if claim then
			UIAnim.punch(claim, 1.16)
		end
		return
	end

	if result.state == Config.State.Claimed then
		paint(true)
	end
	local sinceLast = os.clock() - lastStateAt
	if not fresh(result.state) then
		return
	end

	if result.state == Config.State.Group then
		if joinConfirmed then
			retrySync()
		else
			joinFlow()
		end
		return
	end

	if result.state == Config.State.Like then
		UiSound.play(UiSound.DENIED, 0.35)
		Notice.fail(NoticeConfig.Text.LikeFirst, { icon = IconConfig.GIFT })
	elseif result.state == Config.State.Claimed then
		UiSound.play(UiSound.DENIED, 0.35)
		Notice.fail(NoticeConfig.Text.AlreadyClaimed, { icon = IconConfig.GIFT })
	elseif sinceLast >= REPEAT_GAP then
		-- Gated on the gap: a generic error right behind another card is the same click answered
		-- twice (the server's rate limit catching a quick second press), and the card already up
		-- said what happened.
		UiSound.play(UiSound.DENIED, 0.35)
		Notice.fail(NoticeConfig.Text.ClaimFailed, { icon = IconConfig.HOURGLASS })
	end
end

function press()
	if done or busy or WorldPanelInput.blocked() then
		return
	end
	busy = true
	UiSound.play(UiSound.TICK, 0.3, 1.35)

	task.spawn(function()
		local ok, result = Network.invoke(Config.Remote)
		busy = false
		if not ok or type(result) ~= "table" then
			if fresh("unreachable") then
				Notice.fail(NoticeConfig.Text.Unreachable, { icon = IconConfig.HOURGLASS })
			end
			return
		end
		answer(result)
	end)
end

-- The screen part streams while the GUI does not, and a re-streamed part is a NEW instance the copied
-- Adornee reference cannot point at -- so the part is found in the world and the Adornee re-pointed
-- rather than trusted.
local function screenPart(): BasePart?
	local scope: Instance = Workspace:FindFirstChild("Lobby") or Workspace
	local tv = scope:FindFirstChild(TV_NAME, true)
	local part = tv and tv:FindFirstChild(SCREEN_NAME)
	return if part and part:IsA("BasePart") then part :: BasePart else nil
end

-- The bezel art (Neon, ScreenOuterLine, the Beam) is authored a few hundredths of a stud IN FRONT of
-- the screen face and is wider than it, so the SurfaceGui's raycast hits decoration before the
-- canvas and every press dies there. Client-local, and redone on each re-bind because the parts that
-- stream back in are new.
local function clearShell(screen: BasePart)
	local tv = screen.Parent
	if not tv then
		return
	end
	for _, d in tv:GetDescendants() do
		if d ~= screen and d:IsA("BasePart") then
			d.CanQuery = false
		end
	end
end

local function findButton(gui: Instance): (GuiButton?, TextLabel?)
	local found: GuiButton? = nil
	for _, d in gui:GetDescendants() do
		if d.Name == "Claim" and d:IsA("GuiButton") then
			found = d :: GuiButton
			break
		end
	end
	local text = found and found:FindFirstChild("Title")
	return found, if text and text:IsA("TextLabel") then text :: TextLabel else nil
end

-- The button half, wired once. The GUI lives in PlayerGui and does not stream, so a second wiring
-- would only ever mean two Activated handlers on one press.
local wired = false
local warnedMissing = false

local function wireGui(gui: SurfaceGui): boolean
	if wired then
		return true
	end
	local button, text = findButton(gui)
	if not button then
		if not warnedMissing then
			warnedMissing = true
			warn("[LikeRewardsBoard] LikeRewards has no Claim button; the TV reward is unpressable")
		end
		return false
	end
	claim, label = button, text
	UIAnim.bindButton(button, { target = button, hover = HOVER, press = PRESS })
	button.Activated:Connect(function()
		syncTries = 0
		press()
	end)
	PlayerData.onSocialRewardChanged(paint)
	wired = true
	return true
end

-- Re-armed rather than resolved once: driving far enough away streams the screen out, and the part
-- that comes back is a NEW instance -- both the Adornee and the input registration point at the old
-- one until they are pointed at this one.
local function watch()
	task.spawn(function()
		local tries = 0
		while true do
			local pg = player:FindFirstChildOfClass("PlayerGui")
			local found = pg and pg:FindFirstChild(GUI_NAME, true)
			local gui = if found and found:IsA("SurfaceGui") then found :: SurfaceGui else nil
			local part = screenPart()
			if gui and part and wireGui(gui) then
				gui.Adornee = part
				clearShell(part)
				WorldPanelInput.register(part)
				local conn: RBXScriptConnection? = nil
				conn = part.AncestryChanged:Connect(function()
					if part:IsDescendantOf(Workspace) then
						return
					end
					if conn then
						conn:Disconnect()
					end
					watch()
				end)
				return
			end
			tries += 1
			-- The tries run fast for the first half minute, when a player arriving into the lobby is most
			-- likely to be near the TV, and then slowly FOREVER. Bounded, this gave up after 30s -- and
			-- someone who joined straight into a match or the tutorial is nowhere near the screen for far
			-- longer than that, so the board was dead for the rest of their session. The re-arm below only
			-- covers a screen we already bound once; this covers never having seen it.
			if tries >= BIND_TRIES and not Workspace:FindFirstChild("Lobby") then
				return -- no lobby in this place, so there is no TV coming
			end
			task.wait(if tries < BIND_TRIES then 1 else RETRY_SLOW)
		end
	end)
end

function LikeRewardsBoard:Init() end

function LikeRewardsBoard:Start()
	-- Off the lifecycle thread: the lobby streams in long after boot, and a match place has no TV at
	-- all -- the retry simply runs out there.
	watch()
end

return LikeRewardsBoard
