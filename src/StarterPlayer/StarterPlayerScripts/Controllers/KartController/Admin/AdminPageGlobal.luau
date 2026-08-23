--!strict
--@title: AdminPageGlobal
--[[@description:
	The Global page, reached by the GlobalMode toggle: server-wide tools rather than per-player ones.

	The announcement, the Polls block (AdminPagePolls), Events (the global Volt drop) and Force (the
	timed "everyone drives X" event) are live.
	ImageID, the stock override and the Songs button are drawn but have no AdminActions handler
	behind them yet, so they say so instead of failing silently -- see PARKED.
]]

local RunService = game:GetService("RunService")

local AdminKit = require(script.Parent.AdminKit)
local AdminVoltPlaces = require(script.Parent.AdminVoltPlaces)
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local VoltDropConfig = Import("Config/VoltDropConfig")

local AdminPageGlobal = {}

-- Authored widget -> what it is waiting on. Wire one by deleting its row here and giving it a real
-- handler; a row that stays is a promise the panel has not kept.
local PARKED = {
	Set = "a shop stock override (its Stock box is the Volt place now)",
	Songs = "a music picker",
}

-- WHERE the global drop lands. The typed box wins (it takes anything /voltevent does, a map name or
-- a "lobby+desert" composite included); with it empty the event follows the Volts tab's Place card,
-- which is the same selection this page used to hardcode to "all".
local function eventPlace(typed: TextBox?): (string, string)
	local key, spec = VoltDropConfig.place(typed and typed.Text or nil)
	if key and spec then
		return key, spec.Label
	end
	local picked = AdminVoltPlaces.current()
	return picked.key, picked.label
end

-- The art labels the Events row "~ Other ~" and the number box "Duration (s)", and neither is true:
-- that row IS the Volt event, and the box is read in MINUTES. An admin hunting for the global drop
-- scanned Messages / Stock / Other and concluded the panel had none, so the words are corrected here
-- rather than left for whoever next opens the design.
local ROW_HEADER = { from = "~ Other ~", to = "~ Volt event ~" }
local DURATION_HINT = "Minutes (15)"
-- The Volt event needs a SECOND typed field, and this section has no layout -- 11 hand-placed
-- children, so a cloned row inherits the source's Position and lands exactly on top of it. That is
-- what the clone of `Duration` used to do: two identical boxes stacked, the copy on top, and the
-- minutes box underneath unreachable. `Stock` is an authored box on its own free row whose only
-- other use is a shop override nothing implements, so the place goes there instead of on a clone.
local PLACE_ROW = "Stock"
local PLACE_HINT = "Place (all, lobby, desert, lobby+desert)"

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

-- Case-insensitive id lookup, so the boxes take "tank" as readily as "Tank". Exact match only: a
-- prefix rule would make "Rocket" and "RocketRain" a coin flip.
local function matchId(typed: string, ids: { string }): string?
	local needle = string.lower((string.gsub(typed, "%s", "")))
	if #needle == 0 then
		return nil
	end
	for _, id in ids do
		if string.lower(id) == needle then
			return id
		end
	end
	return nil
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
	-- The design ships one number box for the event and no way to aim it; this is the second field.
	local placeBox = boxIn(section, PLACE_ROW)
	if placeBox then
		placeBox.Text = ""
		placeBox.PlaceholderText = PLACE_HINT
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
			if left > 0 then
				local where = workspace:GetAttribute(VoltDropConfig.Event.Attr)
				local _, spec = VoltDropConfig.place(if type(where) == "string" then where else nil)
				title.Text = string.format("%s ON, %dm left", if spec then spec.Label else "Volts", math.ceil(left / 60))
				return
			end
			local _, label = eventPlace(placeBox)
			title.Text = string.format("Start %s, %dm", label, armMinutes())
		end
		paint()
		ctx.bind(workspace:GetAttributeChangedSignal(VoltDropConfig.Event.Attr):Connect(paint))
		ctx.bind(workspace:GetAttributeChangedSignal(VoltDropConfig.Event.EndsAttr):Connect(paint))
		if durationBox then
			ctx.bind(durationBox:GetPropertyChangedSignal("Text"):Connect(paint))
		end
		if placeBox then
			ctx.bind(placeBox:GetPropertyChangedSignal("Text"):Connect(paint))
		end
		AdminVoltPlaces.onChange("global", paint)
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
			local key, label = eventPlace(placeBox)
			ctx.send({ action = "volts", op = "event", place = key, minutes = minutes },
				string.format("scatter Volts at %s on EVERY server for %dm", label, minutes))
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
