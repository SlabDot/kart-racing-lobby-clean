--!strict
--@title: AdminPageGlobal
--[[@description:
	The Global page, reached by the GlobalMode toggle: server-wide tools rather than per-player ones.

	The announcement, the Polls block (AdminPagePolls) and Events (the global Volt drop) are live.
	ImageID, the stock override and the Songs button are drawn but have no AdminActions handler
	behind them yet, so they say so instead of failing silently -- see PARKED.
]]

local RunService = game:GetService("RunService")

local AdminKit = require(script.Parent.AdminKit)
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local VoltDropConfig = Import("Config/VoltDropConfig")

local AdminPageGlobal = {}

-- Authored widget -> what it is waiting on. Wire one by deleting its row here and giving it a real
-- handler; a row that stays is a promise the panel has not kept.
local PARKED = {
	Set = "a shop stock override",
	Songs = "a music picker",
}

local EVENT_PLACE = "all" -- lobby + training area + every live map; /voltdrop <place> picks one

-- The art labels the Events row "~ Other ~" and the number box "Duration (s)", and neither is true:
-- that row IS the Volt event, and the box is read in MINUTES. An admin hunting for the global drop
-- scanned Messages / Stock / Other and concluded the panel had none, so the words are corrected here
-- rather than left for whoever next opens the design.
local ROW_HEADER = { from = "~ Other ~", to = "~ Volt event ~" }
local DURATION_HINT = "Minutes (15)"

local function boxIn(parent: Instance?, name: string): TextBox?
	local holder = parent and parent:FindFirstChild(name)
	return if holder then holder:FindFirstChildWhichIsA("TextBox") else nil
end

local function relabel(section: Frame)
	for _, child in section:GetChildren() do
		if child:IsA("TextLabel") and child.Text == ROW_HEADER.from then
			child.Text = ROW_HEADER.to
		end
	end
end

function AdminPageGlobal.build(section: Frame, ctx: AdminKit.Ctx)
	local messageBox = boxIn(section, "GlobalMessage")
	local durationBox = boxIn(section, "Duration")
	local imageBox = boxIn(section, "ImageID")
	local send = section:FindFirstChild("Send") :: GuiObject?

	relabel(section)
	if durationBox then
		durationBox.PlaceholderText = DURATION_HINT
	end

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
			-- Duration feeds the Events drop and ImageID nothing yet; the server's announce takes
			-- neither, so say so rather than letting a typed number look like it landed.
			local extras = if (durationBox and #durationBox.Text > 0) or (imageBox and #imageBox.Text > 0)
				then " (duration/image don't apply to an announcement — ignored)"
				else ""
			ctx.send({ action = "announce", text = messageBox.Text }, "announce to everyone" .. extras)
		end))
	else
		warn("[AdminPageGlobal] Global section missing GlobalMessage / Send; announcing disabled")
	end

	-- Events = the global Volt drop: every live server scatters the lobby, the training area and any
	-- map being raced, restocked until the clock runs out. This is the ONLY place it can be armed --
	-- the Volts tab holds the this-server drops. The button is the switch both ways, so what it says
	-- has to be the truth: it reads the workspace attributes the service replicates rather than
	-- remembering what this client last clicked, and ticks so a running event shows its own clock.
	local events = section:FindFirstChild("Events") :: GuiObject?
	if events then
		local btn = AdminKit.clicker(events)
		local title = AdminKit.title(events)
		ctx.motion(btn)

		local function secondsLeft(): number
			local place = workspace:GetAttribute(VoltDropConfig.Event.Attr)
			local ends = workspace:GetAttribute(VoltDropConfig.Event.EndsAttr)
			if type(place) ~= "string" or type(ends) ~= "number" then
				return 0
			end
			return math.max(0, ends - os.time())
		end

		local function armMinutes(): number
			local typed = tonumber(durationBox and durationBox.Text or "")
			if not typed or typed <= 0 then
				return VoltDropConfig.Event.DefaultMinutes
			end
			return math.min(math.floor(typed), VoltDropConfig.Event.MaxMinutes)
		end

		local function paint()
			if not title then
				return
			end
			local left = secondsLeft()
			title.Text = if left > 0
				then string.format("Volts ON, %dm left", math.ceil(left / 60))
				else string.format("Start Volts, %dm", armMinutes())
		end
		paint()
		ctx.bind(workspace:GetAttributeChangedSignal(VoltDropConfig.Event.Attr):Connect(paint))
		ctx.bind(workspace:GetAttributeChangedSignal(VoltDropConfig.Event.EndsAttr):Connect(paint))
		if durationBox then
			ctx.bind(durationBox:GetPropertyChangedSignal("Text"):Connect(paint))
		end
		local since = 0
		ctx.bind(RunService.Heartbeat:Connect(function(dt)
			since += dt
			if since >= 1 and section.Visible then
				since = 0
				paint()
			end
		end))

		ctx.bind(btn.Activated:Connect(function()
			local left = secondsLeft()
			if left > 0 then
				ctx.send({ action = "volts", op = "event", mode = "stop" },
					string.format("stop the Volt drop everywhere (%dm left)", math.ceil(left / 60)))
				return
			end
			local minutes = armMinutes()
			ctx.send({ action = "volts", op = "event", place = EVENT_PLACE, minutes = minutes },
				string.format("scatter Volts on EVERY server for %dm", minutes))
		end))
	else
		warn("[AdminPageGlobal] Global section missing Events; the global Volt drop has no button")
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
