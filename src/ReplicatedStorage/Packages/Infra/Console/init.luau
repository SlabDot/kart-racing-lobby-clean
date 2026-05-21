--!nonstrict
-- Infra/Console: in-game devconsole. F3 (configurable) toggles a bottom-half
-- overlay with a scrolling log + input bar. Captures LogService.MessageOut by
-- default so warns/prints show up. Slash commands dispatch via Console.command.
--
-- Console.start({ toggleKey = Enum.KeyCode.F3, gateUserIds = { 12345678 } })
-- Console.print("hello")
-- Console.command("teleport", function(args) print("to", args[1]) end)
--
-- Visibility:
--   - In Studio, anyone is allowed unless gateUserIds is set and they're not on it.
--   - Live, you MUST set gateUserIds — otherwise nothing renders.

local LogService = game:GetService("LogService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Theme  = require(script.Parent.Parent.UI.Theme)
local UI     = require(script.Parent.Parent.UI.Core)
local Signal = require(script.Parent.Parent.Signal)
local Maid   = require(script.Parent.Parent.Maid)

local Console = {}
Console.MessageLogged = Signal.new()

local state = {
	started   = false,
	maid      = nil,
	visible   = false,
	gateIds   = nil,
	toggleKey = Enum.KeyCode.F3,
	commands  = {},     -- [name] = function(args)
	logLines  = {},     -- ring buffer
	gui       = nil,
	scroll    = nil,
	input     = nil,
	listLayout = nil,
}

local MAX_LINES = 250

local LEVEL_COLOR = {
	[Enum.MessageType.MessageOutput] = "text",
	[Enum.MessageType.MessageInfo]   = "accent",
	[Enum.MessageType.MessageWarning] = "warning",
	[Enum.MessageType.MessageError]  = "danger",
}

local function allowed()
	local lp = Players.LocalPlayer; if not lp then return false end
	if not state.gateIds then
		return RunService:IsStudio()
	end
	for _, id in ipairs(state.gateIds) do
		if id == lp.UserId then return true end
	end
	return false
end

local function appendLine(text: string, level)
	table.insert(state.logLines, { text = text, level = level })
	while #state.logLines > MAX_LINES do table.remove(state.logLines, 1) end
	Console.MessageLogged:Fire(text, level)
	if state.scroll then
		local color = Theme.color(LEVEL_COLOR[level] or "text")
		local line = UI.Text{
			Text = text,
			Size = UDim2.new(1, -8, 0, 16),
			TextColor3 = color,
			Font = Theme.font("mono"),
			TextSize = 13,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextWrapped = false,
			LayoutOrder = #state.logLines,
		}
		line.Parent = state.scroll
		state.scroll.CanvasPosition = Vector2.new(0, state.scroll.AbsoluteCanvasSize.Y)
	end
end

local function buildGui()
	local sg = UI.ScreenGui{
		Name = "_DevConsole",
		IgnoreGuiInset = true,
		DisplayOrder = 9999,
	}
	sg.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")

	local panel = UI.Frame{
		Size = UDim2.new(1, 0, 0.5, 0),
		Position = UDim2.new(0, 0, 0.5, 0),
		BackgroundColor3 = Theme.color("panel"),
		BackgroundTransparency = 0.1,
		Visible = false,
	}
	panel.Parent = sg

	UI.Text{
		Text = "DEV CONSOLE",
		Size = UDim2.new(1, 0, 0, 22),
		BackgroundColor3 = Theme.color("panelAlt"),
		BackgroundTransparency = 0,
		TextColor3 = Theme.color("text"),
		Font = Theme.font("display"),
		TextSize = 14,
		TextXAlignment = Enum.TextXAlignment.Center,
	}.Parent = panel

	local scroll = UI.Scroll{
		Size = UDim2.new(1, 0, 1, -56),
		Position = UDim2.fromOffset(0, 22),
		BackgroundColor3 = Color3.fromRGB(0, 0, 0),
		BackgroundTransparency = 0.4,
		CanvasSize = UDim2.fromScale(0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollBarThickness = 6,
		BorderSizePixel = 0,
	}
	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 1)
	layout.Parent = scroll
	scroll.Parent = panel
	state.scroll = scroll
	state.listLayout = layout

	local input = Instance.new("TextBox")
	input.Size = UDim2.new(1, 0, 0, 32)
	input.Position = UDim2.new(0, 0, 1, -32)
	input.BackgroundColor3 = Theme.color("panelAlt")
	input.BorderSizePixel = 0
	input.PlaceholderText = "> command"
	input.PlaceholderColor3 = Theme.color("muted")
	input.TextColor3 = Theme.color("text")
	input.Font = Enum.Font.RobotoMono
	input.TextSize = 14
	input.TextXAlignment = Enum.TextXAlignment.Left
	input.ClearTextOnFocus = false
	input.Parent = panel
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 8)
	pad.Parent = input
	state.input = input

	state.gui = panel
end

local function dispatch(line: string)
	if line == nil or line == "" then return end
	local parts = {}
	for token in string.gmatch(line, "%S+") do table.insert(parts, token) end
	local name = table.remove(parts, 1)
	local fn = state.commands[name]
	if fn then
		local ok, err = pcall(fn, parts)
		if not ok then appendLine(string.format("[err] %s: %s", name, tostring(err)), Enum.MessageType.MessageError) end
	else
		appendLine(string.format("unknown command: %s", tostring(name)), Enum.MessageType.MessageWarning)
	end
end

local function setVisible(v: boolean)
	if not state.gui then return end
	state.visible = v
	state.gui.Visible = v
	if v then state.input:CaptureFocus() else state.input:ReleaseFocus() end
end

-- ---------- Public API ----------

function Console.start(cfg)
	cfg = cfg or {}
	if state.started then return end
	if RunService:IsServer() then return end    -- client-only UI

	state.started   = true
	state.toggleKey = cfg.toggleKey or Enum.KeyCode.F3
	state.gateIds   = cfg.gateUserIds

	if not allowed() then return end
	state.maid = Maid.new()

	buildGui()

	state.maid.logConn = LogService.MessageOut:Connect(function(message, messageType)
		appendLine(tostring(message), messageType)
	end)

	state.maid.inputConn = UserInputService.InputBegan:Connect(function(input, processed)
		if processed then return end
		if input.KeyCode == state.toggleKey then setVisible(not state.visible) end
	end)

	state.maid.submitConn = state.input.FocusLost:Connect(function(enterPressed)
		if not enterPressed then return end
		local text = state.input.Text
		state.input.Text = ""
		appendLine("> " .. text, Enum.MessageType.MessageInfo)
		dispatch(text)
		if state.visible then state.input:CaptureFocus() end
	end)
end

function Console.print(...)
	local pieces = table.pack(...)
	local out = {}
	for i = 1, pieces.n do table.insert(out, tostring(pieces[i])) end
	appendLine(table.concat(out, " "), Enum.MessageType.MessageOutput)
end

function Console.command(name: string, handler)
	assert(type(name) == "string" and name ~= "", "[Console.command] name required")
	assert(type(handler) == "function", "[Console.command] handler must be a function")
	state.commands[name] = handler
end

function Console.toggle() setVisible(not state.visible) end
function Console.show()   setVisible(true) end
function Console.hide()   setVisible(false) end

function Console.stop()
	if not state.started then return end
	if state.maid then state.maid:Destroy(); state.maid = nil end
	if state.gui and state.gui.Parent then state.gui.Parent:Destroy() end
	state.started = false
	state.visible = false
	state.gui = nil
	state.scroll = nil
	state.input = nil
end

return Console
