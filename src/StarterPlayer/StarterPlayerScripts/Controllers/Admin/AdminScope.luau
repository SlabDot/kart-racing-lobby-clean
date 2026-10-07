--!strict
--@title: AdminScope
--[[@description:
	EVERY server, or just this one. ONE switch, at the top of the Server tab, for everything on it.

	It has been three shapes. First a "(here)" twin beside every card that could go global -- two
	buttons differing only in reach, which reads as two features. Then one switch per block, which was
	consistent but meant four of them on screen at once, each showing its own state: to fire anything
	you first had to find the right one and read it. Now there is one, it sits above everything it
	governs, and it is the first thing on the page.

	The widget is the authored `GlobalMode` button -- the "global on/off at the top" that used to
	switch PAGES. The page is a rail tab now, so the button is free, and what it says it does is what
	it does.

	Client-side and per-session; the server re-decides everything the payload asks for.
]]

local AdminScope = {}

local global = false
local listeners: { [string]: () -> () } = {}

-- Defaults to THIS SERVER. The safe half is the one an admin gets by not thinking about it: a card
-- that reaches players you cannot see should be something you chose, not something you forgot.
function AdminScope.isGlobal(): boolean
	return global
end

function AdminScope.set(on: boolean)
	if global == on then
		return
	end
	global = on
	for _, listener in listeners do
		listener()
	end
end

function AdminScope.toggle()
	AdminScope.set(not global)
end

function AdminScope.label(): string
	return if global then "EVERY SERVER" else "THIS SERVER"
end

-- The word the confirm line uses, so what an admin reads before the second click names the same reach
-- the button is about to have.
function AdminScope.reach(): string
	return if global then "EVERYONE on EVERY server" else "everyone in THIS server"
end

-- What the payload carries. nil rather than "local", so a server that has never heard of scopes
-- behaves exactly as it did before.
function AdminScope.field(): string?
	return if global then "global" else nil
end

-- Keyed by SURFACE, not appended: the panel is rebuilt per character, and a rebuilt page must replace
-- its listener rather than stack another onto a module that outlives it.
function AdminScope.onChange(key: string, listener: () -> ())
	listeners[key] = listener
end

return AdminScope
