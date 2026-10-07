--!strict
--@title: AdminPagePolls
--[[@description:
	The Polls block on the Global screen: a question, two answers, and who gets asked.

	The authored section has three boxes and a Send button and nowhere to put anything else, so the one
	thing it was missing rides a borrowed row: how long the poll runs, which was nailed to 30 seconds.
	Reach is the switch at the top of the tab, which this block obeys like every other; the counts on
	the card are the sum of every server in the poll, so a global one asks the whole game.

	The row's own button is the box CLEAR, which is the job it can do here without looking like a second
	Send -- two buttons that both look like they ask the question is how a poll goes out twice.
]]

local AdminKit = require(script.Parent.AdminKit)
local AdminScope = require(script.Parent.AdminScope)

local AdminPagePolls = {}

local DEFAULT_SECONDS = 30
local MIN_SECONDS, MAX_SECONDS = 5, 300

local function boxIn(parent: Instance?, name: string): TextBox?
	local holder = parent and parent:FindFirstChild(name)
	return if holder then holder:FindFirstChildWhichIsA("TextBox") else nil
end

function AdminPagePolls.build(section: Frame, row: Frame?, ctx: AdminKit.Ctx)
	local question = boxIn(section, "PollText")
	local optionA = boxIn(section, "OptionOne")
	local optionB = boxIn(section, "OptionTwo")
	local send = section:FindFirstChild("Send") :: GuiObject?
	if not (question and optionA and optionB and send) then
		warn("[AdminPagePolls] Polls section missing a box or Send; polls disabled")
		return
	end

	-- Scope and duration. The row's Apply is the SCOPE switch rather than a second send button: this
	-- block already has a Send, and two buttons that both look like they ask the question is how a poll
	-- goes out twice.
	local holder = row and row:FindFirstChild("TextBox")
	local secondsBox = holder and holder:FindFirstChildWhichIsA("TextBox")
	local heading = row and AdminKit.title(row)
	local apply = row and row:FindFirstChild("Apply") :: GuiObject?
	local applyLabel = apply and AdminKit.title(apply)
	local icon = heading and heading:FindFirstChild("AbilityIcon")
	if icon and icon:IsA("GuiObject") then
		icon.Visible = false
	end
	AdminKit.capText(heading, 18)
	AdminKit.capText(applyLabel, 18)
	if secondsBox then
		secondsBox.Text = ""
		secondsBox.PlaceholderText = string.format("seconds (%d)", DEFAULT_SECONDS)
	end

	local function seconds(): number
		local typed = tonumber(secondsBox and secondsBox.Text or "")
		if not typed or typed <= 0 then
			return DEFAULT_SECONDS
		end
		return math.clamp(math.floor(typed), MIN_SECONDS, MAX_SECONDS)
	end

	local function repaint()
		if heading then
			heading.Text = string.format("Poll runs %ds", seconds())
		end
	end
	-- The row's button clears the three boxes. It cannot be the scope switch (no Selected pair to
	-- light) and must not be a second Send.
	if apply then
		if applyLabel then
			applyLabel.Text = "CLEAR"
		end
		local clearBtn = AdminKit.clicker(apply)
		ctx.motion(clearBtn)
		ctx.bind(clearBtn.Activated:Connect(function()
			question.Text = ""
			optionA.Text = ""
			optionB.Text = ""
			ctx.status("Poll boxes cleared")
		end))
	end
	if secondsBox then
		ctx.bind(secondsBox:GetPropertyChangedSignal("Text"):Connect(repaint))
	end
	repaint()

	local btn = AdminKit.clicker(send)
	ctx.motion(btn)
	-- The boxes keep their text through the send: the two-click confirm would otherwise clear them on
	-- the arming click and ask an empty question on the next.
	ctx.bind(btn.Activated:Connect(function()
		if #question.Text == 0 then
			ctx.status("Type a poll question first", false)
			return
		end
		if #optionA.Text == 0 or #optionB.Text == 0 then
			ctx.status("A poll needs both options", false)
			return
		end
		ctx.send({
			action = "poll",
			text = question.Text,
			optionA = optionA.Text,
			optionB = optionB.Text,
			seconds = seconds(),
			scope = AdminScope.field(),
		}, string.format("ask %s: %s", AdminScope.reach(), question.Text))
	end))
end

return AdminPagePolls
