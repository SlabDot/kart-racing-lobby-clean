--!nonstrict
-- nonstrict: Studio plugin; `plugin` + plugin APIs aren't in Luau's strict defs.
--@title: AbilityAssetManager.plugin
--[[@description:
	Studio plugin to author, audit AND preview ability VFX / Sounds / Models without
	hunting the Explorer. This file is the Studio surface only — toolbar + dock panel
	— wiring the sibling modules:

	  AssetPaths          — asset location/resolve helpers
	  AssetManager.core   — scan (parse each ability's Source) -> have/need report
	  AssetManager.scaffold — create editable stubs for missing assets
	  UiKit               — shared dark-theme UI factory
	  Preview             — play a Sound / spawn VFX / insert a Model on a managed
	                        workspace._AssetPreview stage (Clear Preview wipes it)
	  MockKart            — a mock kart rig to preview assets in context, and an
	                        experimental "run the ability's OnActivated" button

	Panel rows are colour-coded (green present · orange empty-Sound · red missing):
	click a present row to SELECT it (and play it, if a Sound); click a missing row
	to CREATE an editable stub there. Each ability header has "preview on kart" and
	"run (experimental)" actions. Stub creation is undoable; previews are scratch in
	the _AssetPreview stage and cleared with one button.
]]

local Selection = game:GetService("Selection")
local ChangeHistoryService = game:GetService("ChangeHistoryService")
local ServerStorage = game:GetService("ServerStorage")

local PLUGIN_NAME = "Ability Assets"
local LOG_PREFIX = "[AssetManager]"

local function sibling(name: string): ModuleScript
	local m = script:FindFirstChild(name)
	if not m or not m:IsA("ModuleScript") then
		error(string.format(
			"[AssetManager] missing child ModuleScript %q -- keep every AbilityAssetManager module as a child of the plugin script.",
			name))
	end
	return m
end

local Core = require(sibling("AssetManager.core"))
local Scaffold = require(sibling("AssetManager.scaffold"))
local UiKit = require(sibling("UiKit"))
local Preview = require(sibling("Preview"))
local MockKart = require(sibling("MockKart"))
local DumpTree = require(sibling("DumpTree"))

local theme = UiKit.theme

local function line(msg: string)
	print(string.format("%s %s", LOG_PREFIX, msg))
end

-- Undoable wrapper around an instance-creating action.
local function recorded(name: string, displayName: string, fn: () -> ())
	local recording = ChangeHistoryService:TryBeginRecording(name, displayName)
	if not recording then
		line("could not begin a ChangeHistory recording (another in progress?)")
		return
	end
	local ok, err = pcall(fn)
	ChangeHistoryService:FinishRecording(
		recording,
		if ok then Enum.FinishRecordingOperation.Commit else Enum.FinishRecordingOperation.Cancel)
	if not ok then
		warn(string.format("%s action failed: %s", LOG_PREFIX, tostring(err)))
	end
end

-- ── actions ──────────────────────────────────────────────────────────────────

local function scaffoldAll(): number
	local report = Core.scan()
	local missing = Core.missingByAbility(report)
	local total = 0
	recorded("AssetManager.ScaffoldAll", "Scaffold all missing ability assets", function()
		local created: { Instance } = {}
		for id, paths in missing do
			for _, inst in Scaffold.paths(id, paths) do
				table.insert(created, inst)
				total += 1
			end
		end
		if #created > 0 then Selection:Set(created) end
	end)
	line(string.format("scaffolded %d missing asset stub(s).", total))
	return total
end

-- Roblox caps Script.Source at 200_000 chars; leave headroom for the comment wrapper.
local MAX_SOURCE = 190000

-- Split `text` into newline-aligned pieces, each <= MAX_SOURCE chars. A single line
-- longer than the cap is hard-split (rare; only pathological one-line dumps).
local function chunkText(text: string): { string }
	local pieces: { string } = {}
	local cur: { string } = {}
	local curLen = 0
	local function flush()
		if curLen > 0 then
			table.insert(pieces, table.concat(cur, "\n"))
			cur = {}; curLen = 0
		end
	end
	for line in (text .. "\n"):gmatch("([^\n]*)\n") do
		while #line > MAX_SOURCE do
			flush()
			table.insert(pieces, line:sub(1, MAX_SOURCE))
			line = line:sub(MAX_SOURCE + 1)
		end
		if curLen + #line + 1 > MAX_SOURCE then flush() end
		table.insert(cur, line)
		curLen += #line + 1
	end
	flush()
	if #pieces == 0 then pieces = { "" } end
	return pieces
end

-- Drop `text` into ServerStorage Script(s) inside a block comment, select + open the
-- first. Large dumps that blow past Script.Source's 200k cap are split across
-- `<name>`, `<name>_2`, `<name>_3`, … (stale prior parts are cleared first). With
-- Rojo/Argon two-way sync these Scripts land on disk, round-tripping back to chat.
local function writeScript(name: string, header: string, text: string): Script
	-- Clear any prior parts so an old, larger dump doesn't leave orphan chunks behind.
	for _, c in ServerStorage:GetChildren() do
		if c:IsA("Script") and (c.Name == name or c.Name:match("^" .. name .. "_%d+$")) then
			c:Destroy()
		end
	end

	local pieces = chunkText((text:gsub("%]%]", "] ]"))) -- guard the block comment
	local n = #pieces
	local created: { Instance } = {}
	local first: Script = nil :: any
	for i, piece in pieces do
		local s = Instance.new("Script")
		s.Name = if i == 1 then name else string.format("%s_%d", name, i)
		local part = if n > 1 then string.format("  [part %d/%d]", i, n) else ""
		s.Source = "--[[ " .. header .. part .. "\n\n" .. piece .. "\n]]\n"
		s.Parent = ServerStorage
		table.insert(created, s)
		if i == 1 then first = s end
	end
	Selection:Set(created)
	pcall(function() plugin:OpenScript(first) end)
	return first
end

local function writeReport()
	local report = Core.scan()
	writeScript("_AbilityAssetReport", "Ability Asset Report — copy this block and paste it back to chat.", Core.formatReport(report))
	line("wrote report to ServerStorage._AbilityAssetReport (opened for copy).")
end

-- Dump whatever is selected in the Explorer (a workspace VFX rig, a Model, a folder)
-- to a text tree in ServerStorage._SelectionDump, so it can be handed to chat for
-- import. Records nothing in the scene; just reads the selection.
local function dumpSelection()
	local sel = Selection:Get()
	if #sel == 0 then
		line("select a folder / VFX / model in the Explorer first, then press Dump Selection.")
		return
	end
	writeScript("_SelectionDump", "Instance Dump — copy this block and paste it back to chat.", DumpTree.dump(sel))
	line(string.format("dumped %d selected instance(s) to ServerStorage._SelectionDump (opened for copy).", #sel))
end

-- Preview whatever the user has selected: Sound -> play, Model -> insert, BasePart/
-- Attachment -> spawn the VFX. Goes to the managed stage; "Clear Preview" wipes it.
local function previewSelected()
	local inst = Selection:Get()[1]
	if not inst then line("select an asset in the Explorer first."); return end
	if inst:IsA("Sound") then
		Preview.sound(inst)
		line(string.format("playing Sound \"%s\".", inst.Name))
	elseif inst:IsA("Model") then
		Preview.model(inst)
		line(string.format("previewed Model \"%s\" on the stage.", inst.Name))
	elseif inst:IsA("BasePart") or inst:IsA("Attachment") then
		Preview.vfx(inst)
		line(string.format("previewed VFX \"%s\" on the stage.", inst.Name))
	else
		line(string.format("can't preview a %s.", inst.ClassName))
	end
end

local function ensureMockKart(): Model
	return MockKart.get() or MockKart.spawn()
end

local function previewAbility(id: string)
	local kart = ensureMockKart()
	MockKart.layAbilityAssets(kart, id)
	line(string.format("laid \"%s\" authored assets on the mock kart (Clear Preview to reset).", id))
end

local function invokeAbility(id: string)
	local kart = ensureMockKart()
	local ok, err = MockKart.invoke(kart, id)
	if ok then
		line(string.format("ran %s.OnActivated on the mock kart (experimental).", id))
	else
		line(string.format("could not run %s: %s", id, tostring(err or "unknown")))
	end
end

-- ── dock panel ───────────────────────────────────────────────────────────────

local widgetInfo = DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Float, false, false, 380, 580, 320, 420)
local widget = plugin:CreateDockWidgetPluginGui("AbilityAssetManager", widgetInfo)
widget.Title = PLUGIN_NAME
widget.Name = "AbilityAssetManager"

local root = Instance.new("Frame")
root.Size = UDim2.fromScale(1, 1)
root.BackgroundColor3 = theme.bg
root.BorderSizePixel = 0
root.Parent = widget

local BAR_H = 30

-- Three button bars stacked at the top; the list fills the rest.
local bar1 = UiKit.hbar(root, BAR_H)
bar1.Position = UDim2.new(0, 0, 0, 0)
local bar2 = UiKit.hbar(root, BAR_H)
bar2.Position = UDim2.new(0, 0, 0, BAR_H)
local bar3 = UiKit.hbar(root, BAR_H)
bar3.Position = UDim2.new(0, 0, 0, BAR_H * 2)

local listHolder = Instance.new("Frame")
listHolder.Position = UDim2.new(0, 0, 0, BAR_H * 3)
listHolder.Size = UDim2.new(1, 0, 1, -BAR_H * 3)
listHolder.BackgroundTransparency = 1
listHolder.BorderSizePixel = 0
listHolder.Parent = root
local list = UiKit.scroll(listHolder)

local STATUS_COLOR = { OK = theme.ok, EMPTY = theme.warn, MISSING = theme.miss }
local STATUS_TAG = { OK = "●", EMPTY = "◐", MISSING = "○" }

local render -- fwd decl

function render()
	UiKit.clear(list)
	local report = Core.scan()
	local order = 0
	local function nextOrder(): number order += 1; return order end

	UiKit.label(list, {
		text = string.format(" %d abilities · ok %d · missing %d · empty %d",
			report.summary.abilities, report.summary.ok, report.summary.missing, report.summary.empty),
		bold = true, order = nextOrder(),
	})

	for _, ab in report.abilities do
		local title = (if ab.hasFolder then " " else " ⚠ ") .. ab.id .. (if ab.hasFolder then "" else "  (no folder)")
		UiKit.label(list, {
			text = title, bold = true, order = nextOrder(),
			color = if ab.hasFolder then theme.text else theme.miss,
		})

		local id = ab.id
		UiKit.row(list, { text = "   ▶ preview assets on mock kart", color = theme.accent, order = nextOrder(),
			onClick = function() previewAbility(id) end })
		UiKit.row(list, { text = "   ⚡ run ability (experimental)", color = theme.muted, order = nextOrder(),
			onClick = function() invokeAbility(id) end })

		if #ab.items == 0 then
			UiKit.row(list, { text = "   (no resolved asset references)", color = theme.muted, order = nextOrder() })
		end

		for _, item in ab.items do
			local color = STATUS_COLOR[item.status] or theme.text
			local tag = STATUS_TAG[item.status] or "?"
			local detail = if item.detail ~= "" then "  — " .. item.detail else ""
			local src = if item.source == "manifest" then "  ~manifest" else ""
			local path, status = item.path, item.status
			UiKit.row(list, {
				text = string.format("%s %s%s%s", tag, path, detail, src),
				color = color, order = nextOrder(),
				onClick = function()
					if status == "MISSING" then
						recorded("AssetManager.ScaffoldOne", "Create asset stub", function()
							local created = Scaffold.paths(id, { path })
							if #created > 0 then Selection:Set(created) end
						end)
						render()
					else
						local inst = Core.resolve(id, path)
						if inst then
							Selection:Set({ inst })
							if inst:IsA("Sound") then Preview.sound(inst) end
						end
					end
				end,
			})
		end

		for _, extra in ab.extras do
			local ePath = extra
			UiKit.row(list, { text = "· " .. ePath .. "  (extra)", color = theme.muted, order = nextOrder(),
				onClick = function()
					local inst = Core.resolve(id, ePath)
					if inst then Selection:Set({ inst }) end
				end })
		end
	end
end

-- Bar buttons.
UiKit.button(bar1, { text = "Rescan", order = 1, onClick = function() render() end })
UiKit.button(bar1, { text = "Scaffold All", order = 2, onClick = function() scaffoldAll(); render() end })
UiKit.button(bar1, { text = "Report", order = 3, onClick = writeReport })
UiKit.button(bar2, { text = "Spawn Kart", order = 1, onClick = function()
	local k = MockKart.spawn(); Selection:Set({ k }); line("spawned mock kart on the preview stage.")
end })
UiKit.button(bar2, { text = "Preview Sel", order = 2, onClick = previewSelected })
UiKit.button(bar2, { text = "Clear Preview", order = 3, color = theme.miss, onClick = function()
	Preview.clear(); line("cleared the preview stage.")
end })
UiKit.button(bar3, { text = "Dump Selection", order = 1, width = 150, onClick = dumpSelection })
UiKit.button(bar3, { text = "Fill Sounds", order = 2, width = 120, onClick = function()
	recorded("AssetManager.FillSounds", "Fill Sound ids from the manifest", function()
		local touched = Scaffold.fillFromManifest()
		if #touched > 0 then Selection:Set(touched) end
		line(string.format("filled %d sound(s) from the manifest.", #touched))
	end)
	render()
end })

widget:GetPropertyChangedSignal("Enabled"):Connect(function()
	if widget.Enabled then render() end
end)
if widget.Enabled then render() end

-- ── toolbar ──────────────────────────────────────────────────────────────────

local toolbar = plugin:CreateToolbar(PLUGIN_NAME)

local panelButton = toolbar:CreateButton(
	"Asset Panel",
	"Toggle the Ability Assets panel: per-ability VFX/Sound/Model status, click to create / select / preview.",
	"rbxasset://textures/ui/GuiImagePlaceholder.png")
panelButton.ClickableWhenViewportHidden = true
panelButton.Click:Connect(function()
	widget.Enabled = not widget.Enabled
	panelButton:SetActive(widget.Enabled)
end)

local reportButton = toolbar:CreateButton(
	"Scan → Report",
	"Write a copy-paste have/need report to ServerStorage._AbilityAssetReport and open it.",
	"rbxasset://textures/ui/GuiImagePlaceholder.png")
reportButton.ClickableWhenViewportHidden = true
reportButton.Click:Connect(function()
	local ok, err = pcall(writeReport)
	if not ok then warn(string.format("%s %s", LOG_PREFIX, tostring(err))) end
	reportButton:SetActive(false)
end)

local scaffoldButton = toolbar:CreateButton(
	"Scaffold All",
	"Create editable stubs (blank Sound / Part+emitter / Model) for EVERY missing or empty asset. Undoable.",
	"rbxasset://textures/ui/GuiImagePlaceholder.png")
scaffoldButton.ClickableWhenViewportHidden = true
scaffoldButton.Click:Connect(function()
	local ok, err = pcall(function()
		scaffoldAll()
		if widget.Enabled then render() end
	end)
	if not ok then warn(string.format("%s %s", LOG_PREFIX, tostring(err))) end
	scaffoldButton:SetActive(false)
end)

local dumpButton = toolbar:CreateButton(
	"Dump Selection",
	"Dump the SELECTED instances (a workspace VFX rig / Model / folder) to a text tree in ServerStorage._SelectionDump, so you can paste it to chat for import.",
	"rbxasset://textures/ui/GuiImagePlaceholder.png")
dumpButton.ClickableWhenViewportHidden = true
dumpButton.Click:Connect(function()
	local ok, err = pcall(dumpSelection)
	if not ok then warn(string.format("%s %s", LOG_PREFIX, tostring(err))) end
	dumpButton:SetActive(false)
end)

local fillSoundsButton = toolbar:CreateButton(
	"Fill Sounds",
	"Create / fill every Sound from SoundManifest: ability sounds under AbilityAssets/<id>/Sounds and the loose kart/race library under Shared/SoundLibrary. Idempotent + undoable.",
	"rbxasset://textures/ui/GuiImagePlaceholder.png")
fillSoundsButton.ClickableWhenViewportHidden = true
fillSoundsButton.Click:Connect(function()
	local ok, err = pcall(function()
		recorded("AssetManager.FillSounds", "Fill Sound ids from the manifest", function()
			local touched = Scaffold.fillFromManifest()
			if #touched > 0 then Selection:Set(touched) end
			line(string.format("filled %d sound(s) from the manifest.", #touched))
		end)
		if widget.Enabled then render() end
	end)
	if not ok then warn(string.format("%s %s", LOG_PREFIX, tostring(err))) end
	fillSoundsButton:SetActive(false)
end)

local clearButton = toolbar:CreateButton(
	"Clear Preview",
	"Destroy the workspace._AssetPreview stage (mock kart + previewed assets).",
	"rbxasset://textures/ui/GuiImagePlaceholder.png")
clearButton.ClickableWhenViewportHidden = true
clearButton.Click:Connect(function()
	Preview.clear()
	line("cleared the preview stage.")
	clearButton:SetActive(false)
end)

panelButton:SetActive(widget.Enabled)
line("loaded. Panel = audit/create/preview assets; Scan → Report = paste state back to chat.")
