--!strict
--@title: AdminTimedRow
--[[@description:
	The "for how long, and how long is left" row, shared by every timed server-wide event on the
	panel (Force, Disco). One borrowed `VoltsAmount` row does all three jobs the event needs:

	  Title   -> the live readout. The event's name and a m:ss countdown while it runs.
	  TextBox -> the duration, TYPED. It replaced a card per duration (5m / 15m / 30m), which is a
	             menu of guesses rather than an answer -- and never had the number you actually wanted.
	  Apply   -> START while nothing is running, STOP while something is.

	The row reads the event's OWN replicated attributes rather than remembering what this client last
	clicked, so an event armed from another server (or another admin) shows its real clock here.
]]

local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local AdminKit = require(script.Parent.AdminKit)

local AdminTimedRow = {}

export type Spec = {
	name: string, -- "Force" / "Disco": what the readout calls the event when nothing is running
	whatAttr: string, -- Workspace attribute whose PRESENCE means something is running
	-- Optional: an attribute holding a DESCRIPTION of what is running ("Tank + Rocket"), shown in
	-- place of `name`. Separate from whatAttr because presence and description are not always the
	-- same value -- the disco's presence attribute holds the admin's NAME, and reading it as a
	-- description gave "Cata 2:07 left" for a party.
	descAttr: string?,
	endsAttr: string, -- Workspace attribute holding its os.time() deadline
	defaultMinutes: number,
	maxMinutes: number,
	-- Optional Workspace attribute naming who armed it. Worth showing: more than one person has this
	-- panel, and "someone started this" is a different thought from "I started this".
	byAttr: string?,
	-- What the button says while the event runs. "STOP" is true of the event but says nothing about
	-- what happens to the PLAYERS, which is the half being decided: Force hands their karts back, a
	-- disco just ends. Defaults to "STOP" for a caller with nothing better to say.
	stopLabel: string?,
	-- What the START button sends, given the typed minutes. Returns the payload and the confirm line.
	start: (minutes: number) -> ({ [string]: any }, string),
	stop: () -> ({ [string]: any }, string),
	-- Optional extra suffix for the idle readout ("FORCE Tank + Rocket"), re-read on every repaint.
	idle: (() -> string)?,
}

-- `minutes` is what the box currently says, so a sibling control (the "this server only" cards) uses
-- the SAME typed duration instead of carrying a second, fixed one that quietly disagrees with it.
export type Handle = { repaint: () -> (), minutes: () -> number }

local function secondsLeft(spec: Spec): number
	if Workspace:GetAttribute(spec.whatAttr) == nil then
		return 0
	end
	local ends = Workspace:GetAttribute(spec.endsAttr)
	if type(ends) ~= "number" then
		return 0
	end
	return math.max(0, ends - os.time())
end

-- Typed minutes, clamped to what the server would accept anyway. A blank box is the default rather
-- than a refusal: pressing START without typing is the common case, not a mistake.
local function minutesIn(box: TextBox?, spec: Spec): number
	local typed = tonumber(box and box.Text or "")
	if not typed or typed <= 0 then
		return spec.defaultMinutes
	end
	return math.clamp(math.floor(typed), 1, spec.maxMinutes)
end

function AdminTimedRow.build(row: Frame, ctx: AdminKit.Ctx, spec: Spec): Handle
	local holder = row:FindFirstChild("TextBox")
	local box = holder and holder:FindFirstChildWhichIsA("TextBox")
	local apply = row:FindFirstChild("Apply") :: GuiObject?
	local heading = AdminKit.title(row)
	local applyLabel = apply and AdminKit.title(apply)

	-- The borrowed row ships the Volts page's icon; it means nothing here and reads as a wrong glyph.
	local icon = heading and heading:FindFirstChild("AbilityIcon")
	if icon and icon:IsA("GuiObject") then
		icon.Visible = false
	end
	AdminKit.capText(heading, 18)
	AdminKit.capText(applyLabel, 18)

	if box then
		box.Text = ""
		box.PlaceholderText = string.format("minutes (%d)", spec.defaultMinutes)
	end

	local function paint()
		local left = secondsLeft(spec)
		if heading then
			if left > 0 then
				local desc = if spec.descAttr then Workspace:GetAttribute(spec.descAttr) else nil
				local by = if spec.byAttr then Workspace:GetAttribute(spec.byAttr) else nil
				heading.Text = string.format("%s  %s left%s",
					if type(desc) == "string" and #desc > 0 then desc else spec.name,
					AdminKit.clock(left),
					if type(by) == "string" and #by > 0 then "  by " .. by else "")
			else
				heading.Text = if spec.idle then spec.idle() else spec.name
			end
		end
		if applyLabel then
			applyLabel.Text = if left > 0
				then (spec.stopLabel or "STOP")
				else string.format("START %dm", minutesIn(box, spec))
		end
	end
	paint()

	if apply then
		local btn = AdminKit.clicker(apply)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(function()
			if secondsLeft(spec) > 0 then
				local payload, confirm = spec.stop()
				ctx.send(payload, confirm)
				return
			end
			local payload, confirm = spec.start(minutesIn(box, spec))
			ctx.send(payload, confirm)
		end))
	else
		warn(`[AdminTimedRow] {spec.name} row has no Apply; it can't be armed from here`)
	end

	if box then
		ctx.bind(box:GetPropertyChangedSignal("Text"):Connect(paint))
	end
	ctx.bind(Workspace:GetAttributeChangedSignal(spec.whatAttr):Connect(paint))
	ctx.bind(Workspace:GetAttributeChangedSignal(spec.endsAttr):Connect(paint))
	-- Ticks only while the row is on screen: this is a countdown, and the panel is one of several
	-- pages. Heartbeat rather than a task loop so it stops dead with the panel's own connections.
	local since = 0
	ctx.bind(RunService.Heartbeat:Connect(function(dt)
		since += dt
		if since >= 0.5 and row.Visible then
			since = 0
			paint()
		end
	end))

	return {
		repaint = paint,
		minutes = function()
			return minutesIn(box, spec)
		end,
	}
end

return AdminTimedRow
