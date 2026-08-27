--!strict
--@title: PollPrompt
--[[@description:
	The admin poll on screen: the authored `Notice.Poll` card, driven. Two options, a live vote count
	on each, a ProgressBar carrying the split, and a winner reveal when the clock runs out.

	It used to borrow RequestPrompt's Accept/Decline frame, which answered the "can you vote" half and
	none of the rest -- a poll read as a party invitation, and the counts never appeared anywhere but
	the caller's toast 30 seconds later. The design ships the real thing: `Votes` labels on both
	buttons and a ProgressBar, so this drives that instead.

	SINGLETON, used in place rather than cloned: one poll runs at a time server-side, and the authored
	card is already positioned. `Buttons` ships both options as authored siblings, so nothing is
	cloned or destroyed.

	The ProgressBar is the TALLY, not a clock: its fill is option one's share of the vote and the two
	readouts at its ends are the two percentages. The art ships them as a matched pair at either end
	with a Selected/Unselected gradient each, which is a split -- a countdown has one number. That
	number is the `Timer` label under the buttons.

	Never writes a colour: picked/unpicked is the authored Selected/Unselected gradient pair through
	StateArt, so an artist can retint the poll without touching this file.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local HudScale = require(script.Parent:WaitForChild("HudScale"))
local StateArt = require(script.Parent:WaitForChild("StateArt"))
local UI = require(script.Parent:WaitForChild("UI"))
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))
local UiSound = require(script.Parent:WaitForChild("UiSound"))

local PollPrompt = {}

-- How long the result stays up after the clock runs out, before the card leaves.
local REVEAL_SECONDS = 4

export type Poll = {
	question: string,
	optionA: string,
	optionB: string,
	ttl: number,
	vote: (choice: number) -> (),
}

type Live = {
	card: Frame,
	buttons: { ImageButton },
	votes: { TextLabel },
	percents: { TextLabel },
	filler: GuiObject?,
	glow: GuiObject?,
	timer: TextLabel?,
	counts: { number },
	ttl: number,
	endsAt: number,
	picked: number?,
	closed: boolean,
	unbind: { () -> () },
	vote: (choice: number) -> (),
}

local live: Live? = nil

local function card(): Frame?
	local lp = Players.LocalPlayer
	local pg = lp and lp:FindFirstChild("PlayerGui")
	local gui = pg and pg:FindFirstChild("Notice")
	-- Same floor Notice asserts for its toasts, and for the same reason: the poll is usually sent
	-- while the admin panel (DisplayOrder 100) is open, and a vote nobody can see is not a vote.
	if gui and gui:IsA("ScreenGui") and gui.DisplayOrder < 150 then
		gui.DisplayOrder = 150
	end
	local node = gui and gui:FindFirstChild("Poll")
	return if node and node:IsA("Frame") then node :: Frame else nil
end

-- Both option buttons, in layout order. The art names them identically, so the ORDER they sit in is
-- the only thing that says which is option one -- LayoutOrder first, child order as the tiebreak,
-- which is what the UIListLayout above them renders by anyway.
local function optionButtons(root: Frame): { ImageButton }
	local holder = root:FindFirstChild("Buttons")
	local found: { ImageButton } = {}
	if not holder then
		return found
	end
	for _, child in holder:GetChildren() do
		if child:IsA("ImageButton") then
			table.insert(found, child)
		end
	end
	table.sort(found, function(a, b)
		if a.LayoutOrder ~= b.LayoutOrder then
			return a.LayoutOrder < b.LayoutOrder
		end
		return a:GetFullName() < b:GetFullName()
	end)
	return found
end

local function labelIn(node: Instance, name: string): TextLabel?
	local found = node:FindFirstChild(name)
	return if found and found:IsA("TextLabel") then found else nil
end

-- The bar's two percent readouts are same-named siblings, so their x position is the only thing that
-- says which end each is pinned to -- and the ends are what make them option one and option two.
local function barLabels(bar: Instance): { TextLabel }
	local found: { TextLabel } = {}
	for _, child in bar:GetChildren() do
		if child:IsA("TextLabel") then
			table.insert(found, child)
		end
	end
	table.sort(found, function(a, b)
		return a.Position.X.Scale < b.Position.X.Scale
	end)
	return found
end

local function teardown(state: Live)
	for _, undo in state.unbind do
		pcall(undo)
	end
	table.clear(state.unbind)
end

local function hide(state: Live)
	teardown(state)
	if live == state then
		live = nil
	end
	UIAnim.popOut(state.card, function()
		state.card.Visible = false
	end)
end

-- Paint which button is pressed. Both are repainted every time: enabling one Selected without
-- disabling the other's is how two options end up both looking chosen.
local function paintPick(state: Live)
	for i, button in state.buttons do
		StateArt.toggle(button, state.picked == i, "Selected", "Unselected")
	end
end

-- The bar IS the split: the fill is option one's share and the readout at each end is that side's
-- percentage, lit through the authored Selected/Unselected pair while it leads. Option two's number
-- is 100 minus option one's rather than its own rounding, or a 61.5/38.5 poll reads as 62% and 39%.
-- No votes yet is 0% against 0% on an empty bar, not an even split: a fresh poll showing 50/50 reads
-- as two votes already cast.
local function paintBar(state: Live, a: number, b: number)
	local total = a + b
	local share = if total > 0 then a / total else 0
	for _, node in { state.filler, state.glow } do
		if node then
			UIAnim.springTo(node, { Size = UDim2.new(share, 0, node.Size.Y.Scale, node.Size.Y.Offset) })
		end
	end

	local first = math.round(share * 100)
	local pct = if total > 0 then { first, 100 - first } else { 0, 0 }
	for i, label in state.percents do
		label.Text = string.format("%d%%", pct[i])
		StateArt.toggle(label, total > 0 and pct[i] > 50, "Selected", "Unselected")
	end
end

-- What is left on the clock, redrawn only when the second actually turns over.
local function paintClock(state: Live)
	local label = state.timer
	if not label then
		return
	end
	local left = math.max(0, math.ceil(state.endsAt - os.clock()))
	local shown = string.format("%d:%02d", math.floor(left / 60), left % 60)
	if label.Text ~= shown then
		label.Text = shown
	end
end

-- Counts land here every time one moves, so only the number that actually changed is punched --
-- kicking both on every vote makes the card twitch rather than register the change.
function PollPrompt.tally(a: number, b: number)
	local state = live
	if not state then
		return
	end
	local counts = { a, b }
	for i, label in state.votes do
		local shown = counts[i] or 0
		if shown ~= state.counts[i] then
			label.Text = tostring(shown)
			UIAnim.punch(label, 1.18)
		end
	end
	state.counts = { counts[1], counts[2] }
	paintBar(state, counts[1], counts[2])
end

-- The clock ran out. Show the winner as the picked state (whatever this player voted for), hold it
-- long enough to read, then leave. A tie leaves both unlit rather than picking one.
function PollPrompt.close(a: number, b: number)
	local state = live
	if not state or state.closed then
		return
	end
	state.closed = true
	-- Before anything below touches a UIScale: bindButton's hover spring owns those, and a pop
	-- racing it leaves the winner parked at whatever size the two of them last disagreed on. It also
	-- makes the buttons dead, which is what a closed poll should be.
	teardown(state)
	PollPrompt.tally(a, b)
	if state.timer then
		state.timer.Text = "0:00"
	end

	state.picked = if a == b then nil elseif a > b then 1 else 2
	paintPick(state)
	for i, button in state.buttons do
		if state.picked == i then
			UIAnim.popIn(button)
		end
	end
	UiSound.play(UiSound.FANFARE, 0.5)

	task.delay(REVEAL_SECONDS, function()
		if live == state then
			hide(state)
		end
	end)
end

-- The authored card ships VISIBLE, so the design can be edited in Studio -- and nothing took it down
-- again, which meant every player sat looking at the placeholder poll ("Option 1" against "Option 1",
-- 10,000 votes each) from the moment they joined until an admin happened to run a real one.
--
-- UI.observe rather than a one-shot hide: the screen arrives after this runs, and it arrives AGAIN as
-- a new instance on a re-copy -- a card hidden once on the old instance is a card still showing on the
-- new one.
function PollPrompt.attach()
	UI.observe("Poll", function(node)
		if node:IsA("GuiObject") then
			if not live then
				node.Visible = false
			end
			-- A fixed trim, not a viewport fit: the card is already all Scale under an aspect
			-- constraint, so it needs no help on a small screen -- it was simply too big on a monitor.
			-- The touch boost hands the full authored size back to a phone, where it was right.
			HudScale.attach(node, { min = 0.85, max = 0.85, touch = 1 / 0.85 })
		end
		return nil -- nothing to undo: a card that has gone away needs no teardown
	end)
end

function PollPrompt.show(poll: Poll)
	local root = card()
	if not root then
		warn("[PollPrompt] Notice.Poll missing; the poll has nowhere to draw")
		return
	end
	local buttons = optionButtons(root)
	if #buttons < 2 then
		warn(string.format("[PollPrompt] Notice.Poll.Buttons has %d option button(s), need 2", #buttons))
		return
	end

	-- One poll at a time: a second one replaces the first rather than stacking, because there is only
	-- one authored card and the server only ever runs one.
	if live then
		teardown(live)
		live = nil
	end

	local title = labelIn(root, "Title")
	if title then
		title.Text = poll.question
	end
	local bar = root:FindFirstChild("ProgressBar")
	local filler = bar and bar:FindFirstChild("Filler")
	-- The glow sits BEHIND the fill at the same width; left at its authored half it would hang out
	-- past the end of a one-sided bar as a bar-shaped shadow of nothing.
	local glow = bar and bar:FindFirstChild("FillerGlowHolder")

	local state: Live = {
		card = root,
		buttons = { buttons[1], buttons[2] },
		votes = {},
		percents = if bar then barLabels(bar) else {},
		filler = if filler and filler:IsA("GuiObject") then filler :: GuiObject else nil,
		glow = if glow and glow:IsA("GuiObject") then glow :: GuiObject else nil,
		timer = labelIn(root, "Timer"),
		counts = { 0, 0 },
		ttl = math.max(1, poll.ttl),
		endsAt = os.clock() + math.max(1, poll.ttl),
		picked = nil,
		closed = false,
		unbind = {},
		vote = poll.vote,
	}

	local texts = { poll.optionA, poll.optionB }
	for i, button in state.buttons do
		local label = labelIn(button, "Title")
		if label then
			label.Text = texts[i]
		end
		local votes = labelIn(button, "Votes")
		if votes then
			votes.Text = "0"
			state.votes[i] = votes
		end
		table.insert(state.unbind, UIAnim.bindButton(button))
		local conn = button.Activated:Connect(function()
			-- Changing your mind is allowed: the server keys votes by userId, so a second press
			-- overwrites rather than double-counts, and a locked-in first click reads as a misclick
			-- you cannot undo.
			if state.closed then
				return
			end
			state.picked = i
			paintPick(state)
			UiSound.play(UiSound.TICK, 0.35, 1.4)
			state.vote(i)
		end)
		table.insert(state.unbind, function()
			conn:Disconnect()
		end)
	end
	paintPick(state)
	paintBar(state, 0, 0)
	paintClock(state)

	-- Rides the render step rather than a 1s task loop so the number never sits a beat behind the
	-- close, and dies with the rest of the bindings the moment the poll does.
	local ticking = RunService.Heartbeat:Connect(function()
		paintClock(state)
	end)
	table.insert(state.unbind, function()
		ticking:Disconnect()
	end)

	-- The server's own close lands with the real counts a moment after the TTL. This only covers the
	-- case where that message is slow or lost: the buttons go dead so a poll nobody is counting any
	-- more cannot still be answered, and the card leaves on its own rather than sitting there.
	task.delay(state.ttl + 2, function()
		if live ~= state or state.closed then
			return
		end
		state.closed = true
		teardown(state)
		task.delay(REVEAL_SECONDS, function()
			if live == state then
				hide(state)
			end
		end)
	end)

	live = state
	UIAnim.popIn(root)
	UiSound.play(UiSound.OPEN, 0.5)
end

return PollPrompt
