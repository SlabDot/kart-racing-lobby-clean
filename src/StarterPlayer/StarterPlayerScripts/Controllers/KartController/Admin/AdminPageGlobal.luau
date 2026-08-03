--!strict
--@title: AdminPageGlobal
--[[@description:
	The Global page, reached by the GlobalMode toggle: server-wide tools rather than per-player ones.

	Only the announcement is live. Duration, ImageID, the stock override and the Songs / Events /
	Polls buttons are drawn but have no AdminActions handler behind them yet, so they say so instead
	of failing silently -- see PARKED.
]]

local AdminKit = require(script.Parent.AdminKit)

local AdminPageGlobal = {}

-- Authored widget -> what it is waiting on. Wire one by deleting its row here and giving it a real
-- handler; a row that stays is a promise the panel has not kept.
local PARKED = {
	Set = "a shop stock override",
	Songs = "a music picker",
	Events = "an event trigger",
	Polls = "a poll builder",
}

local function boxIn(parent: Instance?, name: string): TextBox?
	local holder = parent and parent:FindFirstChild(name)
	return if holder then holder:FindFirstChildWhichIsA("TextBox") else nil
end

function AdminPageGlobal.build(section: Frame, ctx: AdminKit.Ctx)
	local messageBox = boxIn(section, "GlobalMessage")
	local durationBox = boxIn(section, "Duration")
	local imageBox = boxIn(section, "ImageID")
	local send = section:FindFirstChild("Send") :: GuiObject?

	if messageBox and send then
		local btn = AdminKit.clicker(send)
		ctx.motion(btn)
		-- The box keeps its text through the send: it is cleared by hand, because the two-click
		-- confirm would otherwise wipe it on the arming click and send an empty message on the next.
		ctx.bind(btn.Activated:Connect(function()
			if #messageBox.Text == 0 then
				ctx.status("Type a message first", false)
				return
			end
			-- Duration and ImageID sit beside this box but the server's announce takes neither, so
			-- say so rather than letting a typed number look like it landed.
			local extras = if (durationBox and #durationBox.Text > 0) or (imageBox and #imageBox.Text > 0)
				then " (duration/image not built yet — ignored)"
				else ""
			ctx.send({ action = "announce", text = messageBox.Text }, "announce to everyone" .. extras)
		end))
	else
		warn("[AdminPageGlobal] Global section missing GlobalMessage / Send; announcing disabled")
	end

	for name, waiting in PARKED do
		local node = section:FindFirstChild(name) :: GuiObject?
		if not node then
			continue
		end
		local btn = AdminKit.clicker(node)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(function()
			ctx.status(string.format("%s needs %s on the server first", name, waiting), false)
		end))
	end
end

return AdminPageGlobal
