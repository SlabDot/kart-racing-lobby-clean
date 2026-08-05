--@title: RequestPrompt
--[[@description:
	The one Accept/Decline popup (authored StarterGui.Notice.PartyInvitation), shared by every
	player-to-player request: party invites, 1v1 challenges, and whatever asks next. One frame means
	one owner — two controllers binding their own handlers to the same buttons would answer each
	other's prompts.

	Nothing here is party-shaped: a caller passes the line to show, how long to wait, and what the two
	buttons should say. It lives in the Notice ScreenGui because that is the layer for things the
	player has to be able to answer — several exclusive contexts whitelist Notice for exactly that.

	A newer request replaces whatever is showing; the old one is dropped and answered `false`, so its
	sender hears back rather than waiting out its own server-side TTL.
]]

local Players = game:GetService("Players")

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UI = require(SharedUI:WaitForChild("UI"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local ShadowText = require(SharedUI:WaitForChild("ShadowText"))

local RequestPrompt = {}

export type Request = {
	text: string,
	ttl: number,
	-- `pressed` separates a real Decline from a TTL that ran out or a newer request taking the frame.
	-- Both answer false, and a caller that treats them alike (a poll) would count silence as a vote.
	respond: (accept: boolean, pressed: boolean) -> (),
	accept: string?, -- button labels; the authored defaults are "Accept" / "Decline"
	decline: string?,
}

local DEFAULT_ACCEPT, DEFAULT_DECLINE = "Accept", "Decline"

local frame: Frame?
local message: TextLabel?
local labels: { [boolean]: Instance? } = {}
local bound = false
local live: ((accept: boolean) -> ())? = nil

-- The two sides, by what pressing them means. Keyed on the answer rather than the name so the bind
-- below is one loop and neither side can be wired to the wrong verb.
local BUTTONS = {
	[true] = { holder = "AcceptButtonHolder", button = "AcceptButton" },
	[false] = { holder = "DeclineButtonHolder", button = "DeclineButton" },
}

local function answer(accept: boolean)
	local respond = live
	RequestPrompt.hide()
	if respond then
		respond(accept, true)
	end
end

local function resolve(): Frame?
	if frame and frame.Parent then
		return frame
	end
	Players.LocalPlayer:WaitForChild("PlayerGui")
	local found = UI.wait("PartyInvitation", 10)
	if not (found and found:IsA("Frame")) then
		return nil
	end
	frame = found
	found.Visible = false
	message = found:FindFirstChild("MainTxt", true) :: TextLabel?

	if bound then
		return frame
	end
	bound = true
	local holders = found:FindFirstChild("ButtonsHolder")
	for accept, names in BUTTONS do
		local holder = holders and holders:FindFirstChild(names.holder)
		local button = holder and holder:FindFirstChild(names.button)
		if button and button:IsA("GuiButton") then
			-- The label is a shadow twin INSIDE the button, so it is the button that carries the press;
			-- Glow is the authored sheen each side already ships.
			local glow = holder and holder:FindFirstChild("Glow")
			labels[accept] = button:FindFirstChild("MainTxt[Shadow]")
			UIAnim.bindButton(button, {
				target = holder :: GuiObject,
				lights = if glow and glow:IsA("GuiObject") then { glow } else nil,
			})
			button.Activated:Connect(function()
				answer(accept)
			end)
		else
			warn(`[RequestPrompt] {names.holder}.{names.button} missing; that answer can't be given`)
		end
	end
	return frame
end

function RequestPrompt.hide()
	live = nil
	if frame and frame.Visible then
		UIAnim.popOut(frame)
	end
end

-- `respond` fires exactly once: on a button, on the TTL running out, or on being replaced by a newer
-- request. Always answering means a sender can tell the server the request went unanswered instead of
-- leaving it hanging.
function RequestPrompt.show(request: Request)
	local f = resolve()
	if not f then
		warn("[RequestPrompt] Notice.PartyInvitation missing; player requests can't be answered")
		request.respond(false, false)
		return
	end

	-- Replaced, not stacked: one frame can only show one question, and the sender of the old one is
	-- owed an answer rather than silence.
	local previous = live
	live = nil
	if previous then
		previous(false, false)
	end

	live = request.respond
	if message then
		message.Text = request.text
	end
	ShadowText.set(labels[true], request.accept or DEFAULT_ACCEPT)
	ShadowText.set(labels[false], request.decline or DEFAULT_DECLINE)

	UIAnim.popIn(f)
	UiSound.play(UiSound.OPEN, 0.55)

	local mine = request.respond
	task.delay(request.ttl, function()
		if live == mine then
			RequestPrompt.hide()
			mine(false, false)
		end
	end)
end

return RequestPrompt
