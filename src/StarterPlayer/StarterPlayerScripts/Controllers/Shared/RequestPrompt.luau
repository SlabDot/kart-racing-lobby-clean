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
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UI = require(SharedUI:WaitForChild("UI"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local Transitions = require(SharedUI:WaitForChild("Transitions"))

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

-- The card is anchored at the TOP of the screen, so it arrives from off the top edge and leaves the
-- same way -- a question sliding in over the game, not a box inflating in the middle of it.
--
-- NO ZOOM, deliberately. The authored Title is TextScaled AND TextWrapped, and a UIScale re-solves
-- both every frame: the sender's name flips between one and two lines while the card grows, which is
-- the jitter the old popIn showed on every invite. Position and transparency change nothing about the
-- box the text is being fitted to.
local TRAVEL = Vector2.new(0, -110)
local GLIDE = { 0.85, 4.2 } -- barely overshoots: an invite is a question, not a reward
local FADE_IN = 0.22

local frame: Frame?
local message: TextLabel?
local labels: { [boolean]: Instance? } = {}
local bound = false
local live: ((accept: boolean) -> ())? = nil

-- The two sides, by what pressing them means. Keyed on the answer rather than the name so the bind
-- below is one loop and neither side can be wired to the wrong verb.
local BUTTONS = { [true] = "Accept", [false] = "Decline" }

local function setLabel(label: Instance?, text: string)
	if label and label:IsA("TextLabel") then
		label.Text = text
	end
end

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
	message = found:FindFirstChild("Title") :: TextLabel?

	if bound then
		return frame
	end
	bound = true
	local buttons = found:FindFirstChild("Buttons")
	for accept, name in BUTTONS do
		local button = buttons and buttons:FindFirstChild(name)
		if button and button:IsA("GuiButton") then
			labels[accept] = button:FindFirstChild("Title")
			UIAnim.bindButton(button)
			button.Activated:Connect(function()
				answer(accept)
			end)
		else
			warn(`[RequestPrompt] Buttons.{name} missing; that answer can't be given`)
		end
	end
	return frame
end

function RequestPrompt.hide()
	live = nil
	if frame and frame.Visible then
		UIAnim.slideOut(frame, TRAVEL)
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
	setLabel(labels[true], request.accept or DEFAULT_ACCEPT)
	setLabel(labels[false], request.decline or DEFAULT_DECLINE)

	f.Visible = true
	UIAnim.slideIn(f, TRAVEL, { preset = GLIDE, fadeTime = FADE_IN })
	UiSound.play(UiSound.OPEN, 0.55)

	local mine = request.respond
	task.delay(request.ttl, function()
		if live == mine then
			RequestPrompt.hide()
			mine(false, false)
		end
	end)
end

-- A request the player is no longer in a position to take. Answered, not just hidden: the sender is
-- owed the same "no" a Decline gives them, now rather than at the end of a TTL it would otherwise
-- spend sitting in someone else's party queue.
function RequestPrompt.cancel()
	local respond = live
	RequestPrompt.hide()
	if respond then
		respond(false, false)
	end
end

-- /testinvite, from AdminCommands. Goes through the real show(), so what is on screen is the prompt
-- itself and not a mock of it -- the only fake part is that answering it reports to nobody. The lines
-- are copies of the two callers' (PartyController, DuelController): they are what the preview exists
-- to show, so they live where the preview is rather than being plumbed across two remotes.
local PREVIEWS = {
	party = { line = "%s invited you to their party", accept = "Join", ttl = 20 },
	duel = { line = "%s challenged you to a 1v1 race!", accept = "Accept", ttl = 40 },
}

Network.onClient("RequestPromptPreview", function(payload)
	local body = if type(payload) == "table" then payload else {}
	local preview = PREVIEWS[body.kind] or PREVIEWS.duel
	RequestPrompt.show({
		text = string.format(preview.line, if type(body.from) == "string" then body.from else "A player"),
		ttl = preview.ttl,
		accept = preview.accept,
		respond = function(accept: boolean, pressed: boolean)
			print(`[RequestPrompt] preview answered accept={accept} pressed={pressed}`)
		end,
	})
end)

-- The prompt lives in the Notice screen, which every exclusive context is told to leave standing (an
-- answer must reach the player whatever is up) -- so nothing else in the UI would ever take it down,
-- and a challenge left unanswered as a race started rode into it and sat there for its whole TTL.
Transitions.register("RequestPrompt", {
	zones = { Transitions.Zone.Lobby, Transitions.Zone.Queue, Transitions.Zone.Garage, Transitions.Zone.Training },
	exit = RequestPrompt.cancel,
	audit = function()
		return if live then "a request is still on screen" else nil
	end,
})

return RequestPrompt
