--!strict
--@title: AdminPageVolts
--[[@description:
	The Volts category: hand the selected target Volts (negative takes them away) on the amount row,
	and the drop tools on the card grid -- the panel side of /voltdrop, /voltevent, /volttest and
	/voltrush.

	The drops are server-wide, so they ignore the target picker. A PLACE card cycles where they land
	(AdminVoltPlaces, shared with the Global page) and the two cards under it drop there on this
	server or arm the same place on EVERY live server. The global switch is on the Global page too;
	it is here as well because this is the tab an admin opens looking for Volts.
]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AdminKit = require(script.Parent.AdminKit)
local AdminVoltPlaces = require(script.Parent.AdminVoltPlaces)
local VoltDropConfig = require(ReplicatedStorage.Config.VoltDropConfig)

local AdminPageVolts = {}

local DROP_COUNTS = { 40, 100 }
-- Quick places, kept as their own cards because they are the three an admin reaches for; everything
-- else (every map, the queue pads, the shops, "everything") is on the Place cycler.
local DROP_PLACES = {
	{ key = "lobby", label = "Lobby" },
	{ key = "training", label = "Training" },
	{ key = "maps", label = "Maps" },
}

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

	for _, n in DROP_COUNTS do
		sendCard("Drop " .. n, { action = "volts", op = "drop", amount = n })
	end
	for _, place in DROP_PLACES do
		sendCard("Drop " .. place.label, { action = "volts", op = "drop", place = place.key })
	end

	local repaints: { () -> () } = {}
	table.insert(repaints, card("Place", function()
		return "Place: " .. AdminVoltPlaces.current().label
	end, function()
		local picked = AdminVoltPlaces.step(1)
		ctx.status(string.format("Drops aim at %s", picked.label), true)
	end))
	table.insert(repaints, card("DropPlace", function()
		return "Drop " .. AdminVoltPlaces.current().label
	end, function()
		local place = AdminVoltPlaces.current()
		ctx.send({ action = "volts", op = "drop", place = place.key })
	end))
	table.insert(repaints, card("GlobalMinutes", function()
		return string.format("Global for %dm", AdminVoltPlaces.minutes())
	end, function()
		ctx.status(string.format("A global drop will run %dm", AdminVoltPlaces.stepMinutes()), true)
	end))
	-- One switch both ways, and it reads the workspace attributes the service replicates rather than
	-- what this client last pressed: another admin's event has to show up here as running.
	table.insert(repaints, card("Global", function()
		local left = eventSecondsLeft()
		if left > 0 then
			return string.format("Stop global (%dm)", math.ceil(left / 60))
		end
		return "Global " .. AdminVoltPlaces.current().label
	end, function()
		if eventSecondsLeft() > 0 then
			ctx.send({ action = "volts", op = "event", mode = "stop" }, "stop the Volt drop on every server")
			return
		end
		local place = AdminVoltPlaces.current()
		local minutes = AdminVoltPlaces.minutes()
		ctx.send({ action = "volts", op = "event", place = place.key, minutes = minutes },
			string.format("scatter Volts at %s on EVERY server for %dm", place.label, minutes))
	end))

	sendCard("Clear Drops", { action = "volts", op = "clear" })
	sendCard("Volt Test", { action = "volts", op = "test" })
	sendCard("Rush On", { action = "volts", op = "rush", mode = "on" })
	sendCard("Rush Off", { action = "volts", op = "rush", mode = "off" })
	sendCard("Rush Auto", { action = "volts", op = "rush", mode = "auto" })

	local function repaint()
		for _, paint in repaints do
			paint()
		end
	end
	ctx.bind(workspace:GetAttributeChangedSignal(VoltDropConfig.Event.Attr):Connect(repaint))
	ctx.bind(workspace:GetAttributeChangedSignal(VoltDropConfig.Event.EndsAttr):Connect(repaint))
	AdminVoltPlaces.onChange("volts", repaint)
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
