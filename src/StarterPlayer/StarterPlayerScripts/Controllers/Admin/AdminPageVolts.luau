--!strict
--@title: AdminPageVolts
--[[@description:
	The Volts category: hand the selected target Volts (negative takes them away) on the amount row,
	and the drop tools on the card grid -- the panel side of /voltdrop, /voltevent, /volttest and
	/voltrush.

	The drops ignore the target picker. They are aimed by the four LEVERS at the top of the grid --
	reach, place, amount, minutes -- and fired by the cards under them, which say what they will do
	with the levers as they stand. Reach is AdminScope, the same THIS SERVER / EVERY SERVER switch the
	Server tab carries, so the words mean one thing panel-wide: this server scatters once, every server
	arms the restocked event at that place. Volt day follows the same switch.

	The cards used to be pairs -- "Drop Lobby" beside "Global Lobby", "Drop 40" beside "Drop 100" -- and
	a count with no place in its name read as an amount of nothing in particular. A lever the fire cards
	quote is one thing to read instead of two to tell apart.
]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AdminKit = require(script.Parent.AdminKit)
local AdminScope = require(script.Parent.AdminScope)
local AdminVoltPlaces = require(script.Parent.AdminVoltPlaces)
local VoltDropConfig = require(ReplicatedStorage.Config.VoltDropConfig)

local AdminPageVolts = {}

local DROP_AMOUNTS = { 25, 40, 100, 200 }
-- Quick places, kept as their own cards because they are the three an admin reaches for; everything
-- else (every map, the queue pads, the shops, "everything") is on the Place cycler.
local DROP_PLACES = {
	{ key = "lobby", label = "Lobby" },
	{ key = "training", label = "Training" },
	{ key = "maps", label = "Maps" },
}

-- A GLOBAL volt day: the switch is on with an end time beside it. A /voltrush on this server alone
-- writes the switch and no clock, and must not read as an event this panel can stop.
local function rushSecondsLeft(): number
	local ends = workspace:GetAttribute(VoltDropConfig.Event.EndsAttr)
	if workspace:GetAttribute(VoltDropConfig.Rush.Attr) ~= true or type(ends) ~= "number" then
		return 0
	end
	return math.max(0, ends - os.time())
end

local function eventSecondsLeft(): number
	local place = workspace:GetAttribute(VoltDropConfig.Event.Attr)
	local ends = workspace:GetAttribute(VoltDropConfig.Event.EndsAttr)
	if type(place) ~= "string" or type(ends) ~= "number" then
		return 0
	end
	return math.max(0, ends - os.time())
end

function AdminPageVolts.build(section: Frame, amountRow: Frame?, ctx: AdminKit.Ctx)
	local holder = amountRow and amountRow:FindFirstChild("TextBox")
	local amountBox = holder and holder:FindFirstChildWhichIsA("TextBox")
	local apply = amountRow and amountRow:FindFirstChild("Apply") :: GuiObject?

	if amountBox and apply then
		local btn = AdminKit.clicker(apply)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(function()
			local n = tonumber(amountBox.Text)
			if not n or n == 0 then
				ctx.status("Type a Volts amount first", false)
				return
			end
			ctx.send({ action = "gift", kind = "Volts", qty = math.floor(n) })
			ctx.status(string.format("%+d Volts → %s", math.floor(n), ctx.targetLabel()), true)
		end))
	else
		warn("[AdminPageVolts] VoltsAmount missing TextBox / Apply; giving Volts disabled")
	end

	local grid = section:FindFirstChildOfClass("UIGridLayout")
	local template = AdminKit.template(section, "Action")
	if not (grid and template) then
		warn("[AdminPageVolts] Volts section missing Action / UIGridLayout; drop tools disabled")
		return
	end
	local fit = AdminKit.rowFitter(section, grid)

	local order = 0
	-- `label` is a function so a card can redraw itself: the place cycler and the global switch both
	-- say what they will do NEXT, and that changes under them.
	local function card(name: string, label: string | (() -> string), onClick: () -> ()): () -> ()
		order += 1
		local node = AdminKit.clone(template, section, "Volts_" .. name, order)
		ctx.track(node)
		local title = AdminKit.title(node)
		local function paint()
			if title then
				title.Text = if type(label) == "function" then label() else label
			end
		end
		paint()
		local btn = AdminKit.clicker(node)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(onClick))
		return paint
	end

	local function sendCard(label: string, payload: { [string]: any }, confirm: string?)
		card(label, label, function()
			ctx.send(payload, confirm)
		end)
	end

	local repaints: { () -> () } = {}
	local function repaint()
		for _, paint in repaints do
			paint()
		end
	end
	-- A card whose face changes: it says what it will do NEXT, and the levers move under it.
	local function lever(name: string, label: () -> string, onClick: () -> ())
		table.insert(repaints, card(name, label, onClick))
	end

	local amountIndex = 1
	local function amount(): number
		return DROP_AMOUNTS[amountIndex] or DROP_AMOUNTS[1]
	end

	lever("Reach", function()
		return "Reach: " .. AdminScope.label()
	end, function()
		AdminScope.toggle()
		ctx.status(if AdminScope.isGlobal()
			then string.format("Volt drops arm EVERY server for %dm", AdminVoltPlaces.minutes())
			else "Volt drops land on this server only", true)
	end)
	lever("Place", function()
		return "Place: " .. AdminVoltPlaces.current().label
	end, function()
		ctx.status(string.format("Drops aim at %s", AdminVoltPlaces.step(1).label), true)
	end)
	lever("Amount", function()
		return string.format("Amount: %d", amount())
	end, function()
		amountIndex = amountIndex % #DROP_AMOUNTS + 1
		repaint()
		ctx.status(string.format("%d bolts per drop", amount()), true)
	end)
	lever("Minutes", function()
		return string.format("Global runs %dm", AdminVoltPlaces.minutes())
	end, function()
		ctx.status(string.format("A global drop will run %dm", AdminVoltPlaces.stepMinutes()), true)
	end)

	-- THIS SERVER scatters once; EVERY SERVER arms the event that keeps the same place stocked.
	local function fire(placeKey: string, label: string)
		if not AdminScope.isGlobal() then
			ctx.send({ action = "volts", op = "drop", place = placeKey, amount = amount() })
			return
		end
		local minutes = AdminVoltPlaces.minutes()
		ctx.send({ action = "volts", op = "event", place = placeKey, minutes = minutes, amount = amount() },
			string.format("scatter %d Volts at %s on EVERY server for %dm", amount(), label, minutes))
	end

	-- The picked place, and the switch that calls a running event off. It reads the workspace
	-- attributes the service replicates rather than what this client last pressed: another admin's
	-- event has to show up here as running.
	lever("Drop", function()
		local left = eventSecondsLeft()
		if left > 0 and AdminScope.isGlobal() then
			return string.format("Stop global (%dm)", math.ceil(left / 60))
		end
		return (if AdminScope.isGlobal() then "Global at " else "Drop at ") .. AdminVoltPlaces.current().label
	end, function()
		if eventSecondsLeft() > 0 and AdminScope.isGlobal() then
			ctx.send({ action = "volts", op = "event", mode = "stop" }, "stop the Volt drop on every server")
			return
		end
		local place = AdminVoltPlaces.current()
		fire(place.key, place.label)
	end)
	for _, place in DROP_PLACES do
		local entry = place
		lever("Drop" .. entry.key, function()
			return (if AdminScope.isGlobal() then "Global " else "Drop ") .. entry.label
		end, function()
			fire(entry.key, entry.label)
		end)
	end

	-- Volt day: globally it is the timed record every server reads, here it is the plain switch.
	lever("Rush", function()
		if not AdminScope.isGlobal() then
			return if workspace:GetAttribute(VoltDropConfig.Rush.Attr) == true then "Volt day: off" else "Volt day: on"
		end
		local left = rushSecondsLeft()
		if left > 0 then
			return string.format("Stop volt day (%dm)", math.ceil(left / 60))
		end
		return "Volt day at " .. AdminVoltPlaces.current().label
	end, function()
		if not AdminScope.isGlobal() then
			local on = workspace:GetAttribute(VoltDropConfig.Rush.Attr) == true
			ctx.send({ action = "volts", op = "rush", mode = if on then "off" else "on" })
			return
		end
		if rushSecondsLeft() > 0 then
			ctx.send({ action = "volts", op = "rush", scope = "global", mode = "stop" }, "call volt day off everywhere")
			return
		end
		local place = AdminVoltPlaces.current()
		local minutes = AdminVoltPlaces.minutes()
		ctx.send({ action = "volts", op = "rush", scope = "global", place = place.key, minutes = minutes },
			string.format("volt day on EVERY server for %dm, %s kept stocked", minutes, place.label))
	end)
	sendCard("Volt day: calendar", { action = "volts", op = "rush", mode = "auto" })

	sendCard("Clear drops", { action = "volts", op = "clear" })
	sendCard("Volt test", { action = "volts", op = "test" })

	ctx.bind(workspace:GetAttributeChangedSignal(VoltDropConfig.Event.Attr):Connect(repaint))
	ctx.bind(workspace:GetAttributeChangedSignal(VoltDropConfig.Event.EndsAttr):Connect(repaint))
	ctx.bind(workspace:GetAttributeChangedSignal(VoltDropConfig.Rush.Attr):Connect(repaint))
	AdminVoltPlaces.onChange("volts", repaint)
	AdminScope.onChange("volts", repaint)
	-- The countdown on the running switch, cheap enough to tick a second at a time.
	local since = 0
	ctx.bind(RunService.Heartbeat:Connect(function(dt)
		since += dt
		if since >= 1 then
			since = 0
			repaint()
		end
	end))

	fit(order)
end

return AdminPageVolts
