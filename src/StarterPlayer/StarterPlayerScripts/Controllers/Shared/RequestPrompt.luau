--@title: RequestPrompt
--[[@description:
	The one authored Accept/Decline popup (LobbyHUD.InvitePrompt), shared by every player-to-player
	request: party invites and 1v1 challenges. One frame means one owner — two controllers binding
	their own handlers to the same buttons would answer each other's prompts.

	A newer request replaces whatever is showing; the old one is simply dropped, since every sender
	holds its own TTL server-side.
]]

local Players = game:GetService("Players")

local Controllers = script:FindFirstAncestor("Controllers")
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))

local RequestPrompt = {}

local frame: Frame?
local label: TextLabel?
local bound = false
local live: ((accept: boolean) -> ())? = nil

local function resolve(): Frame?
	if frame and frame.Parent then
		return frame
	end
	Players.LocalPlayer:WaitForChild("PlayerGui")
	local gui = UI.wait("LobbyHUD", 10)
	local found = gui and gui:FindFirstChild("InvitePrompt", true)
	if not (found and found:IsA("Frame")) then
		return nil
	end
	frame = found
	label = found:FindFirstChild("Label") :: TextLabel?
	found.Visible = false

	if not bound then
		bound = true
		for name, accept in { AcceptButton = true, DeclineButton = false } do
			local button = found:FindFirstChild(name)
			if button and button:IsA("GuiButton") then
				UIAnim.bindButton(button)
				button.Activated:Connect(function()
					local respond = live
					RequestPrompt.hide()
					if respond then
						respond(accept)
					end
				end)
			end
		end
	end
	return frame
end

function RequestPrompt.hide()
	live = nil
	if frame then
		frame.Visible = false
	end
end

-- `respond` fires once, with false on the button OR on timeout, so a sender can tell the server the
-- request went unanswered rather than leaving it hanging until its own TTL.
function RequestPrompt.show(text: string, ttl: number, respond: (accept: boolean) -> ())
	local f = resolve()
	if not f then
		warn("[RequestPrompt] LobbyHUD.InvitePrompt missing; player requests can't be answered")
		return
	end
	live = respond
	if label then
		label.Text = text
	end
	UIAnim.popIn(f)

	local mine = respond
	task.delay(ttl, function()
		if live == mine then
			RequestPrompt.hide()
			mine(false)
		end
	end)
end

return RequestPrompt
