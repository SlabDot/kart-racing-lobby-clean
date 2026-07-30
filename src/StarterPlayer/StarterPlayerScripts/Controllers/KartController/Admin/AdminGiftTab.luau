--!strict
--@title: AdminGiftTab
--[[@description:
	The admin panel's Gift page: hand the selected target Volts, inventory items or any catalogue
	entry. Every button sends { action = "gift", kind, id, qty } on the panel's one remote; the server
	(AdminGifts) owns what a kind means and whether it lands.

	Visuals are authored at StarterGui.DebugUI.AdminPanel.Window.Body.RightCol.Content.Gift; this only
	clones GiftBtnTemplate / KindPillTemplate into the authored grids.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local CatalogKinds = Import("Config/CatalogKinds")
local ItemConfig = Import("Config/ItemConfig")

local AdminGiftTab = {}

export type Ctx = {
	page: Frame,
	send: ({ [string]: any }) -> (),
	setStatus: (msg: string, good: boolean?) -> (),
	targetLabel: () -> string,
	track: (Instance) -> (),
	bind: (RBXScriptConnection) -> (),
	motion: (GuiButton) -> (),
	palette: { card: Color3, cardSel: Color3, stroke: Color3, subtle: Color3, accent: Color3, good: Color3, warn: Color3 },
}

local VOLTS_PRESETS = { 100, 1000, 10000, 100000, 1000000 }

-- Items are a kind of their own (never "owned", always quantified), so they sit outside the
-- catalogue's list rather than in it.
local KINDS = {
	{ id = "Karts", label = "🏎️ Karts" },
	{ id = "Abilities", label = "✨ Abilities" },
	{ id = "Paints", label = "🎨 Paints" },
	{ id = "ModelSkins", label = "🚙 Kart Skins" },
	{ id = "AbilitySkins", label = "🌟 Ab. Skins" },
	{ id = "Items", label = "📦 Items" },
}

local function shortVolts(n: number): string
	if n >= 1000000 then return string.format("%dM", n // 1000000) end
	if n >= 1000 then return string.format("%dk", n // 1000) end
	return tostring(n)
end

local function idsOf(kind: string): { { id: string, label: string } }
	local out: { { id: string, label: string } } = {}
	if kind == "Items" then
		for id, item in ItemConfig.Items do
			table.insert(out, { id = id, label = string.format("  %s  %s", item.icon, item.name) })
		end
	else
		local spec = CatalogKinds.Kinds[kind]
		if spec then
			for _, id in spec.ids() do
				local name = CatalogKinds.describe(kind, id)
				table.insert(out, { id = id, label = string.format("  %s", name) })
			end
		end
	end
	table.sort(out, function(a, b)
		return a.label < b.label
	end)
	return out
end

function AdminGiftTab.build(ctx: Ctx)
	local page = ctx.page
	local scroll = page:FindFirstChild("Scroll") :: ScrollingFrame?
	if not scroll then return end

	local cardTemplate = scroll:FindFirstChild("GiftCardTemplate") :: TextButton?
	local btnTemplate = scroll:FindFirstChild("GiftBtnTemplate") :: TextButton?
	local pillTemplate = scroll:FindFirstChild("KindPillTemplate") :: TextButton?
	local voltsGrid = scroll:FindFirstChild("VoltsGrid") :: Frame?
	local voltsBox = scroll:FindFirstChild("VoltsRow") and scroll.VoltsRow:FindFirstChild("VoltsBox") :: TextBox?
	local giveBtn = scroll:FindFirstChild("VoltsRow") and scroll.VoltsRow:FindFirstChild("GiveVoltsBtn") :: TextButton?
	local takeBtn = scroll:FindFirstChild("VoltsRow") and scroll.VoltsRow:FindFirstChild("TakeVoltsBtn") :: TextButton?
	local kindBar = scroll:FindFirstChild("KindBar") :: Frame?
	local searchBox = scroll:FindFirstChild("FilterRow") and scroll.FilterRow:FindFirstChild("SearchBox") :: TextBox?
	local qtyBox = scroll:FindFirstChild("FilterRow") and scroll.FilterRow:FindFirstChild("QtyBox") :: TextBox?
	local catalogGrid = scroll:FindFirstChild("CatalogGrid") :: Frame?
	local bulkGrid = scroll:FindFirstChild("BulkGrid") :: Frame?
	if not (cardTemplate and btnTemplate and pillTemplate and voltsGrid and kindBar and catalogGrid) then
		warn("[AdminGiftTab] Gift page missing expected structure; tab disabled")
		return
	end

	local pal = ctx.palette
	local currentKind = KINDS[1].id

	local function giftVolts(amount: number)
		ctx.send({ action = "gift", kind = "Volts", qty = amount })
		ctx.setStatus(string.format("⚡ %+d Volts → %s", amount, ctx.targetLabel()), true)
	end

	local function card(parent: Instance, icon: string, label: string, color: Color3, onClick: () -> ())
		local c = cardTemplate:Clone()
		c.Name = "Gift_" .. label
		c.Visible = true
		c.Parent = parent
		ctx.track(c)
		local bar = c:FindFirstChild("Bar") :: Frame?
		if bar then bar.BackgroundColor3 = color end
		local ic = c:FindFirstChild("Icon") :: TextLabel?
		if ic then ic.Text = icon end
		local tx = c:FindFirstChild("ActionLabel") :: TextLabel?
		if tx then tx.Text = label end
		ctx.motion(c)
		ctx.bind(c.Activated:Connect(onClick))
	end

	for _, amount in VOLTS_PRESETS do
		card(voltsGrid, "⚡", "+" .. shortVolts(amount), pal.accent, function()
			giftVolts(amount)
		end)
	end

	local function customAmount(): number?
		local n = if voltsBox then tonumber(voltsBox.Text) else nil
		if not n or n == 0 then
			ctx.setStatus("Type an amount in the Volts box first", false)
			return nil
		end
		return math.floor(math.abs(n))
	end
	if giveBtn then
		ctx.motion(giveBtn)
		ctx.bind(giveBtn.Activated:Connect(function()
			local n = customAmount()
			if n then giftVolts(n) end
		end))
	end
	if takeBtn then
		ctx.motion(takeBtn)
		ctx.bind(takeBtn.Activated:Connect(function()
			local n = customAmount()
			if n then giftVolts(-n) end
		end))
	end

	-- Catalogue: one pill per kind, the grid below re-renders on pill / filter change.
	local entryClones: { Instance } = {}
	local pills: { [string]: TextButton } = {}

	local function renderGrid()
		for _, inst in entryClones do
			if inst.Parent then inst:Destroy() end
		end
		entryClones = {}
		local needle = string.lower(if searchBox then searchBox.Text else "")
		for _, entry in idsOf(currentKind) do
			if #needle > 0 and not (string.find(string.lower(entry.id), needle, 1, true)
				or string.find(string.lower(entry.label), needle, 1, true)) then
				continue
			end
			local btn = btnTemplate:Clone()
			btn.Name = "Give_" .. entry.id
			btn.Visible = true
			btn.Text = entry.label
			btn.Parent = catalogGrid
			table.insert(entryClones, btn)
			ctx.track(btn)
			ctx.motion(btn)
			local kind, id = currentKind, entry.id
			ctx.bind(btn.Activated:Connect(function()
				local qty = if qtyBox then tonumber(qtyBox.Text) else nil
				ctx.send({ action = "gift", kind = kind, id = id, qty = qty })
				ctx.setStatus(string.format("🎁 %s → %s", id, ctx.targetLabel()), true)
			end))
		end
	end

	local function setKind(kind: string)
		currentKind = kind
		for id, pill in pills do
			local on = id == kind
			pill.BackgroundColor3 = if on then pal.accent else pal.card
			pill.TextColor3 = if on then Color3.fromRGB(255, 255, 255) else pal.subtle
		end
		renderGrid()
	end

	for idx, kind in KINDS do
		local pill = pillTemplate:Clone()
		pill.Name = "Kind_" .. kind.id
		pill.Visible = true
		pill.Text = kind.label
		pill.LayoutOrder = idx
		pill.Parent = kindBar
		ctx.track(pill)
		ctx.motion(pill)
		pills[kind.id] = pill
		ctx.bind(pill.Activated:Connect(function()
			setKind(kind.id)
		end))
	end
	if searchBox then
		ctx.bind(searchBox:GetPropertyChangedSignal("Text"):Connect(renderGrid))
	end
	setKind(currentKind)

	if bulkGrid then
		card(bulkGrid, "🎉", "Grant ALL", pal.good, function()
			ctx.send({ action = "gift", kind = "All" })
			ctx.setStatus(string.format("🎉 whole catalogue → %s", ctx.targetLabel()), true)
		end)
	end
end

return AdminGiftTab
