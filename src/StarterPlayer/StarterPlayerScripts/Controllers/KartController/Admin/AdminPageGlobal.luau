--!strict
--@title: AdminPageGlobal
--[[@description:
	The Global page, reached by the GlobalMode toggle: server-wide tools rather than per-player ones.

	The announcement, Events (the global Volt drop) and Stock (hold one kart or ability in the shop)
	are live. ImageID and Songs are drawn but have no AdminActions handler behind them yet, so they say
	so instead of failing silently -- see PARKED.

	`Stock` was drawn as "Car/Ability Name" with a Set button beside it, and for a while the code used
	the BOX as the Volt event's place while leaving Set dead -- a widget that named one thing and did
	another, which is worse than one that is missing. The place has its own borrowed row now and Stock
	does what it says.
]]

local RunService = game:GetService("RunService")

local AdminKit = require(script.Parent.AdminKit)
local AdminScope = require(script.Parent.AdminScope)
local AdminScreenPicker = require(script.Parent.AdminScreenPicker)
local AdminTimedRow = require(script.Parent.AdminTimedRow)
local AdminVoltPlaces = require(script.Parent.AdminVoltPlaces)
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local VoltDropConfig = Import("Config/VoltDropConfig")

local AdminPageGlobal = {}

-- Authored widget -> what it is waiting on. Wire one by deleting its row here and giving it a real
-- handler; a row that stays is a promise the panel has not kept.
local PARKED: { [string]: string } = {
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
-- The Volt event needs a SECOND typed field. It used to borrow the authored `Stock` box, because this
-- section has no layout -- 11 hand-placed children, so a clone parented HERE lands exactly on top of
-- its source. A row parented into `Main` does not have that problem (Main is a list), which is what
-- AdminPanel.borrowRow does and what the place uses now.
local PLACE_HINT = "Place (all, lobby, desert, lobby+desert)"
-- How long the announcement stays on screen, in SECONDS. Its own borrowed row rather than the authored
-- `Duration` box beside the message: that one is the Volt event's MINUTES, and one number meaning two
-- units is how the message field ended up doing nothing at all for months.
local SECONDS_HINT = "Seconds on screen (8)"
local SECONDS_HEADING = "Message seconds"
local ANNOUNCE_DEFAULT_SECONDS = 8
local ANNOUNCE_MAX_SECONDS = 120
local STOCK_HINT = "pick a car or ability"
-- Written by AdminActions.stockOp onto Workspace; there is no remote for the pin, and a countdown
-- driven from the server's own deadline cannot drift out of agreement with it.
local STOCK_ATTR = "StockPin"
local STOCK_ENDS_ATTR = "StockPinEnds"
local STOCK_BY_ATTR = "StockPinBy"
local STOCK_DEFAULT_MINUTES = 30
local STOCK_MAX_MINUTES = 720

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

function AdminPageGlobal.build(section: Frame, placeRow: Frame?, stockRow: Frame?, secondsRow: Frame?, ctx: AdminKit.Ctx)
	local messageBox = boxIn(section, "GlobalMessage")
	local durationBox = boxIn(section, "Duration")
	local imageBox = boxIn(section, "ImageID")
	local send = section:FindFirstChild("Send") :: GuiObject?

	relabel(section)
	if durationBox then
		durationBox.PlaceholderText = DURATION_HINT
	end
	-- The design ships one number box for the event and no way to aim it; this borrowed row is the
	-- second field. It used to be the authored Stock box, which is now doing its own job again.
	local placeBox: TextBox? = nil
	if placeRow then
		local holder = placeRow:FindFirstChild("TextBox")
		placeBox = holder and holder:FindFirstChildWhichIsA("TextBox") :: TextBox?
		local heading = AdminKit.title(placeRow)
		local icon = heading and heading:FindFirstChild("AbilityIcon")
		if icon and icon:IsA("GuiObject") then
			icon.Visible = false
		end
		AdminKit.capText(heading, 18)
		if heading then
			heading.Text = "Volt drop lands at"
		end
		-- The row's own button has nothing to press here: the Events card below reads this box when it
		-- arms, so a second button would be a second way to do one thing.
		local apply = placeRow:FindFirstChild("Apply") :: GuiObject?
		if apply then
			apply.Visible = false
		end
	end
	if placeBox then
		placeBox.Text = ""
		placeBox.PlaceholderText = PLACE_HINT
	end

	-- STOCK. Type a kart or an ability, press Set, and it is held in the shop until Clear. A different
	-- lever from Force: this one puts it on SALE, so a player still chooses it and pays for it.
	local stockBox = boxIn(section, "Stock")
	local setBtn = section:FindFirstChild("Set") :: GuiObject?
	if stockBox then
		stockBox.Text = ""
		stockBox.PlaceholderText = STOCK_HINT
		-- Typing assumes you know the name, which is the thing an admin opening a panel does not. The
		-- box stays for when you do; clicking it opens the list instead of asking you to remember.
		stockBox.ClearTextOnFocus = false
		ctx.bind(stockBox.Focused:Connect(function()
			-- Released immediately: the picker is a whole screen, and a caret blinking behind it is a
			-- keyboard that swallows every key the panel binds.
			stockBox:ReleaseFocus()
			AdminScreenPicker.open({
				kinds = { "Karts", "Abilities" },
				onPick = function(_id, name)
					stockBox.Text = name
					ctx.status(string.format("Selected %s — press Set", name))
				end,
			})
		end))
	end
	-- `Set` opens the LIST. It used to arm the pin, which left the box as the only way to say what --
	-- and the box assumes you know the name, which is what the picker exists to stop assuming. Arming
	-- moved to the row below, where the duration is.
	if setBtn then
		local label = AdminKit.title(setBtn)
		if label then
			label.Text = "Choose"
		end
		local btn = AdminKit.clicker(setBtn)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(function()
			AdminScreenPicker.open({
				kinds = { "Karts", "Abilities" },
				onPick = function(_id, name)
					if stockBox then
						stockBox.Text = name
					end
					ctx.status(string.format("Selected %s — set how long, then START", name))
				end,
			})
		end))
	end

	-- How long, and how long is left. Same row every timed thing on this tab uses, so a pinned item
	-- reads exactly like a running Force event or a disco.
	local stockHandle: AdminTimedRow.Handle? = nil
	if stockRow then
		stockHandle = AdminTimedRow.build(stockRow, ctx, {
			name = "Shop stock",
			whatAttr = STOCK_ATTR,
			descAttr = STOCK_ATTR, -- it holds the item's NAME, which is the description here
			endsAttr = STOCK_ENDS_ATTR,
			byAttr = STOCK_BY_ATTR,
			defaultMinutes = STOCK_DEFAULT_MINUTES,
			maxMinutes = STOCK_MAX_MINUTES,
			stopLabel = "UNPIN",
			idle = function()
				local typed = if stockBox then (string.gsub(stockBox.Text, "^%s*(.-)%s*$", "%1")) else ""
				return if #typed > 0 then "Sell " .. typed else "Choose what to sell"
			end,
			start = function(minutes)
				local typed = if stockBox then (string.gsub(stockBox.Text, "^%s*(.-)%s*$", "%1")) else ""
				return { action = "stock", id = typed, minutes = minutes, scope = AdminScope.field() },
					string.format("sell %s in the shop for %dm, %s", typed, minutes, AdminScope.reach())
			end,
			stop = function()
				return { action = "stock", op = "stop", scope = AdminScope.field() },
					string.format("put the shop back to its usual rotation for %s", AdminScope.reach())
			end,
		})
	end
	-- The row's heading names whatever the box holds, so a pick has to reach it at once. Its own tick
	-- would get there within half a second, which is long enough to read as the pick not landing.
	if stockBox and stockHandle then
		local handle = stockHandle
		ctx.bind(stockBox:GetPropertyChangedSignal("Text"):Connect(function()
			handle.repaint()
		end))
	end

	local secondsBox: TextBox? = nil
	if secondsRow then
		local holder = secondsRow:FindFirstChild("TextBox")
		secondsBox = holder and holder:FindFirstChildWhichIsA("TextBox") :: TextBox?
		local heading = AdminKit.title(secondsRow)
		if heading then
			heading.Text = SECONDS_HEADING
		end
		if secondsBox then
			secondsBox.PlaceholderText = SECONDS_HINT
		end
	end

	local function announceSeconds(): number
		local typed = tonumber(secondsBox and secondsBox.Text or "")
		if not typed or typed <= 0 then
			return ANNOUNCE_DEFAULT_SECONDS
		end
		return math.min(math.floor(typed), ANNOUNCE_MAX_SECONDS)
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
			-- Duration is the Volt event's minutes and ImageID has no handler yet; neither reaches an
			-- announcement, so a number typed in them is called out rather than left looking like it
			-- landed. How long the message stays up is the row below, in seconds.
			local extras = if (durationBox and #durationBox.Text > 0) or (imageBox and #imageBox.Text > 0)
				then " (Duration/ImageID are not the message timer — use Message seconds)"
				else ""
			local seconds = announceSeconds()
			ctx.send({ action = "announce", text = messageBox.Text, seconds = seconds },
				string.format("announce to everyone for %ds%s", seconds, extras))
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
