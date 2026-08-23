--!strict
--@title: PollPrompt
--[[@description:
	The admin poll on screen: the authored `Notice.Poll` card, driven. Two options, a live vote count
	on each, a draining timer bar, and a winner reveal when the clock runs out.

	It used to borrow RequestPrompt's Accept/Decline frame, which answered the "can you vote" half and
	none of the rest -- a poll read as a party invitation, and the counts never appeared anywhere but
	the caller's toast 30 seconds later. The design ships the real thing: `Votes` labels on both
	buttons and a ProgressBar, so this drives that instead.

	SINGLETON, used in place rather than cloned: one poll runs at a time server-side, and the authored
	card is already positioned. `Buttons` ships TWO same-named `Option1` copies -- placeholders in
	every other section, but here they ARE the two options, so nothing is cloned or destroyed.

	Never writes a colour: picked/unpicked is the authored Selected/Unselected gradient pair through
	StateArt, so an artist can retint the poll without touching this file.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local StateArt = require(script.Parent:WaitForChild("StateArt"))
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
	filler: Frame?,
	clock: TextLabel?,
	endsAt: number,
	ttl: number,
	picked: number?,
	closed: boolean,
	tick: RBXScriptConnection?,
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

local function teardown(state: Live)
	if state.tick then
		state.tick:Disconnect()
	end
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

function PollPrompt.tally(a: number, b: number)
	local state = live
	if not state then
		return
	end
	local counts = { a, b }
	for i, label in state.votes do
		label.Text = tostring(counts[i] or 0)
	end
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
	if state.filler then
		state.filler.Size = UDim2.new(0, 0, 1, 0)
	end
	if state.clock then
		state.clock.Text = if a == b then "TIE" else "RESULT"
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

	local state: Live = {
		card = root,
		buttons = { buttons[1], buttons[2] },
		votes = {},
		filler = if filler and filler:IsA("Frame") then filler :: Frame else nil,
		clock = if bar then labelIn(bar, "Title") else nil,
		endsAt = os.clock() + poll.ttl,
		ttl = math.max(1, poll.ttl),
		picked = nil,
		closed = false,
		tick = nil,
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

	-- Lives exactly as long as the poll does; there is no idle state for it to sit in.
	state.tick = RunService.Heartbeat:Connect(function()
		if state.closed then
			return
		end
		local left = math.max(0, state.endsAt - os.clock())
		if state.filler then
			state.filler.Size = UDim2.new(left / state.ttl, 0, 1, 0)
		end
		if state.clock then
			state.clock.Text = string.format("%ds", math.ceil(left))
		end
		if left <= 0 then
			-- The server's own close lands a moment later with the real counts; this only stops the
			-- bar draining past empty if that message is slow or lost.
			state.closed = true
			if state.clock then
				state.clock.Text = "CLOSED"
			end
		end
	end)

	live = state
	UIAnim.popIn(root)
	UiSound.play(UiSound.OPEN, 0.5)
end

return PollPrompt
