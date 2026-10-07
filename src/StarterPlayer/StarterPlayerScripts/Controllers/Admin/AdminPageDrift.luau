--!strict
--@title: AdminPageDrift
--[[@description:
	Studio-only drift bench: one card per field in DriftTune.FIELDS, clicked to walk its ladder, plus
	a Reset that clears every override back to the kart's own config.

	It writes workspace attributes on THIS client only -- your own kart is the one simulating here, so
	the values you are feeling are the ones on the card. Nothing is sent to the server and nothing
	persists, which is why the section is built only under RunService:IsStudio(): a live server would
	show a panel whose numbers move nobody's handling.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Controllers = script:FindFirstAncestor("Controllers")
local Import = require(Controllers.Shared.Import)
local DriftTune = Import("Scripts/Kart/Config/DriftTune")
-- The Default preset, not the kart you are on: it is the row every kart clones its tuning from, so
-- it is what an unset attribute means for all of them.
local DefaultStats = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs.Default) :: any
local AdminKit = require(script.Parent.AdminKit)

local AdminPageDrift = {}

-- DriftTune.Field, restated: Import hands modules back untyped, so the shape has to be named here
-- for the page to stay strict.
type Field = { key: string, attr: string, label: string, values: { number }, deg: boolean?, bool: boolean? }

-- What a value reads as on a card. Angles are authored in radians and mean nothing that way; the
-- rest are small enough that trailing zeroes are the only thing worth trimming.
local function show(field: Field, value: number): string
	if field.bool then
		return if value >= 0.5 then "on" else "off"
	end
	if field.deg then
		return string.format("%d", math.round(math.deg(value)))
	end
	if value >= 10 or value == math.floor(value) then
		return string.format("%d", math.round(value))
	end
	return (string.format("%.2f", value):gsub("0+$", ""):gsub("%.$", ""))
end

function AdminPageDrift.build(section: Frame, ctx: AdminKit.Ctx)
	local grid = section:FindFirstChildOfClass("UIGridLayout")
	local template = AdminKit.template(section, "Action")
	if not (grid and template) then
		warn("[AdminPageDrift] Drift section missing Action / UIGridLayout; page disabled")
		return
	end
	local fit = AdminKit.rowFitter(section, grid)
	local stats = DefaultStats

	local order = 0
	local function card(name: string, onClick: () -> ()): TextLabel?
		order += 1
		local node = AdminKit.clone(template, section, "Drift_" .. name, order)
		ctx.track(node)
		local label = AdminKit.title(node)
		AdminKit.capText(label)
		local btn = AdminKit.clicker(node)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(onClick))
		return label
	end

	local repaints: { () -> () } = {}

	for _, field in DriftTune.FIELDS :: { Field } do
		local base = if field.bool then 1 else (stats[field.key] :: number)
		local label: TextLabel? = nil
		local function live(): number
			local v = workspace:GetAttribute(field.attr)
			if typeof(v) == "boolean" then
				return if v then 1 else 0
			end
			return if typeof(v) == "number" then v else base
		end
		local function repaint()
			if label then
				label.Text = string.format("%s: %s", field.label, show(field, live()))
			end
		end
		table.insert(repaints, repaint)
		label = card(field.attr, function()
			-- Nearest rung to what is live, then one step on: the config default is rarely ON the
			-- ladder (74deg slip is, 1.85 yaw is; a hand-typed attribute is not), and starting from
			-- "not found, so index 1" threw away the value you were sitting on.
			local current, best, gap = live(), 1, math.huge
			for i, v in field.values do
				local d = math.abs(v - current)
				if d < gap then
					best, gap = i, d
				end
			end
			local nextValue = field.values[(best % #field.values) + 1]
			workspace:SetAttribute(field.attr, if field.bool then nextValue >= 0.5 else nextValue)
			repaint()
			ctx.status(string.format("%s = %s (you only)", field.label, show(field, nextValue)))
		end)
		repaint()
	end

	card("Reset", function()
		for _, field in DriftTune.FIELDS :: { Field } do
			workspace:SetAttribute(field.attr, nil)
		end
		for _, repaint in repaints do
			repaint()
		end
		ctx.status("Drift: back to config", true)
	end)

	fit(order)
end

return AdminPageDrift
