--!strict
--@title: DisplayName
--[[@description: Hands a player name to the art that shows it, WHOLE. Roblox allows 20 characters and
	this used to cut at 10, which turned every longer name into half a word on the leaderboard, the
	plates, the profile card and the win screen alike.

	Nothing has to be cut: most name labels are authored TextScaled, so a long name resolves a smaller
	font by itself. `fit` is what makes that true of a label rather than assumed — it arms the few that
	were authored at a fixed size.

	Also owns `forKart` — the ONE place that answers "whose kart is this". An AI racer has no Player
	behind its (negative) owner id and wears a rolled name instead; every surface that shows a racer
	must go through here, or bots show up as "Racer" on it. See docs/bots.md. ]]

local Players = game:GetService("Players")

local DisplayName = {}

function DisplayName.text(name: string?): string
	return name or ""
end

function DisplayName.user(username: string?): string
	return "@" .. (username or "")
end

local function arm(inst: Instance)
	if not (inst:IsA("TextLabel") or inst:IsA("TextButton")) then
		return
	end
	local label = inst :: any
	-- Already shrinking, or already growing (an auto-sizing label holds whatever it is given, and forcing
	-- it scaled fights the parent that hugs it). Note TextWrapped is never touched here: clearing it
	-- clears TextScaled with it, which turns the shrinking OFF on exactly the labels that had it.
	if label.TextScaled or label.AutomaticSize ~= Enum.AutomaticSize.None then
		return
	end
	local cap = label:FindFirstChildOfClass("UITextSizeConstraint")
	if not cap then
		cap = Instance.new("UITextSizeConstraint")
		cap.Parent = label
	end
	cap.MaxTextSize = math.max(label.TextSize, 1) -- scaling may only shrink; the art picked the size
	label.TextScaled = true
end

-- Idempotent, and takes the OUTER node so a "Foo[Shadow]" twin pair is armed as one.
function DisplayName.fit(node: Instance?)
	if not node then
		return
	end
	arm(node)
	for _, d in node:GetDescendants() do
		arm(d)
	end
end

-- (display, username) for a kart: the owning Player's, else the AI racer's rolled BotLabel / BotUser.
-- Unclipped -- the caller decides which budget applies. Both nil = a kart nobody has claimed yet
-- (OwnerUserId is stamped just after the model parents, so this is a real state for a frame or two).
function DisplayName.forKart(kart: Instance?): (string?, string?)
	if not kart then
		return nil, nil
	end
	local owner = kart:GetAttribute("OwnerUserId")
	if typeof(owner) == "number" then
		local player = Players:GetPlayerByUserId(owner)
		if player then
			return player.DisplayName, player.Name
		end
	end
	local label = kart:GetAttribute("BotLabel")
	local user = kart:GetAttribute("BotUser")
	return (if typeof(label) == "string" and #label > 0 then label else nil),
		(if typeof(user) == "string" and #user > 0 then user else nil)
end

-- The userId an AVATAR IMAGE for this kart is drawn from — the owner's, or for an AI racer wearing a
-- real account, that account's. 0 = nothing to draw (a generated name): callers must blank the image
-- rather than ask the thumbnail service for a negative id, which renders as a broken tile.
function DisplayName.avatarIdFor(kart: Instance?): number
	if not kart then
		return 0
	end
	local owner = kart:GetAttribute("OwnerUserId")
	if typeof(owner) == "number" and owner > 0 then
		return owner
	end
	local botId = kart:GetAttribute("BotUserId")
	return if typeof(botId) == "number" and botId > 0 then botId else 0
end

return DisplayName
