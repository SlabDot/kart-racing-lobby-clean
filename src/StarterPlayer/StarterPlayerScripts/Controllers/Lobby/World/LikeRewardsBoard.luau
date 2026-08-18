--!strict
--@title: LikeRewardsBoard
--[[@description:
	The lobby TV (Workspace.Lobby.TvRewards) and the LikeRewards SurfaceGui adorned to its Screen: press
	Claim to be walked through joining the group and liking the game, once, for 50 Volts and two Basic
	Skin Wheels.

	Every decision belongs to SocialRewardService -- this presses, opens the group page when told to, and
	toasts whatever came back. The "Error!" beat is a real server answer rather than a client-side
	counter, so it survives a rejoin and cannot be skipped by pressing twice quickly.
]]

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
	if not fresh(result.state) then
		return
	end

	UiSound.play(UiSound.DENIED, 0.35)
	if result.state == Config.State.Group then
		Notice.fail(NoticeConfig.Text.JoinGroup, { icon = IconConfig.GIFT })
		-- Not every platform has the in-experience browser, and there is nothing to fall back to: the
		-- toast above already said what to do.
		pcall(function()
			GuiService:OpenBrowserWindow(Config.groupUrl())
		end)
	elseif result.state == Config.State.Like then
		Notice.fail(NoticeConfig.Text.LikeFirst, { icon = IconConfig.GIFT })
	elseif result.state == Config.State.Claimed then
		Notice.fail(NoticeConfig.Text.AlreadyClaimed, { icon = IconConfig.GIFT })
	else
		Notice.fail(NoticeConfig.Text.ClaimFailed, { icon = IconConfig.HOURGLASS })
	end
end

local function press()
	if done or busy or WorldPanelInput.blocked() then
		return
	end
	busy = true
	UiSound.play(UiSound.TICK, 0.3, 1.35)

	task.spawn(function()
		local ok, result = pcall(function()
			return Network:InvokeServer(Config.Remote)
		end)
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
	button.Activated:Connect(press)
	PlayerData.onSocialRewardChanged(paint)
	wired = true
	return true
end

-- Re-armed rather than resolved once: driving far enough away streams the screen out, and the part
-- that comes back is a NEW instance -- both the Adornee and the input registration point at the old
-- one until they are pointed at this one.
local function watch()
	task.spawn(function()
		for _ = 1, BIND_TRIES do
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
			task.wait(1)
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
