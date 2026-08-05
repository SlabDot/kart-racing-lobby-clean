--!strict
--@title: AdminPagePolls
--[[@description:
	The Polls block on the Global screen: a question and two answers, asked of the whole server at
	once. Every player gets the shared Accept/Decline prompt with the two options on its buttons, and
	the tally comes back to whoever sent it when the poll closes (AdminActions.pollOp).
]]

local AdminKit = require(script.Parent.AdminKit)

local AdminPagePolls = {}

local function boxIn(parent: Instance?, name: string): TextBox?
	local holder = parent and parent:FindFirstChild(name)
	return if holder then holder:FindFirstChildWhichIsA("TextBox") else nil
end

function AdminPagePolls.build(section: Frame, ctx: AdminKit.Ctx)
	local question = boxIn(section, "PollText")
	local optionA = boxIn(section, "OptionOne")
	local optionB = boxIn(section, "OptionTwo")
	local send = section:FindFirstChild("Send") :: GuiObject?
	if not (question and optionA and optionB and send) then
		warn("[AdminPagePolls] Polls section missing a box or Send; polls disabled")
		return
	end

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
		}, string.format("ask everyone: %s", question.Text))
	end))
end

return AdminPagePolls
