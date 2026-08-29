--!strict
--@title: AdminMessages
--[[@description:
	What the Server tab says back to the admin. Wording lives here, not in the controllers.
	Rules: never print an ID, no em dashes, keep it under ~42 characters. {braces} go through fill.
]]

local NoticeConfig = require(script.Parent.NoticeConfig)

local AdminMessages = {}

AdminMessages.fill = NoticeConfig.fill

-- The word that fills {reach}.
AdminMessages.Reach = {
	Here = "this server",
	Everywhere = "EVERY server",
}

-- Force: everyone drives the same thing for a few minutes.
AdminMessages.Force = {
	Armed = "Everyone on {what} for {minutes}m, {reach}",
	Stopped = "Everyone is back on their own kart",
	NotRunning = "Nothing was being forced",
	Failed = "Could not arm it",
}

-- Stock: hold something on the shop shelf.
AdminMessages.Stock = {
	Cleared = "Shop is back to its usual rotation",
	NothingPinned = "Nothing was pinned, so nothing changed",
	NeedsItem = "Pick a kart or an ability first",
	ShelfFull = "The {kind} shelf holds {slots} at once. Unpin one first",
	Disabled = "{name} is disabled and cannot be sold",
	Unknown = "No kart or ability called {word}",
	Picked = "{name} selected, now set how long",
	Idle = "Choose what to sell",
	IdleWith = "Sell {name}",
	Confirm = "Sell {name} for {minutes}m, {reach}",
	ConfirmStop = "Put the shop back to its rotation, {reach}",
}

AdminMessages.Disco = {
	Started = "Disco party for {minutes}m, {reach}",
	Stopped = "Disco party over",
	NotRunning = "No party was running",
	Failed = "Could not start it",
}

AdminMessages.Announce = {
	Empty = "Type a message first",
	Sent = "Announced to everyone",
	SentHereOnly = "Announced here only, the cross-server send failed",
	Confirm = "Announce to everyone for {seconds}s{extras}",
	NoImage = " (ImageID has no handler yet, ignored)",
}

-- The two Skin Wheel rows.
AdminMessages.Wheels = {
	Basic = "Basic Wheels to everyone",
	Exclusive = "Exclusive Wheels to everyone",
	Count = "How many (1)",
	Give = "GIVE",
	Confirm = "x{count} {name} to {reach}",
}

-- The Gift screen, which aims at the player rail.
AdminMessages.Gift = {
	Sent = "{name} to {who}",
	Confirm = "{name} x{count} to {reach}",
	ConfirmTake = "Take {name} from {who}?",
	TakeArmed = "TAKE armed. Clicking a card removes it",
	GiveArmed = "Giving",
}

-- After a card leaves for the other servers.
AdminMessages.Relay = {
	Sent = "{action} on EVERY server",
	HereOnly = "{action} here only, the cross-server send failed",
}

return AdminMessages
