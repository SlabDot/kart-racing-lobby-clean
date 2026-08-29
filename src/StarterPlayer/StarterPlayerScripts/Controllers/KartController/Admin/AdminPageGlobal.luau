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
local Msg = Import("Config/AdminMessages")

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

-- The art labels the Events row "~ Other ~", which is not true: that row IS the Volt event. An admin
-- hunting for the global drop scanned Messages / Stock / Other and concluded the panel had none, so
-- the word is corrected here rather than left for whoever next opens the design.
local ROW_HEADER = { from = "~ Other ~", to = "~ Volt event ~" }
local STOCK_HEADER = "~ Stock ~"
-- The authored `Duration (s)` box, doing what it says at last: how long the announcement stays on
-- screen, in SECONDS. It used to be read as the Volt event's MINUTES -- one number for two things, and
-- the half that sat next to the message was the half that did nothing.
local DURATION_HINT = "Seconds on screen (8)"
local ANNOUNCE_DEFAULT_SECONDS = 8
local ANNOUNCE_MAX_SECONDS = 120
-- The Volt event needs a SECOND typed field. It used to borrow the authored `Stock` box, because this
-- section has no layout -- 11 hand-placed children, so a clone parented HERE lands exactly on top of
-- its source. A row parented into `Main` does not have that problem (Main is a list), which is what
-- AdminPanel.borrowRow does and what the place uses now.
local PLACE_HINT = "Place (all, lobby, desert, lobby+desert)"
-- The Volt event's own minutes, moved onto a borrowed row when `Duration` went back to the message.
local VOLT_MINUTES_HINT = "Minutes (15)"
local VOLT_MINUTES_HEADING = "Volt event minutes"
local STOCK_HINT = "pick a car or ability"
-- Skin Wheels, handed to everybody at once. Two rows rather than one with a switch: the row's authored
-- widgets are a heading, a box and a button, and a button that both chooses the wheel and gives it is
-- the widget-that-does-two-things this page has been bitten by before.
local WHEEL_ROWS = {
	{ id = "crate_basic", heading = Msg.Wheels.Basic, name = "Basic Skin Wheel" },
	{ id = "crate_gold", heading = Msg.Wheels.Exclusive, name = "Exclusive Skin Wheel" },
}
local WHEEL_MAX = 99
local STOCK_PICK_HEADING = "What to sell"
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

-- The section is hand-placed art -- no layout -- and it interleaves two features: the stock box sits
-- between the announcement and the Volt event card, while the REST of both features are borrowed rows
-- below the whole section. No ordering of those rows can unpick that, so the stock half leaves the
-- section for rows of its own and the Volt event block slides up into the gap it leaves. Measured off
-- the two headers rather than written as numbers, so nudging the art in Studio moves this with it.
local function regroup(section: Frame): boolean
	local stockHead: TextLabel? = nil
	local voltHead: TextLabel? = nil
	for _, child in section:GetChildren() do
		if child:IsA("TextLabel") then
			if child.Text == STOCK_HEADER then
				stockHead = child
			elseif child.Text == ROW_HEADER.from or child.Text == ROW_HEADER.to then
				voltHead = child
			end
		end
	end
	if not (stockHead and voltHead) then
		return false
	end
	local top = (voltHead :: TextLabel).Position.Y.Scale
	local lift = top - (stockHead :: TextLabel).Position.Y.Scale
	if lift <= 0 then
		return false -- already regrouped, or an art order this was not written for
	end
	-- Collected before anything moves: shifting as we walk would re-test widgets against a line that
	-- has already passed them.
	local block: { GuiObject } = {}
	for _, child in section:GetChildren() do
		if child:IsA("GuiObject") and child.Position.Y.Scale >= top then
			table.insert(block, child)
		end
	end
	for _, node in block do
		local at = node.Position
		node.Position = UDim2.new(at.X.Scale, at.X.Offset, at.Y.Scale - lift, at.Y.Offset)
	end
	for _, name in { "Stock", "Set" } do
		local node = section:FindFirstChild(name)
		if node and node:IsA("GuiObject") then
			node.Visible = false
		end
	end
	;(stockHead :: TextLabel).Visible = false
	return true
end

-- One wheel row. `target` is written rather than left to the rail: this lever means EVERYONE by
-- design, and the reach switch decides whether that is this server or all of them.
local function buildWheelRow(row: Frame?, spec: { id: string, heading: string, name: string }, ctx: AdminKit.Ctx)
	if not row then
		return
	end
	local box = boxIn(row, "TextBox")
	local heading = AdminKit.title(row)
	local icon = heading and heading:FindFirstChild("AbilityIcon")
	if icon and icon:IsA("GuiObject") then
		icon.Visible = false
	end
	AdminKit.capText(heading, 24)
	if heading then
		heading.Text = spec.heading
	end
	if box then
		box.Text = ""
		box.PlaceholderText = Msg.Wheels.Count
	end
	local apply = row:FindFirstChild("Apply") :: GuiObject?
	if not apply then
		return
	end
	local label = AdminKit.title(apply)
	if label then
		label.Text = Msg.Wheels.Give
	end
	local btn = AdminKit.clicker(apply)
	ctx.motion(btn)
	ctx.bind(btn.Activated:Connect(function()
		local typed = math.floor(tonumber(if box then box.Text else "") or 1)
		local count = math.clamp(typed, 1, WHEEL_MAX)
		-- Always a two-click confirm, local reach included: there is no taking a wheel back off a
		-- server full of people once it has landed in their inventories.
		ctx.send({
			action = "gift", kind = "Items", id = spec.id, qty = count,
			target = "all", scope = AdminScope.field(),
		}, Msg.fill(Msg.Wheels.Confirm, { count = count, name = spec.name, reach = AdminScope.reach() }))
	end))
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

function AdminPageGlobal.build(section: Frame, placeRow: Frame?, stockRow: Frame?, voltMinutesRow: Frame?,
	stockPickRow: Frame?, wheelRows: { Frame? }, ctx: AdminKit.Ctx)
	local messageBox = boxIn(section, "GlobalMessage")
	local durationBox = boxIn(section, "Duration")
	local imageBox = boxIn(section, "ImageID")
	local send = section:FindFirstChild("Send") :: GuiObject?

	regroup(section)
	relabel(section)
	if durationBox then
		durationBox.PlaceholderText = DURATION_HINT
	end
	-- The design ships one number box for the event and no way to aim it; this borrowed row is the
	-- second field. It used to be the authored Stock box, which is now doing its own job again.
	-- The Volt event's minutes, on a row of its own now that the authored `Duration` box beside the
	-- message is the message's own timer. One box, one meaning.
	local voltMinutesBox: TextBox? = nil
	if voltMinutesRow then
		local holder = voltMinutesRow:FindFirstChild("TextBox")
		voltMinutesBox = holder and holder:FindFirstChildWhichIsA("TextBox") :: TextBox?
		local heading = AdminKit.title(voltMinutesRow)
		if heading then
			heading.Text = VOLT_MINUTES_HEADING
		end
		if voltMinutesBox then
			voltMinutesBox.PlaceholderText = VOLT_MINUTES_HINT
		end
	end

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

	-- STOCK. Pick a kart or an ability, set how long, press START, and it is held in the shop until the
	-- clock runs out. A different lever from Force: this one puts it on SALE, so a player still chooses
	-- it and pays for it.
	--
	-- On a borrowed row rather than the authored `Stock` box + `Set` button, which regroup() has hidden:
	-- those two sat above the Volt event card while the duration row sits below it, so the one lever
	-- read as two halves with somebody else's feature in between.
	local stockBox: TextBox? = nil
	if stockPickRow then
		stockBox = boxIn(stockPickRow, "TextBox")
		local heading = AdminKit.title(stockPickRow)
		local icon = heading and heading:FindFirstChild("AbilityIcon")
		if icon and icon:IsA("GuiObject") then
			icon.Visible = false
		end
		AdminKit.capText(heading, 18)
		if heading then
			heading.Text = STOCK_PICK_HEADING
		end
	end
	local function pick()
		AdminScreenPicker.open({
			kinds = { "Karts", "Abilities" },
			onPick = function(_id, name)
				if stockBox then
					stockBox.Text = name
				end
				ctx.status(Msg.fill(Msg.Stock.Picked, { name = name }))
			end,
		})
	end
	if stockBox then
		local box = stockBox
		box.Text = ""
		box.PlaceholderText = STOCK_HINT
		-- Typing assumes you know the name, which is the thing an admin opening a panel does not. The
		-- box stays for when you do; clicking it opens the list instead of asking you to remember.
		box.ClearTextOnFocus = false
		ctx.bind(box.Focused:Connect(function()
			-- Released immediately: the picker is a whole screen, and a caret blinking behind it is a
			-- keyboard that swallows every key the panel binds.
			box:ReleaseFocus()
			pick()
		end))
	end
	local pickBtn = stockPickRow and stockPickRow:FindFirstChild("Apply") :: GuiObject?
	if pickBtn then
		local label = AdminKit.title(pickBtn)
		if label then
			label.Text = "Choose"
		end
		local btn = AdminKit.clicker(pickBtn)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(pick))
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
				return if #typed > 0 then Msg.fill(Msg.Stock.IdleWith, { name = typed }) else Msg.Stock.Idle
			end,
			start = function(minutes)
				local typed = if stockBox then (string.gsub(stockBox.Text, "^%s*(.-)%s*$", "%1")) else ""
				local confirm = Msg.fill(Msg.Stock.Confirm,
					{ name = typed, minutes = minutes, reach = AdminScope.reach() })
				return { action = "stock", id = typed, minutes = minutes, scope = AdminScope.field() }, confirm
			end,
			stop = function()
				local confirm = Msg.fill(Msg.Stock.ConfirmStop, { reach = AdminScope.reach() })
				return { action = "stock", op = "stop", scope = AdminScope.field() }, confirm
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

	for i, spec in WHEEL_ROWS do
		buildWheelRow(wheelRows[i], spec, ctx)
	end

	local function announceSeconds(): number
		local typed = tonumber(durationBox and durationBox.Text or "")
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
				ctx.status(Msg.Announce.Empty, false)
				return
			end
			-- ImageID still has no handler, so a typed id is called out rather than left looking like it
			-- landed. Duration IS the message timer now, so it is no longer on this list.
			local extras = if imageBox and #imageBox.Text > 0 then Msg.Announce.NoImage else ""
			local seconds = announceSeconds()
			ctx.send({ action = "announce", text = messageBox.Text, seconds = seconds },
				Msg.fill(Msg.Announce.Confirm, { seconds = seconds, extras = extras }))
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
			local typed = tonumber(voltMinutesBox and voltMinutesBox.Text or "")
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
		if voltMinutesBox then
			ctx.bind(voltMinutesBox:GetPropertyChangedSignal("Text"):Connect(paint))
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
