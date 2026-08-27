--!strict
--@title: AdminLoan
--[[@description:
	The ledger behind every item an admin hands out TEMPORARILY -- a forced kart, a forced ability.

	A temp grant has to go into OwnedKarts / OwnedAbilities or the spawn lifecycle and the loadout
	invariant refuse to use it, and that is a write to the persisted profile. Undoing it on a timer is
	not enough: a server that dies mid-event never runs the undo, and the player keeps a kart nobody
	paid for -- the same leak /purgescan was written to clean up after.

	So the loan is written to the profile BEFORE the grant and cleared after the revoke. A loan still
	sitting there when a profile LOADS can only be one the granting server never finished, so it is
	swept then. Between the two, a loan is never a purchase: it is not in the shop's ledger, it earns
	no analytics grant event, and it says who caused it.

	Ownership is only ever ADDED here for something the player did not already have -- `open` returns
	false when they own it for real, and `close` then leaves it alone.
]]

local AdminLoan = {}

local KEY = "AdminLoans"

export type Deps = {
	DataService: {
		Get: (self: any, player: Player, path: any) -> any,
		Set: (self: any, player: Player, path: any, value: any) -> (),
		GetProfile: (self: any, player: Player) -> any,
		ProfileLoaded: any,
	},
}

type Loan = { by: string?, at: number }

local deps: Deps? = nil

function AdminLoan.configure(d: Deps)
	deps = d
end

local function ledger(player: Player): { [string]: { [string]: Loan } }
	local raw = (deps :: Deps).DataService:Get(player, KEY)
	return if type(raw) == "table" then raw else {}
end

local function listOf(player: Player, field: string): { string }
	local raw = (deps :: Deps).DataService:Get(player, field)
	local out: { string } = {}
	if type(raw) == "table" then
		for _, id in raw do
			if type(id) == "string" then
				table.insert(out, id)
			end
		end
	end
	return out
end

-- Grant `id` into `field` only for as long as an admin needs it. Returns true when ownership was
-- actually added (so it must be taken back later), false when the player owns it for real.
--
-- The ledger write lands FIRST: crashing between the two lines must leave a loan with nothing
-- granted (the sweep no-ops) rather than a grant with nothing recording it (a free item).
function AdminLoan.open(player: Player, field: string, id: string, by: string?): boolean
	local d = deps
	if not d or not d.DataService:GetProfile(player) then
		return false
	end
	local owned = listOf(player, field)
	if table.find(owned, id) then
		return false
	end

	local book = ledger(player)
	local shelf = book[field]
	if not shelf then
		shelf = {}
		book[field] = shelf
	end
	shelf[id] = { by = by, at = os.time() }
	d.DataService:Set(player, KEY, book)

	table.insert(owned, id)
	d.DataService:Set(player, field, owned)
	return true
end

-- Take a loan back. A no-op for an id that was never loaned, so it is safe to call on every restore
-- path without first asking whether this particular player got the temp grant.
function AdminLoan.close(player: Player, field: string, id: string)
	local d = deps
	if not d or not d.DataService:GetProfile(player) then
		return
	end
	local book = ledger(player)
	local shelf = book[field]
	if not (shelf and shelf[id]) then
		return
	end

	local owned = listOf(player, field)
	local idx = table.find(owned, id)
	if idx then
		table.remove(owned, idx)
		d.DataService:Set(player, field, owned)
	end

	shelf[id] = nil
	if next(shelf) == nil then
		book[field] = nil
	end
	d.DataService:Set(player, KEY, if next(book) ~= nil then book else nil)
end

-- The loan BECAME a purchase: drop the ledger row and leave the ownership standing. Called from the
-- buy paths, which must sell an item the player is only holding on loan -- the Disco Party pins its
-- ability to the shelf for exactly that, and a loan read as ownership makes the shelf unsellable.
-- Returns true when there was a loan to settle, so a caller can tell a sale from a re-grant.
function AdminLoan.settle(player: Player, field: string, id: string): boolean
	local d = deps
	if not d or not d.DataService:GetProfile(player) then
		return false
	end
	local book = ledger(player)
	local shelf = book[field]
	if not (shelf and shelf[id]) then
		return false
	end
	shelf[id] = nil
	if next(shelf) == nil then
		book[field] = nil
	end
	d.DataService:Set(player, KEY, if next(book) ~= nil then book else nil)
	return true
end

-- Is this one still held on loan? The buy paths ask before refusing a sale as already-owned.
function AdminLoan.holds(player: Player, field: string, id: string): boolean
	local d = deps
	if not d or not d.DataService:GetProfile(player) then
		return false
	end
	local shelf = ledger(player)[field]
	return type(shelf) == "table" and shelf[id] ~= nil
end

-- Hand everything back. Called when the event that opened the loans ends, and on PlayerRemoving --
-- the profile is about to be released, and it must not be saved holding an admin's kart.
function AdminLoan.closeAll(player: Player)
	local d = deps
	if not d or not d.DataService:GetProfile(player) then
		return
	end
	-- Snapshotted first: close() deletes out of the very table this would otherwise be iterating,
	-- and Get hands back the live profile table rather than a copy.
	local pairsToClose: { { string } } = {}
	for field, shelf in ledger(player) do
		for id in shelf do
			table.insert(pairsToClose, { field, id })
		end
	end
	for _, entry in pairsToClose do
		AdminLoan.close(player, entry[1], entry[2])
	end
end

export type Entry = { field: string, id: string, by: string?, at: number }

-- Everything this player currently holds on loan. Flat and sorted, because every caller is printing
-- it: the ledger's own shape is field -> id -> row, which is three nested loops at each call site.
-- Reading it is the only way to answer "is anyone still holding something they were not given" --
-- the leak this whole module exists to prevent is invisible until someone looks.
function AdminLoan.list(player: Player): { Entry }
	local d = deps
	if not d or not d.DataService:GetProfile(player) then
		return {}
	end
	local out: { Entry } = {}
	for field, shelf in ledger(player) do
		for id, row in shelf do
			table.insert(out, {
				field = field,
				id = id,
				by = if type(row) == "table" and type(row.by) == "string" then row.by else nil,
				at = if type(row) == "table" and type(row.at) == "number" then row.at else 0,
			})
		end
	end
	table.sort(out, function(a, b)
		if a.at ~= b.at then
			return a.at > b.at -- newest first: a leak is the OLD one, and it sinks to the bottom
		end
		return a.id < b.id
	end)
	return out
end

function AdminLoan.attach()
	local d = deps
	if not d then
		return
	end
	-- A loan that survived a session belongs to a server that is gone: nothing is going to give it
	-- back, and the timer it was granted under expired while the player was offline.
	d.DataService.ProfileLoaded:Connect(function(player: Player)
		local open = ledger(player)
		if next(open) == nil then
			return
		end
		AdminLoan.closeAll(player)
		print(string.format("[AdminLoan] swept %s's leftover admin loans from a server that never handed them back",
			player.Name))
	end)
end

return AdminLoan
