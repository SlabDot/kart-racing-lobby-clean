--@title: LobbyUIController
--[[@description: Drives the authored lobby UI: the always-on daily-task strip, the bottom hotbar
	(Shop / Backpack / Karts / Tasks), and the crate-open reveal. Reads the replicated
	Quests/Streak/Inventory profile via DataController. The layout lives in Studio; this only fills +
	wires it.

	Panels are MenuManager menus in the "panel" group — the hotbar just toggles them by id and the
	registry closes the siblings. Every panel self-registers in its own controller (Shop, Backpack,
	Quests, Garage), so the hotbar never has to know one exists before pressing it. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local NoticeConfig = require(Config.NoticeConfig)
local Network = require(Shared.Network)
local Format = require(Shared.Format)
local QuestConfig = require(Config.QuestConfig)
local CatalogKinds = require(Config.CatalogKinds)
local RarityConfig = require(Config.RarityConfig)
local IconConfig = require(Config.IconConfig)
local Log = require(Shared.Log)

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local InteractionController = require(Controllers.InteractionController)
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local UiSound = require(Controllers:WaitForChild("Shared"):WaitForChild("UiSound"))
local Notice = require(Controllers:WaitForChild("Shared"):WaitForChild("Notice"))
local Blur = require(Controllers:WaitForChild("Shared"):WaitForChild("Blur"))
local Transitions = require(Controllers:WaitForChild("Shared"):WaitForChild("Transitions"))
local MenuManager = require(Controllers:WaitForChild("Shared"):WaitForChild("MenuManager"))
local PadHint = require(Controllers:WaitForChild("Shared"):WaitForChild("PadHint"))
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))
local WheelReveal = require(Controllers:WaitForChild("Rewards"):WaitForChild("WheelReveal"))
local CurrencyHud = require(Controllers:WaitForChild("Lobby"):WaitForChild("Hud"):WaitForChild("CurrencyHudController"))

local LobbyUIController = {}

local player = Players.LocalPlayer

-- Why InventoryService refused, in words. Keys are its `reason` codes.
local INVENTORY_REFUSAL = NoticeConfig.Reason.Inventory

local revealLayer: ScreenGui -- top-most layer so crate rewards float above the shop/backpack panels
local tasksFrame: Frame
local hotbar: Frame

-- DAILY TASKS ---------------------------------------------------------------

-- The rows in layout order. Taken positionally rather than by name because the authored rows are
-- three copies of one template and all still carry the template's name — FindFirstChild("Task2")
-- resolves to nothing, and "Task1" hands back the same first row every time. Ties on LayoutOrder fall
-- back to child order, which is the same tie-break the UIListLayout above them uses (and table.sort
-- is not stable, so the comparator has to say it rather than leave it to chance).
local function taskRows(): { GuiObject }
	local holder = tasksFrame and tasksFrame:FindFirstChild("TaskHolder")
	if not holder then
		return {}
	end
	local rows: { GuiObject } = {}
	local seq: { [GuiObject]: number } = {}
	for _, child in holder:GetChildren() do
		if child:IsA("GuiObject") then
			table.insert(rows, child)
			seq[child] = #rows
		end
	end
	table.sort(rows, function(a, b)
		if a.LayoutOrder ~= b.LayoutOrder then
			return a.LayoutOrder < b.LayoutOrder
		end
		return seq[a] < seq[b]
	end)
	return rows
end

local function allTasksDone(): boolean
	local quests = DataController:Get("Quests")
	local set = if type(quests) == "table" and type(quests.Set) == "table" then quests.Set else {}
	local claimed = if type(quests) == "table" and type(quests.Claimed) == "table" then quests.Claimed else {}
	if #set == 0 then
		return false
	end
	for _, id in set do
		if not claimed[id] then
			return false
		end
	end
	return true
end

-- A finished set is a list of ticks with nothing left to do, so the strip leaves the screen until
-- tomorrow's roll. The celebration flags live up here because that send-off has to finish first.
local celebrating = false
local celebrationOwed = false

local function stripWanted(): boolean
	return not allTasksDone() or celebrating or celebrationOwed
end

-- Hides only: whether lobby chrome is up at all stays the UI policy's answer, so showing again is
-- refreshStrip re-running that pass — which then calls back into this to take it down if still finished.
local function enforceStripHidden()
	if tasksFrame and not stripWanted() then
		tasksFrame.Visible = false
	end
end

local function refreshStrip()
	UI.apply()
end

-- DAILY RESET ---------------------------------------------------------------

-- Quests roll on the UTC date, so the countdown is to the next UTC midnight — the same boundary
-- QuestService.rollDaily tests. The client only counts down; the fresh set arrives as a Quests change.
local function secondsToReset(): number
	local t = os.date("!*t")
	return 86400 - (t.hour * 3600 + t.min * 60 + t.sec)
end

local resetLabel: TextLabel?

-- Doubles as the "come back tomorrow" line: with nothing left to do, the same countdown is no longer
-- a deadline but the wait for the next set, and it says so.
local function paintReset()
	if not resetLabel then
		return
	end
	local left = secondsToReset()
	resetLabel.Text = string.format(
		"%s %02d:%02d:%02d",
		if allTasksDone() then "New tasks in" else "Resets in",
		left // 3600,
		left % 3600 // 60,
		left % 60
	)
end

local function startResetClock()
	local label = tasksFrame:FindFirstChild("Reset")
	if not (label and label:IsA("TextLabel")) then
		return
	end
	resetLabel = label
	task.spawn(function()
		while label.Parent do
			paintReset()
			task.wait(1)
		end
	end)
end

-- COLLAPSE ------------------------------------------------------------------

-- The strip slides off to the left until only the Close chip is left poking out, so the chip that
-- collapsed it is also the one that brings it back. "<" tucks away, ">" pulls back in.
local collapsed = false
local closeLabel: TextLabel?
local homePos: UDim2
local hiddenFraction = 0

local function collapsedPos(): UDim2
	return homePos - UDim2.fromOffset(math.floor(tasksFrame.AbsoluteSize.X * hiddenFraction), 0)
end

local function setCollapsed(on: boolean)
	collapsed = on
	if closeLabel then
		closeLabel.Text = if on then ">" else "<"
	end
	UIAnim.springTo(tasksFrame, { Position = if on then collapsedPos() else homePos })
end

-- ALL DONE ------------------------------------------------------------------

-- Finishing the last daily is the one moment the strip stops being furniture: it leaves its corner,
-- takes the middle of the screen at size to be looked at, then puts itself back. Fires once per set —
-- on the FLIP to all-done, so a rejoin with the day already finished doesn't replay it.
-- The tick colour, up here because the flourish below re-flashes the rows it is celebrating.
local DONE_GLOW = Color3.fromRGB(120, 226, 150)

local CELEBRATE = {
	TRAVEL = 1, -- fraction of the way to screen centre; 0.375 stops it 3/8 of the way across
	SCALE = 1.55,
	LEAD_IN = 0.75, -- lets the row cascade (ROW_STAGGER x3) finish before the strip takes off
	-- A beat of pull-back before the launch. Without it the strip is simply somewhere else a moment
	-- later; with it, it reads as having been thrown there. Tight and barely-damped on purpose --
	-- an anticipation that bounces is just a wobble.
	WIND_UP = 0.18,
	WIND_SCALE = 0.9,
	WIND = { 0.7, 9 },
	HOLD = 2.2, -- the flourish (WIND_UP + OUT + the ripple ticks) plus a beat to read it, NOT the fanfare:
	-- tuned to the sound, the strip sat at centre under a full blur with the motion long finished.
	VOLUME = 0.75,
	OUT = { 0.55, 3.4 }, -- long travel, so a lower frequency than POP and a little overshoot on arrival
	-- The ticks re-punch one after another once the strip is most of the way to centre: three things
	-- were finished, and the arrival is the only place that can still say so.
	RIPPLE_AT = 0.4,
	RIPPLE_GAP = 0.11,
	RETURN = 0.42, -- how long the flight home takes; the strip is only switched off once it lands
	BLUR = 18,
	FADE = 0.3,
}

local CONTEXT = "tasksDone" -- the UI exclusive that blanks everything else; whitelist lives in UI.luau

-- Matches MatchBackdrop's tint, but NOT that module: it is a ScreenGui at DisplayOrder 39 and the strip
-- lives in SharedUI at 35, so the shared backdrop would bury the very thing it is meant to sit behind.
-- A sibling Frame is also the only way to be BEHIND the strip and IN FRONT of the lobby in one node.
local SCRIM_COLOR = Color3.fromRGB(13, 15, 22)
local SCRIM_ALPHA = 0.45

local momentUp = false
local allDoneSeen = false
local scrim: Frame?

local function ensureScrim(): Frame?
	if scrim and scrim.Parent then
		return scrim
	end
	local parent = tasksFrame.Parent
	if not (parent and parent:IsA("ScreenGui")) then
		return nil
	end
	local f = Instance.new("Frame")
	f.Name = "TasksScrim"
	f.Size = UDim2.fromScale(1, 1)
	f.BackgroundColor3 = SCRIM_COLOR
	f.BackgroundTransparency = 1
	f.BorderSizePixel = 0
	f.Visible = false
	f.ZIndex = tasksFrame.ZIndex - 1
	f.Parent = parent
	scrim = f
	return f
end

-- Enter/exit are strictly paired through `momentUp`: Blur is REFCOUNTED, so an unmatched hide would
-- pull the blur out from under whatever modal raised it next.
local function enterMoment()
	if momentUp then
		return
	end
	momentUp = true
	-- Scrim first: setContext runs the blanking pass immediately, and the pass can only whitelist a node
	-- that already exists when it walks the container.
	local s = ensureScrim()
	if s then
		s.BackgroundTransparency = 1
		s.Visible = true
	end
	-- Blur BEFORE the context: setContext runs its subscribers inline, and one of them is the audit that
	-- ends an uncelebratable moment -- an exitMoment landing on refs=0 left the show below stranded.
	Blur.show(CELEBRATE.BLUR, CELEBRATE.FADE)
	UI.setContext(CONTEXT, true, "LobbyUIController")
	if s and momentUp then
		UIAnim.tween(s, TweenInfo.new(CELEBRATE.FADE), { BackgroundTransparency = SCRIM_ALPHA })
	end
end

local function exitMoment()
	if not momentUp then
		return
	end
	momentUp = false
	UI.setContext(CONTEXT, false, "LobbyUIController")
	Blur.hide(CELEBRATE.FADE)
	local s = scrim
	if s then
		UIAnim.tween(s, TweenInfo.new(CELEBRATE.FADE), { BackgroundTransparency = 1 }, function()
			if not momentUp then
				s.Visible = false
			end
		end)
	end
end

-- AnchorPoint is (0, 0.5), so centring is a left-edge sum rather than a 0.5 position — and it accounts
-- for SCALE because a UIScale grows the frame rightward from that same anchored edge.
local function centrePos(): UDim2
	local centre = UDim2.new(
		0.5,
		-math.floor(tasksFrame.AbsoluteSize.X * CELEBRATE.SCALE / 2),
		homePos.Y.Scale,
		homePos.Y.Offset
	)
	return homePos:Lerp(centre, CELEBRATE.TRAVEL)
end

-- Tolerates `celebrating` already being false: the moment (blur + exclusive context) comes down off
-- momentUp, so a teardown that arrives after the flags were cleared still clears the screen instead of
-- trusting the flag pair to stay in step.
local function endCelebration()
	local wasCelebrating = celebrating
	celebrating = false
	exitMoment()
	if not wasCelebrating then
		return
	end
	UIAnim.scaleTo(tasksFrame, 1)
	UIAnim.springTo(tasksFrame, { Position = if collapsed then collapsedPos() else homePos })
	-- The flourish was the send-off; with the set finished the strip goes. HELD until the flight home
	-- has landed: refreshStrip is what switches it off, and running it on the first frame of the return
	-- blinked the strip out of existence at screen centre, under a scrim still fading.
	task.delay(CELEBRATE.RETURN, refreshStrip)
end

-- Can the moment be SEEN right now? Each answer is "not now", never "never": the debt is paid once the
-- screen frees up. The strip is "lobby" in UI, a panel or a wheel owns the screen this would blank, and
-- ANY exclusive already up outranks tasksDone (EXCLUSIVE_RANK) — so firing under one blanks the strip
-- and its scrim while the blur and the fanfare run anyway, which is 3s of empty blurred screen.
local function canCelebrate(): boolean
	return tasksFrame.Visible
		and not MenuManager.anyOpen()
		and not WheelReveal.isPlaying()
		and UI.blockedBy(tasksFrame) == nil
end

local function celebrateAllDone()
	if celebrating then
		return
	end
	if not canCelebrate() then
		celebrationOwed = true
		return
	end
	celebrating = true
	task.delay(CELEBRATE.LEAD_IN, function()
		-- Cancelled during the lead-in (the chip was pressed), so the strip must stay where that left it.
		-- Re-asked here as well: the lead-in is exactly the beat the win screen and the zone flip land in.
		if not celebrating then
			return
		end
		if not canCelebrate() then
			celebrating = false
			celebrationOwed = true
			return
		end
		if collapsed then
			setCollapsed(false)
		end
		paintReset() -- the clock ticks once a second; don't fly out still reading "Resets in"
		enterMoment()
		-- Armed BEFORE the flourish: every call below can raise, and an error between the blur going up
		-- and the hold being scheduled left the screen blurred + blanked with nothing to take it down.
		task.delay(CELEBRATE.HOLD, endCelebration)
		UIAnim.scaleTo(tasksFrame, CELEBRATE.WIND_SCALE, CELEBRATE.WIND)
		task.delay(CELEBRATE.WIND_UP, function()
			if not celebrating then
				return
			end
			UiSound.play(UiSound.FANFARE, CELEBRATE.VOLUME)
			UIAnim.springTo(tasksFrame, { Position = centrePos() }, CELEBRATE.OUT)
			UIAnim.scaleTo(tasksFrame, CELEBRATE.SCALE, CELEBRATE.OUT)
			-- On the HEADER, never the strip: punch springs its target back to 1, which would drop the
			-- scale the whole moment is built on.
			local header = tasksFrame:FindFirstChild("Header")
			if header and header:IsA("GuiObject") then
				task.delay(0.34, function()
					if celebrating then
						UIAnim.punch(header, 1.12)
					end
				end)
			end
			for i, row in taskRows() do
				task.delay(CELEBRATE.RIPPLE_AT + CELEBRATE.RIPPLE_GAP * (i - 1), function()
					if not celebrating or not row.Parent then
						return
					end
					local cover = row:FindFirstChild("Finished")
					local check = cover and cover:FindFirstChild("CheckMark")
					if check and check:IsA("GuiObject") then
						UIAnim.punch(check, 1.5)
					end
					UIAnim.flash(row, DONE_GLOW)
					UiSound.play(UiSound.TICK, 0.34, 1.15 + 0.12 * (i - 1), true)
				end)
			end
		end)
	end)
end

-- Both ways round: a menu opening mid-flourish cuts it short and re-owes it, and the strip coming back
-- (or the last menu closing) is when the debt is paid.
local function watchDeferredCelebration()
	local function retry()
		if celebrationOwed and canCelebrate() then
			celebrationOwed = false
			celebrateAllDone()
		end
	end
	tasksFrame:GetPropertyChangedSignal("Visible"):Connect(retry)
	WheelReveal.onIdle(retry)
	-- The screen changing hands mid-flourish is the other half of this: taken away, the moment is owed
	-- again rather than left holding a blur over a strip nobody can see.
	UI.onChanged(function()
		if celebrating and not canCelebrate() then
			celebrationOwed = true
			endCelebration()
			return
		end
		retry()
	end)
	MenuManager.observe(function(_, open)
		if open then
			if celebrating then
				celebrationOwed = true
				endCelebration()
			end
			return
		end
		task.defer(retry) -- after the close settles, so anyOpen() reads the final open-set
	end)
end

local function wireCollapse()
	local label = tasksFrame:FindFirstChild("Close")
	local button = label and label:FindFirstChild("TextButton")
	if not (label and label:IsA("TextLabel") and button and button:IsA("GuiButton")) then
		warn("[LobbyUIController] TasksFrame.Close.TextButton missing; task strip cannot collapse")
		return
	end
	closeLabel = label
	-- Travel far enough that every child but the chip clears the screen edge, as a fraction of the
	-- strip's width. Measured off the WIDEST sibling, not the chip's own left edge: the task rows reach
	-- slightly past the chip, so anchoring on the chip left a sliver of them poking out beside it.
	local widest = 0
	for _, child in tasksFrame:GetChildren() do
		if child:IsA("GuiObject") and child ~= label then
			local left = child.Position.X.Scale - child.Size.X.Scale * child.AnchorPoint.X
			widest = math.max(widest, left + child.Size.X.Scale)
		end
	end
	-- The chip OVERLAPS the rows in the authored layout, so clearing the last of them necessarily eats
	-- into the chip. Give the travel a margin past the rows, then stop once the chip is down to
	-- CHIP_MIN_VISIBLE of itself — past that the thing you click to reopen is too small to hit.
	local MARGIN = 0.03
	local CHIP_MIN_VISIBLE = 0.6
	local chipRight = label.Position.X.Scale + label.Size.X.Scale / 2
	hiddenFraction = math.clamp(widest + MARGIN, 0, chipRight - label.Size.X.Scale * CHIP_MIN_VISIBLE)
	-- A UIAspectRatioConstraint decides the rendered width, so the authored Size.X.Scale is not it —
	-- collapsedPos turns this fraction into pixels off AbsoluteSize.

	UIAnim.bindButton(button, { target = label, hover = 1.16, press = 0.88, wobble = 8 })
	button.Activated:Connect(function()
		endCelebration() -- pressing the chip mid-fanfare should answer, not wait the hold out
		setCollapsed(not collapsed)
		UiSound.play(if collapsed then UiSound.CLOSE else UiSound.OPEN, 0.5)
	end)
	tasksFrame:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
		if collapsed and not celebrating then
			UIAnim.springTo(tasksFrame, { Position = collapsedPos() })
		end
	end)
end

-- ROWS ----------------------------------------------------------------------

-- A row ships BOTH looks: the bar + counter underneath, and a full-row `Finished` cover carrying the
-- check mark. Completing swaps which one is up — nothing here builds art. Remembering the last state
-- per id is what separates a genuine completion from a repaint of an already-done quest.
local finishedSeen: { [string]: boolean } = {}

-- Finishing the LAST daily commonly finishes the other two with it (a race pays every counter at once,
-- and /task celebrate flips the whole set). Landing three identical cues on one frame reads as a single
-- thud -- and the UiSound throttle ate two of the three anyway. `order` spaces them into a run.
local ROW_STAGGER = 0.14

local function rowIsFlipping(id: string, done: boolean): boolean
	return done and not finishedSeen[id]
end

local function setFinished(row: GuiObject, id: string, done: boolean, animate: boolean?, order: number?)
	local cover = row:FindFirstChild("Finished")
	if not (cover and cover:IsA("GuiObject")) then
		return
	end
	local flip = rowIsFlipping(id, done)
	finishedSeen[id] = done

	if not done then
		cover.Visible = false
		return
	end
	if not (flip and animate) then
		cover.Visible = true
		return
	end
	local at = order or 0
	local function celebrateRow()
		if not cover.Parent then
			return
		end
		UIAnim.popIn(cover)
		UIAnim.flash(row, DONE_GLOW)
		-- Layered, so the throttle cannot swallow the rest of the run, and pitched up per step so the
		-- three read as a rising phrase rather than the same sound stuttering.
		UiSound.play(UiSound.REWARD, 0.55, 1 + 0.09 * at, true)
		local check = cover:FindFirstChild("CheckMark")
		if check and check:IsA("GuiObject") then
			-- After the cover has sprung most of the way in, so the tick lands ON it rather than with it.
			task.delay(0.13, function()
				if check.Parent then
					UIAnim.punch(check, 1.4)
				end
			end)
		end
	end
	if at > 0 then
		cover.Visible = false
		task.delay(ROW_STAGGER * at, celebrateRow)
	else
		celebrateRow()
	end
end

local function paintTasks(animate: boolean?)
	local quests = DataController:Get("Quests")
	local set = if type(quests) == "table" and type(quests.Set) == "table" then quests.Set else {}
	local progress = if type(quests) == "table" and type(quests.Progress) == "table" then quests.Progress else {}
	local claimed = if type(quests) == "table" and type(quests.Claimed) == "table" then quests.Claimed else {}

	local rows = taskRows()
	local flips = 0
	for i, id in set do
		local quest = QuestConfig.get(id)
		local row = rows[i]
		if not (quest and row) then
			continue
		end
		local have = math.min(quest.target, tonumber(progress[id]) or 0)
		local pct = if claimed[id] then 1 elseif quest.target > 0 then have / quest.target else 0

		local header = row:FindFirstChild("Header")
		if header then
			local title = header:FindFirstChild("Title")
			if title and title:IsA("TextLabel") then
				title.Text = QuestConfig.objective(quest)
			end
			-- The art ships one sample mark on every row, so without this all three dailies wear the
			-- same drawing whatever they are counting.
			local icon = header:FindFirstChild("Icon")
			local mark = QuestConfig.iconFor(quest)
			if icon and icon:IsA("ImageLabel") and mark then
				icon.Image = mark
			end
		end

		local bar = row:FindFirstChild("EmptyBar")
		local fill = bar and bar:FindFirstChild("BarFilled")
		if fill and fill:IsA("Frame") then
			if animate then
				UIAnim.fillBar(fill, pct)
			else
				fill.Size = UDim2.new(pct, 0, 1, 0)
				fill.Position = UDim2.new(pct / 2, 0, 0.5, 0)
			end
		end

		local done = claimed[id] == true
		local label = row:FindFirstChild("Completed")
		if label and label:IsA("TextLabel") then
			label.Text = `{Format.comma(if done then quest.target else have)}/{Format.comma(quest.target)}`
		end
		local flipping = rowIsFlipping(id, done)
		setFinished(row, id, done, animate, flips)
		if flipping and animate then
			flips += 1
		end
	end

	local everything = allTasksDone()
	if everything and not allDoneSeen and animate then
		celebrateAllDone()
	end
	allDoneSeen = everything
	refreshStrip() -- finished set: down. Tomorrow's roll lands here too, and puts it back.
end

-- Pulse the row whose quest just completed (QuestCompleted carries the quest id). The row index is
-- the id's slot in TODAY's rolled set, not a fixed catalogue position.
local function flashCompletedTask(id: string)
	-- Tucked away, the rows aren't on screen to celebrate on; punch the chip that brings them back.
	if collapsed then
		if closeLabel then
			UIAnim.punch(closeLabel, 1.35)
			UIAnim.flash(closeLabel, DONE_GLOW)
		end
		return
	end
	local quests = DataController:Get("Quests")
	local set = if type(quests) == "table" and type(quests.Set) == "table" then quests.Set else {}
	local rows = taskRows()
	for i, questId in set do
		if questId == id then
			local row = rows[i]
			if row then
				UIAnim.flash(row)
			end
			return
		end
	end
end

-- CRATE REVEAL --------------------------------------------------------------

-- Crate-open reveal, centered over the panel. `iconColor` (a skin swatch) is shown instead of an
-- emoji icon when provided.
local function showReward(iconText: string, name: string, tier: string, tierColor: Color3, iconColor: Color3?)
	local overlay = Instance.new("Frame")
	overlay.Size = UDim2.fromScale(1, 1)
	overlay.BackgroundColor3 = Color3.new(0, 0, 0)
	overlay.BackgroundTransparency = 0.45
	overlay.ZIndex = 100
	overlay.Parent = revealLayer
	local card = Instance.new("Frame")
	card.AnchorPoint = Vector2.new(0.5, 0.5)
	card.Position = UDim2.fromScale(0.5, 0.5)
	card.Size = UDim2.fromOffset(240, 240)
	card.BackgroundColor3 = Color3.fromRGB(20, 24, 36)
	card.ZIndex = 101
	card.Parent = overlay
	Instance.new("UICorner").Parent = card
	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 3
	stroke.Color = tierColor
	stroke.Parent = card
	local function lbl(text, y, h, color, font)
		local l = Instance.new("TextLabel")
		l.Size = UDim2.new(1, -20, 0, h)
		l.Position = UDim2.fromOffset(10, y)
		l.BackgroundTransparency = 1
		l.Text = text
		l.TextColor3 = color
		l.TextScaled = true
		l.Font = font
		l.ZIndex = 102
		l.Parent = card
	end
	lbl("You got", 18, 20, Color3.fromRGB(190, 195, 210), Enum.Font.Gotham)
	if iconColor then
		local sw = Instance.new("Frame")
		sw.AnchorPoint = Vector2.new(0.5, 0)
		sw.Position = UDim2.fromScale(0.5, 0.2)
		sw.Size = UDim2.fromOffset(76, 76)
		sw.BackgroundColor3 = iconColor
		sw.ZIndex = 102
		Instance.new("UICorner").Parent = sw
		sw.Parent = card
	else
		lbl(iconText, 46, 90, Color3.new(1, 1, 1), Enum.Font.GothamBold)
	end
	lbl(name, 148, 26, Color3.new(1, 1, 1), Enum.Font.GothamBold)
	lbl(tier, 180, 18, tierColor, Enum.Font.GothamMedium)
	task.delay(3.5, function()
		if overlay.Parent then
			overlay:Destroy()
		end
	end)
	overlay.InputBegan:Connect(function(io)
		if io.UserInputType == Enum.UserInputType.MouseButton1 or io.UserInputType == Enum.UserInputType.Touch then
			overlay:Destroy()
		end
	end)
end

-- What a crate paid out. The server sends rewards as (kind, id, qty) triples and CatalogKinds names
-- them, so a crate that starts dropping karts or ability skins needs nothing here.
-- A roll it couldn't grant (duplicate skin, full stack) pays Volts instead and says so: a card
-- naming something the player didn't receive is the whole reason the refund exists.
--
-- THE WHEEL IS THE REVEAL. The flat card below is only what happens when the world one cannot play --
-- no camera, or the wheel asset is missing from the place. `play` answers that itself, so this asks it
-- rather than trying to work out the conditions a second time.
-- The Volts an open rolled AS its prize. Kept apart from the refund because the plate treats the two
-- differently, even though the wallet owes them both.
local function prizeVolts(open: any): number
	local volts = 0
	for _, entry in (if type(open.rewards) == "table" then open.rewards else {}) do
		if entry.kind == "Volts" then
			volts += tonumber(entry.qty) or 0
		end
	end
	return volts
end

-- Everything one open owes the wallet. Already in the profile — the reveal only decides when the
-- wallet is told.
local function payoutOf(open: any): number
	return prizeVolts(open) + (tonumber(open.refund) or 0)
end

local function revealOne(extra: any, open: any, batched: boolean?): boolean
	local rewards = if type(open.rewards) == "table" then open.rewards else {}
	local first = rewards[1]
	if not first then
		return false
	end
	local volts = prizeVolts(open)
	-- `crate` is which WHEEL was opened: it picks the shell, so an Exclusive throws the golden one
	-- whatever it rolled.
	local info =
		{ duplicate = first.duplicate, refund = open.refund, volts = volts, crate = extra.crateId, batched = batched }
	if WheelReveal.play(first, nil, info) then
		return true
	end
	local look = CatalogKinds.look(first)
	local names = { look.name }
	for i = 2, #rewards do
		table.insert(names, CatalogKinds.look(rewards[i]).name)
	end
	local label = table.concat(names, " + ")
	if first.duplicate then
		label ..= " (Duplicate)"
	end
	if (open.refund or 0) > 0 then
		label ..= ` (+{open.refund} Volts)`
	end
	showReward(look.icon, label, look.rarity, RarityConfig.color(look.rarity))
	return false
end

-- A bulk open is N wheels THROWN ONE AFTER ANOTHER, not all on the same frame. The rigs fan out over
-- their own landing spots either way, but ten arriving together is one indistinguishable pile and the
-- payoff of each pull is lost; spaced out, they land as ten separate events you can actually watch.
local WHEEL_STAGGER = 0.5

local function reveal(extra: any)
	local opens = if type(extra.opens) == "table" then extra.opens else {}
	if #opens == 0 then
		return
	end
	-- THE WHOLE BATCH'S VOLTS GO ON HOLD NOW, before a single wheel is thrown. The server credited all
	-- of them the instant the request landed, and a wheel can only hold what it has reached — so
	-- without this, the Volts belonging to wheel ten sit visibly in your wallet for the four seconds it
	-- spends waiting its turn, which gives away that there was a refund coming before the lid is off.
	-- The last wheel is left to hold its own share and release the pot at its catch: `releaseHeld`
	-- clears everything, so exactly one wheel may own that moment, and it has to be the final one.
	local last = #opens
	local pot = 0
	for i = 1, last - 1 do
		pot += payoutOf(opens[i])
	end
	if pot > 0 then
		CurrencyHud.hold(pot)
	end

	-- The first goes now, so the panel gets out of the way immediately; the rest follow on the clock.
	local played = revealOne(extra, opens[1], last > 1)
	for i = 2, last do
		task.delay(WHEEL_STAGGER * (i - 1), function()
			local batched = i < last
			if not revealOne(extra, opens[i], batched) and not batched and pot > 0 then
				-- The wheel that owed the pot never played (no camera, missing asset), so nothing is coming
				-- to release it. Volts the player already owns must never be stranded behind the counter.
				CurrencyHud.releaseHeld()
			end
		end)
	end
	if played then
		-- Mid-flourish when a wheel lands (a drop, an admin /wheel): the moment is re-owed and taken
		-- down, same as a menu opening over it. onIdle pays the debt once the floor is clear.
		if celebrating then
			celebrationOwed = true
			endCelebration()
		end
		-- Get off the screen: the payoff is a wheel thrown on the floor in front of you, and you opened
		-- this from inside a full-screen panel that is standing directly between you and it. Everything,
		-- not the "panel" group — the item card you pressed Open on is a layered menu of its own and
		-- would otherwise be left sitting over the reveal. Only on YOUR reveal: someone else's landing
		-- nearby must never close the shop you are in the middle of using.
		MenuManager.closeAll()
	end
end

-- HOTBAR --------------------------------------------------------------------

-- An authored hotbar entry is <Entry>{ Button (ImageButton — a transparent overlay, the click
-- target), Icon (ImageLabel), Glow, MainHolder (the card, with a WhiteShine sheen), BackDesign
-- (emblem behind), Title }. The Button sits ABOVE the Icon, so it takes the input while the Icon —
-- and the card behind it — take the motion. Missing decorative nodes are fine; each effect is opt-in.
type HotbarNodes = {
	button: ImageButton,
	icon: ImageLabel?,
	lights: { GuiObject },
	card: GuiObject?,
}
local function hotbarEntry(name: string): HotbarNodes?
	if not hotbar then
		return nil
	end
	local entry = hotbar:FindFirstChild(name)
	if not entry then
		return nil
	end
	local btn = entry:FindFirstChild("Button")
	if not (btn and btn:IsA("ImageButton")) then
		return nil
	end
	local function guiChild(parent: Instance?, childName: string): GuiObject?
		local c = parent and parent:FindFirstChild(childName)
		return if c and c:IsA("GuiObject") then c else nil
	end
	local card = guiChild(entry, "MainHolder")
	local lights: { GuiObject } = {}
	for _, node in { guiChild(entry, "Glow"), guiChild(card, "WhiteShine") } do
		if node then table.insert(lights, node) end
	end
	local icon = entry:FindFirstChild("Icon")
	return {
		button = btn,
		icon = if icon and icon:IsA("ImageLabel") then icon else nil,
		lights = lights,
		card = card,
	}
end

-- The pad button each tab answers to, mirroring GamepadNavController's shortcut table. Kept here as the
-- BADGE only — the presses themselves are that controller's, so nothing is bound twice.
local HOTBAR_PAD: { [string]: Enum.KeyCode } = {
	Garage = Enum.KeyCode.DPadLeft,
	Quests = Enum.KeyCode.DPadDown,
	Shop = Enum.KeyCode.DPadRight,
	Backpack = Enum.KeyCode.DPadUp,
}

local function wireHotbar()
	local map = {
		Shop = function() MenuManager.toggle("Shop") end,
		Backpack = function() MenuManager.toggle("Backpack") end,
		Garage = function() MenuManager.toggle("Garage") end,
		Quests = function() MenuManager.toggle("Quests") end,
	}
	for name, fn in map do
		local e = hotbarEntry(name)
		if e then
			-- On the card, not the transparent click overlay: the overlay is the input target and sits
			-- above everything, so a badge parented there would be the thing the pointer hits. (The card
			-- itself is a clipping CanvasGroup — PadHint climbs to the entry so the corner isn't cut off.)
			-- Top-LEFT: the authored unread Notification already owns the top-right corner.
			local padKey = HOTBAR_PAD[name]
			if padKey then
				PadHint.attach(e.card or e.button, padKey, { scale = 0.34, anchor = Vector2.new(0, 0) })
			end
			-- bindButton owns the whole feel: hover swells the icon + lifts it + swells the card +
			-- lights the glow/sheen; press dips + tilts + depresses the card; release pops back through
			-- zero for a bounce. A punch on Activated would fight that spring and settle it at rest while
			-- still hovered, so the click juice lives here. No `spin`: the authored BackDesign behind each
			-- icon stays where it was placed.
			UIAnim.bindButton(e.button, {
				target = e.icon or e.button,
				hover = 1.14,
				press = 0.9,
				lift = 5,
				wobble = 7,
				lights = e.lights,
				card = e.card,
			})
			e.button.Activated:Connect(fn)
		else
			warn("[LobbyUIController] hotbar button missing: " .. name)
		end
	end
end

-- LIFECYCLE -----------------------------------------------------------------

function LobbyUIController:Init()
	local playerGui = player:WaitForChild("PlayerGui")
	-- Everything lobby now lives in the LobbyUI ScreenGui as Frames; UI.wait resolves by name at any
	-- depth, so this doesn't care how it's nested.
	tasksFrame = UI.wait("TasksFrame", 10) :: Frame -- SharedUI.TasksFrame (moved for training visibility)
	if not tasksFrame then
		warn("[LobbyUIController] lobby UI frames missing (TasksFrame) — hotbar NOT wired")
		return
	end
	-- BottomHotbar sits under LobbyHUD; resolve it by name (TasksFrame moved to SharedUI to stay visible
	-- during training, so it's no longer a reliable anchor for LobbyHUD-siblings).
	hotbar = UI.wait("BottomHotbar", 10) :: Frame

	-- Dedicated top layer so the crate-open reveal sits above every panel (incl. the backpack).
	revealLayer = Instance.new("ScreenGui")
	revealLayer.Name = "RewardLayer"
	revealLayer.ResetOnSpawn = false
	revealLayer.IgnoreGuiInset = true
	revealLayer.DisplayOrder = 50
	revealLayer.Parent = playerGui

	tasksFrame.Visible = true
	-- Every motion below (collapse, the all-done fly-out) springs back to this, so it has to be read
	-- before anything is in a position to have moved it.
	homePos = tasksFrame.Position
	-- The strip's "lobby" policy switches it back on with every context change, so a finished set has to
	-- be re-asserted after each pass. UI.own states the claim for anything that asks who owns this node.
	UI.own(tasksFrame, stripWanted)
	UI.onChanged(enforceStripHidden)
	wireCollapse()
	startResetClock()
	watchDeferredCelebration()

	wireHotbar()

	InteractionController.registerPanel("shop", function() MenuManager.open("Shop") end)
	InteractionController.registerPanel("inventory", function() MenuManager.open("Backpack") end)
	InteractionController.registerPanel("quests", function() MenuManager.open("Quests") end)

	-- Paint the always-on strip now; other controllers' Init stalls delay the global
	-- Start phase, and the task display shouldn't wait on that barrier.
	paintTasks(false)
end

function LobbyUIController:Start()
	if not tasksFrame then
		return
	end
	paintTasks(false)

	-- The flourish holds the blur AND an exclusive context for its 3 seconds. It ends itself on a timer,
	-- but leaving the lobby mid-flight should drop it NOW rather than blanking the screen the player is
	-- moving to — and the audit turns any future path that strands it into a Studio warning instead of
	-- "sometimes the screen is stuck".
	Transitions.register("TasksCelebration", {
		zones = { Transitions.Zone.Lobby, Transitions.Zone.Queue, Transitions.Zone.Garage },
		exit = function()
			celebrationOwed = false
			endCelebration()
		end,
		audit = function()
			return if momentUp then "tasks celebration still holds the blur + tasksDone context" else nil
		end,
	})

	Network.onClient("QuestCompleted", function(data)
		paintTasks(true)
		if type(data) == "table" and data.id then
			flashCompletedTask(data.id)
		end
	end)
	Network.onClient("InventoryResult", function(action, ok, reason, extra)
		if ok == false then
			Log.printf("[LobbyUI] inventory %s failed: %s", tostring(action), tostring(reason))
			-- The player pressed Use/Open/Sell and, until now, a refusal reached only the console.
			local icon = if action == "gift" then IconConfig.GIFT elseif action == "open" then IconConfig.CRATE else IconConfig.BACKPACK
			Notice.fail(INVENTORY_REFUSAL[reason] or `Couldn't {tostring(action)} that`, { icon = icon })
		end
		if ok and action == "open" and type(extra) == "table" then
			reveal(extra)
		end
	end)

	DataController:OnReady(function()
		paintTasks(false)
		DataController:OnChange("Quests", function() paintTasks(true) end)
	end)
end

return LobbyUIController
