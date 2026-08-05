--!strict
--@title: AdminPageVolts
--[[@description:
	The Volts category: hand the selected target Volts (negative takes them away) on the amount row,
	and the track-drop tools on the card grid -- the panel side of /voltdrop, /volttest and /voltrush.

	The drops are server-wide, so they ignore the target picker; with no race running they land in a
	ring around whoever clicked, which is what makes them usable from the lobby.
]]

local AdminKit = require(script.Parent.AdminKit)

local AdminPageVolts = {}

local DROP_COUNTS = { 40, 100 }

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
	local function card(label: string, payload: { [string]: any })
		order += 1
		local node = AdminKit.clone(template, section, "Volts_" .. label, order)
		ctx.track(node)
		local title = AdminKit.title(node)
		if title then
			title.Text = label
		end
		local btn = AdminKit.clicker(node)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(function()
			ctx.send(payload)
		end))
	end

	for _, n in DROP_COUNTS do
		card("Drop " .. n, { action = "volts", op = "drop", amount = n })
	end
	card("Clear Drops", { action = "volts", op = "clear" })
	card("Volt Test", { action = "volts", op = "test" })
	card("Rush On", { action = "volts", op = "rush", mode = "on" })
	card("Rush Off", { action = "volts", op = "rush", mode = "off" })
	card("Rush Auto", { action = "volts", op = "rush", mode = "auto" })

	fit(order)
end

return AdminPageVolts
