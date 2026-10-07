--!nonstrict
--@title: AdminReply
--[[@description:
	The admin console's plumbing, shared by every command module: who typed it, who it aims at, and how
	the answer gets back. `print`/`warn` here are NOT the globals, they mirror each line to the caller's
	screen as well as the console. Keyed by the running coroutine, so one admin's output cannot land on
	another's and a task.delay callback just prints.
]]

local Players = game:GetService("Players")

local Import = require(script:FindFirstAncestor("Services").Import)
local AdminAuth = Import("AdminAuth")

local AdminReply = {}

local MAX_LINES = 10

export type Reply = { lines: { string }, bad: boolean }

local consolePrint, consoleWarn = print, warn
local replies: { [thread]: Reply } = {}

-- Threads running a command relayed from another server. The rank check ran on the server the admin
-- typed on, and only our own servers can publish to our topics, but there is no admin PLAYER here for
-- the handlers that check again. Scoped to the THREAD, never a bare flag: a relayed handler that
-- yields must not hand admin to whoever happens to chat during the gap.
local relayThreads: { [thread]: true } = {}
-- Who TYPED a relayed command. The `caller` a relayed handler is handed is whoever this server
-- happened to have on it, so a global gift signed with `caller` credits a random bystander.
local relayBy: { [thread]: string } = {}

function AdminReply.senderName(player: Player): string
	local co = coroutine.running()
	return (co and relayBy[co]) or player.DisplayName
end

function AdminReply.isAdmin(player: Player): boolean
	local co = coroutine.running()
	if co and relayThreads[co] then
		return true
	end
	return AdminAuth.isAdmin(player)
end

function AdminReply.tag(player: Player): string
	return string.format("[AdminCommands][%s]", player.Name)
end

function AdminReply.emit(bad: boolean, ...)
	local parts = table.pack(...)
	local words: { string } = {}
	for idx = 1, parts.n do
		words[idx] = tostring(parts[idx])
	end
	local line = table.concat(words, " ")
	if bad then consoleWarn(line) else consolePrint(line) end

	local co = coroutine.running()
	local reply = if co then replies[co] else nil
	if not reply then
		return
	end
	reply.bad = reply.bad or bad
	if #reply.lines < MAX_LINES then
		-- The "[AdminCommands][Name]" console prefix is noise on a screen the caller owns.
		table.insert(reply.lines, (string.gsub(line, "^%[AdminCommands%]%[[^%]]*%]%s*", "")))
	elseif #reply.lines == MAX_LINES then
		table.insert(reply.lines, "… more in the server console")
	end
end

function AdminReply.print(...)
	AdminReply.emit(false, ...)
end

function AdminReply.warn(...)
	AdminReply.emit(true, ...)
end

-- The console pair, for the lines that belong ONLY in the log: a relay's own bookkeeping has no admin
-- standing in front of it.
AdminReply.consolePrint = consolePrint
AdminReply.consoleWarn = consoleWarn

function AdminReply.open(thread: thread?): Reply
	local reply: Reply = { lines = {}, bad = false }
	if thread then
		replies[thread] = reply
	end
	return reply
end

function AdminReply.close(thread: thread?)
	if thread then
		replies[thread] = nil
	end
end

-- Lift a thread's buffer out and hand it back later. runForEveryone replays one command per player and
-- wants every line under one answer rather than one answer per player.
function AdminReply.detach(thread: thread?): Reply?
	local reply = if thread then replies[thread] else nil
	AdminReply.close(thread)
	return reply
end

function AdminReply.attach(thread: thread?, reply: Reply?)
	if thread and reply then
		replies[thread] = reply
	end
end

function AdminReply.markRelay(thread: thread?, by: string?)
	if not thread then
		return
	end
	relayThreads[thread] = true
	if type(by) == "string" and #by > 0 then
		relayBy[thread] = by
	end
end

function AdminReply.clearRelay(thread: thread?)
	if thread then
		relayThreads[thread] = nil
		relayBy[thread] = nil
	end
end

function AdminReply.tokenize(message: string): { string }
	local tokens: { string } = {}
	for token in string.gmatch(message, "%S+") do
		table.insert(tokens, token)
	end
	return tokens
end

-- Resolve an optional trailing "who" arg to a player, defaulting to the caller. Matches
-- case-insensitively against BOTH Name and DisplayName, and an exact hit always beats a prefix: with
-- prefix-only matching over Name, "/give volts 1000 bob" could land on "bobby" while a real "Bob" was
-- standing right there, and a DisplayName (the only name an admin can SEE above someone's head) never
-- matched at all.
function AdminReply.resolveTarget(caller: Player, who: string?): Player?
	if not who or who == "" then
		return caller
	end
	local needle = string.lower(who)
	if needle == "me" or needle == "self" then
		return caller
	end
	local prefix: Player? = nil
	for _, p in Players:GetPlayers() do
		local name, display = string.lower(p.Name), string.lower(p.DisplayName)
		if name == needle or display == needle then
			return p
		end
		if not prefix
			and (string.sub(name, 1, #needle) == needle or string.sub(display, 1, #needle) == needle)
		then
			prefix = p
		end
	end
	return prefix
end

return AdminReply
