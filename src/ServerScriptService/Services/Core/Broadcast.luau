--!strict
--@title: Broadcast
--[[@description:
	Cross-server pub/sub on MessagingService. The game runs a hub plus match servers, so anything
	meant for "everyone" has to leave this server -- an admin announcement fired with FireAllClients
	reaches only the players who happen to share a server with the admin.

	NOT a delivery guarantee, and deliberately not the same tool as DataService:SendMessage:

	  Broadcast            -> every LIVE server, right now, best effort, nothing persisted.
	                          For announcements, event flags, global timers.
	  DataService:SendMessage -> ONE user's profile, queued until they next play, exactly-once.
	                          For anything you OWE someone.

	Publishing dispatches LOCALLY first and stamps the sender's JobId and a message id, so a handler runs
	on this server immediately whether or not MessagingService loops the message back -- and never twice
	on any server, however many times delivery repeats a packet.
]]

local MessagingService = game:GetService("MessagingService")
local RunService = game:GetService("RunService")

local Broadcast = {}

-- MessagingService caps a payload at 1KB; a topic is capped at 80 characters. Truncating here beats
-- a throw at the call site, since nothing in this file is worth failing a command over.
local MAX_PAYLOAD_BYTES = 900

local handlers: { [string]: { (any) -> () } } = {}
local subscribed: { [string]: boolean } = {}

-- MessagingService is at-LEAST-once: the same packet can arrive twice, and a global chat line
-- delivered twice reads as two separate unboxes. Every publish carries an id and a repeat is dropped.
local SEEN_SECONDS = 120
local seen: { [string]: number } = {}

local function firstSight(id: string): boolean
	if seen[id] then
		return false
	end
	local now = os.clock()
	for key, at in seen do
		if now - at > SEEN_SECONDS then
			seen[key] = nil
		end
	end
	seen[id] = now
	return true
end

local function dispatch(topic: string, payload: any)
	for _, fn in handlers[topic] or {} do
		task.spawn(fn, payload)
	end
end

local function ensureSubscription(topic: string)
	if subscribed[topic] or RunService:IsStudio() then
		-- Studio has no other servers to hear from, and SubscribeAsync throws in some Studio contexts.
		-- The local dispatch in publish() still runs, so a Studio test of the FEATURE still works.
		subscribed[topic] = true
		return
	end
	subscribed[topic] = true
	task.spawn(function()
		local ok, err = pcall(function()
			MessagingService:SubscribeAsync(topic, function(packet: any)
				local payload = packet and packet.Data
				if type(payload) ~= "table" then
					return
				end
				-- Already dispatched locally by publish(). Dropped here rather than relying on
				-- MessagingService's loopback behaviour, which is not something to depend on either way.
				if payload.__from == game.JobId then
					return
				end
				if type(payload.__id) == "string" and not firstSight(payload.__id) then
					return
				end
				dispatch(topic, payload)
			end)
		end)
		if not ok then
			subscribed[topic] = false
			warn(`[Broadcast] SubscribeAsync({topic}) failed; this server will only see its own: {err}`)
		end
	end)
end

-- Listen for `topic` from any server (including this one). Subscribing is lazy and idempotent.
function Broadcast.subscribe(topic: string, fn: (any) -> ())
	local list = handlers[topic]
	if not list then
		list = {}
		handlers[topic] = list
	end
	table.insert(list, fn)
	ensureSubscription(topic)
end

-- Send `payload` to every server. Returns whether it left this one; local handlers have already run
-- either way, so a false here means "the other servers missed it", not "nothing happened".
function Broadcast.publish(topic: string, payload: { [string]: any }): boolean
	local body = table.clone(payload)
	body.__from = game.JobId
	body.__id = game:GetService("HttpService"):GenerateGUID(false)
	firstSight(body.__id)

	ensureSubscription(topic)
	dispatch(topic, body)

	if RunService:IsStudio() then
		return true -- nowhere else to send it; the local dispatch above is the whole delivery
	end

	local encoded = #game:GetService("HttpService"):JSONEncode(body)
	if encoded > MAX_PAYLOAD_BYTES then
		warn(`[Broadcast] {topic} payload is {encoded}B, over the {MAX_PAYLOAD_BYTES}B cap; not sent off-server`)
		return false
	end

	local ok, err = pcall(function()
		MessagingService:PublishAsync(topic, body)
	end)
	if not ok then
		warn(`[Broadcast] PublishAsync({topic}) failed: {err}`)
	end
	return ok
end

return Broadcast
