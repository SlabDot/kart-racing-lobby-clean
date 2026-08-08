--!nonstrict
--@title: TasksPanelController
--[[@description:
	Drives the authored StarterGui.Tasks QUESTS panel: a detailed pop-up over the always-on
	LobbyHUD task strip. Fills the authored Quest1..N rows (Quest1 is cloned for any slot a bigger
	set needs) from the replicated Quests profile + QuestConfig: glyph + objective, the bar and its
	Progress readout, the Volts payout, and the green tick once it's claimed. Registered with MenuManager as "Quests" in the "panel" group, so it
	opens/closes through there (hotbar button, the X close key, or any sibling panel opening). Quests auto-claim
	server-side (QuestService), so there is no claim action — the QuestsList "Button" is hidden. A
	missing authored node disables the panel gracefully.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local QuestConfig = require(Config.QuestConfig)
local IconConfig = require(Config.IconConfig)
local ItemStatsConfig = require(Config.ItemStatsConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local HudScale = require(SharedUI:WaitForChild("HudScale"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local UI = require(SharedUI:WaitForChild("UI"))
local DataController = require(Controllers:WaitForChild("DataController"))

local TasksPanelController = {}

local main: Frame? -- LobbyUI.QuestsPanel
local questList: Instance?
local questTemplate: Frame? -- a detached copy of Quest1, cloned only for slots the art doesn't have
local open = false

local function pathTo(root: Instance?, ...): any
	local node: any = root
	for _, name in { ... } do
		if not node then
			return nil
		end
		node = node:FindFirstChild(name)
	end
	return node
end

local function setText(label: TextLabel?, text: string)
	if label then
		label.Text = text
	end
end

local function fillNode(row: Instance): GuiObject?
	local fill = pathTo(row, "Bar", "Fill")
	return if fill and fill:IsA("GuiObject") then fill :: GuiObject else nil
end

-- The green tick authored onto the bar, which ships VISIBLE: a fresh quest read as already done.
local function tickNode(row: Instance): ImageLabel?
	local icon = pathTo(row, "Bar", "Icon")
	return if icon and icon:IsA("ImageLabel") then icon :: ImageLabel else nil
end

local function setFill(fill: GuiObject, pct: number, animate: boolean?)
	if animate then
		UIAnim.fillBar(fill, pct)
	else
		fill.Size = UDim2.new(pct, 0, fill.Size.Y.Scale, fill.Size.Y.Offset)
		fill.Position = UDim2.new(pct / 2, 0, fill.Position.Y.Scale, fill.Position.Y.Offset)
	end
end

local function questRow(index: number): Frame?
	if not (questList and questTemplate) then
		return nil
	end
	local existing = questList:FindFirstChild("Quest" .. index)
	if existing and existing:IsA("Frame") then
		return existing
	end
	local clone = questTemplate:Clone()
	clone.Name = "Quest" .. index -- the list sorts by NAME, not LayoutOrder
	clone.LayoutOrder = index
	clone.Visible = true
	clone.Parent = questList
	return clone
end

-- Quests auto-claim server-side, so "claimed" arrives as a data change rather than a button press.
-- Remembering what was already claimed is the only way to tell a genuine completion from a repaint.
local claimedSeen: { [string]: boolean } = {}

local function paint(animate: boolean?)
	if not questList then
		return
	end
	local quests = DataController:Get("Quests")
	local set = if type(quests) == "table" and type(quests.Set) == "table" then quests.Set else {}
	local progress = if type(quests) == "table" and type(quests.Progress) == "table" then quests.Progress else {}
	local claimed = if type(quests) == "table" and type(quests.Claimed) == "table" then quests.Claimed else {}

	for i, id in set do
		local quest = QuestConfig.get(id)
		local row = questRow(i)
		if not (quest and row) then
			continue
		end
		row.Visible = true
		local isClaimed = claimed[id] == true
		local have = if isClaimed then quest.target else math.min(quest.target, tonumber(progress[id]) or 0)
		local pct = if quest.target > 0 then have / quest.target else 0

		-- The name ("Lap Hound") says nothing about what to do, and the row has one text slot; the
		-- quest's own glyph rides in front of it since there is no icon slot to put it in.
		setText(pathTo(row, "Title", "Title"), `{quest.icon} {quest.desc}`)

		local fill = fillNode(row)
		if fill then
			setFill(fill, pct, animate)
		end
		-- Both sit dead-centre on the bar, so they take turns: the count while there's counting left to
		-- do, the tick once there isn't.
		local count = pathTo(row, "Bar", "Progress")
		if count then
			setText(count, `{have}/{quest.target}`)
			count.Visible = not isClaimed
		end
		-- Claimed reads the same here as on the always-on strip: its Finished plate, cloned onto the
		-- row. The bar's own tick is the fallback for a row that doesn't carry one.
		local done = row:FindFirstChild("Finished")
		if done and done:IsA("GuiObject") then
			done.Visible = isClaimed
		end
		local tick = tickNode(row)
		if tick then
			tick.Visible = isClaimed and not done
		end

		-- Always the payout, never a "✓" -- the tick above already says claimed, and a row that
		-- swaps its reward for a symbol stops telling you what the day's set is worth. The bolt comes
		-- from the config so a currency re-skin is one line rather than a hunt through the art.
		setText(pathTo(row, "Reward", "Title"), ItemStatsConfig.format("count", quest.volts))
		local bolt = pathTo(row, "Reward", "Main", "Bolt")
		if bolt and bolt:IsA("ImageLabel") then
			bolt.Image = IconConfig.VOLTS
		end

		-- Celebrate the flip, not the state: only when a quest becomes claimed while we are watching.
		-- The Reward chip is absolutely positioned INSIDE the card, so punching it cannot reflow the list
		-- the way punching the card itself would.
		if isClaimed and not claimedSeen[id] then
			if animate then
				local reward = row:FindFirstChild("Reward")
				if reward and reward:IsA("GuiObject") then
					UIAnim.punch(reward, 1.45)
					UIAnim.flash(reward, Color3.fromRGB(255, 214, 110))
				end
				local stamp = done or tick
				if stamp then
					UIAnim.punch(stamp, 1.5)
				end
				-- No sound here: the always-on task strip owns the completion cue and this panel sits on
				-- top of it, so playing it again just doubles the same hit.
			end
		end
		claimedSeen[id] = isClaimed
	end

	-- Hide any authored slot past today's quest count.
	for _, child in questList:GetChildren() do
		if child:IsA("Frame") and child.Name:match("^Quest(%d+)$") then
			local n = tonumber(child.Name:match("%d+"))
			if n and n > #set then
				child.Visible = false
			end
		end
	end
end

-- The visible quest rows, top-to-bottom (LayoutOrder is what the UIListLayout stacks by).
local function visibleRows(): { GuiObject }
	local rows: { GuiObject } = {}
	if questList then
		for _, child in questList:GetChildren() do
			if child:IsA("Frame") and child.Visible and child.Name:match("^Quest%d+$") then
				table.insert(rows, child)
			end
		end
		table.sort(rows, function(a, b)
			return a.LayoutOrder < b.LayoutOrder
		end)
	end
	return rows
end

-- riseIn/sinkOut own Visible, so sharing the LobbyUI ScreenGui leaves nothing else to toggle.
local function show()
	if not main then
		return
	end
	open = true
	paint(false) -- text + final state, no motion
	local rows = visibleRows()
	-- Zero the bars BEFORE the animated pass. paint(false) already put them at their target, so the
	-- paint(true) that followed sprang each bar to where it already was and nothing ever moved --
	-- the progress fill has never actually animated on open.
	for _, row in rows do
		local fill = fillNode(row)
		if fill then
			setFill(fill, 0, false)
		end
	end
	-- Rows FADE in, staggered. Not UIAnim.staggerIn: that scales each row, and these are UIListLayout
	-- children — every row scaling up shoved the ones below it, so the list squirmed while it opened.
	for i, row in rows do
		UIAnim.fadeTree(row, 1, 0)
		task.delay(0.045 * (i - 1), function()
			if row.Parent then
				UIAnim.fadeTree(row, 0, 0.15)
			end
		end)
	end
	-- Panel MOVES but does not fade: riseIn also fades its whole subtree, which is these same rows —
	-- two RenderStepped writers on one transparency, and the panel fade wins often enough to wash the
	-- stagger out. Slide + scale here, opacity owned by the rows above.
	main.Visible = true
	UIAnim.slideIn(main, Vector2.new(0, 26), { skipFade = true })
	UIAnim.punch(main, 0.95)
	paint(true) -- now the bars have somewhere to travel from
end

local function hide()
	if not open then
		return
	end
	open = false
	if main then
		UIAnim.sinkOut(main)
	end
end

function TasksPanelController:Init()
	local found = UI.wait("QuestsPanel", 10)
	if not (found and found:IsA("Frame")) then
		warn("[TasksPanel] LobbyUI.QuestsPanel missing; quests panel disabled")
		return
	end
	main = found :: Frame
	main.Visible = false
	HudScale.attach(main)

	questList = pathTo(main, "Bg", "Main", "QuestsList")
	if not questList then
		warn("[TasksPanel] QuestsList missing; quests panel disabled")
		main = nil
		return
	end
	local q1 = questList:FindFirstChild("Quest1")
	questTemplate = if q1 and q1:IsA("Frame") then (q1 :: Frame):Clone() else nil

	-- Quests auto-claim server-side; the QuestsList Button has no claim/nav target, so hide it.
	local claimBtn = pathTo(main, "Bg", "Main", "Button")
	if claimBtn and claimBtn:IsA("GuiObject") then
		claimBtn.Visible = false
	end

	-- "panel" group: opening any other panel closes this one (and X closes it).
	MenuManager.register("Quests", {
		group = "panel",
		roots = { main :: GuiObject },
		modal = true,
		freeze = false, -- a lobby overlay: keep walking while you read it
		setOpen = function(on)
			if on then
				show()
			else
				hide()
			end
		end,
	})
end

function TasksPanelController:Start()
	if not main then
		return
	end

	local exit = pathTo(main, "Header", "ExitButton", "Main") :: GuiButton?
	if exit then
		-- bindButton targets the whole ExitButton widget (Main is the hit overlay); tilt + light its
		-- Effects glow so the close button matches the hotbar's feel.
		local fx = pathTo(main, "Header", "ExitButton", "Effects")
		UIAnim.bindButton(exit, {
			wobble = 6,
			lights = if fx and fx:IsA("GuiObject") then { fx } else nil,
		})
		exit.Activated:Connect(function()
			MenuManager.close("Quests")
		end)
	else
		warn("[TasksPanel] ExitButton.Main missing; panel cannot be closed")
	end

	DataController:OnReady(function()
		if open then
			paint(true)
		end
		DataController:OnChange("Quests", function()
			if open then
				paint(true)
			end
		end)
	end)
end

return TasksPanelController
