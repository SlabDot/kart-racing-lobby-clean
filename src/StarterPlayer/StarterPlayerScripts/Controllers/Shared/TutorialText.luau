--!strict
--@title: TutorialText
--[[@description:
	The one authored tutorial sentence line (StarterGui.Shared.TutorialUI.TutorialText). One writer at
	a time: show() replaces whatever is up. No seconds means hold until hide() — the lobby beats use
	that, the race cue passes a duration. ]]

local Import = require(script.Parent:WaitForChild("Import"))
local UI = Import("UI")

local TutorialText = {}

local label: TextLabel? = nil
-- Bumped by every show/hide so an expired timer from a replaced message cannot take down its successor.
local token = 0

local function resolve(): TextLabel?
	if label and label:IsDescendantOf(game) then
		return label
	end
	local found = UI.get("TutorialText")
	label = if found and found:IsA("TextLabel") then found :: TextLabel else nil
	return label
end

function TutorialText.show(text: string?, seconds: number?, opts: { gradient: boolean? }?)
	if type(text) ~= "string" or #text == 0 then
		return
	end
	local line = resolve()
	if not line then
		return
	end
	token += 1
	local my = token
	line.Text = text
	-- The authored gradient (LapsGradient) belongs to the race line; a caller may switch it off for
	-- a plain sentence. Written every show, so one message's choice cannot bleed into the next.
	local gradient = line:FindFirstChildOfClass("UIGradient")
	if gradient then
		gradient.Enabled = if opts and opts.gradient == false then false else true
	end
	line.Visible = true
	if seconds and seconds > 0 then
		task.delay(seconds, function()
			if token == my then
				token += 1
				line.Visible = false
			end
		end)
	end
end

function TutorialText.isShowing(): boolean
	local line = resolve()
	return line ~= nil and line.Visible
end

function TutorialText.hide()
	token += 1
	local line = resolve()
	if line then
		line.Visible = false
	end
end

return TutorialText
