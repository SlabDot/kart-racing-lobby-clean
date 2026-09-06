local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = {}

local IS_SERVER = RunService:IsServer()

-- THE FOLDER IS THE SERVER'S TO CREATE, and it is resolved on each use rather than captured once.
-- Both halves of that matter. `Events` lives only in the place file (nothing in src/ builds it), and
-- ReplicatedStorage is not guaranteed to have finished replicating when a client first requires this
-- module -- so a client that created its own would cache an EMPTY folder for the session, next to the
-- real one, and the real remotes would never land in it: every send waits forever on a child that
-- cannot arrive, and every listener binds to a folder nothing is ever added to. That is a client whose
-- networking is silently dead, decided by a load race.
local cached: Folder? = nil
local function events(): Folder?
	if cached and cached.Parent then
		return cached
	end
	local found = ReplicatedStorage:FindFirstChild("Events")
	if not found and IS_SERVER then
		local made = Instance.new("Folder")
		made.Name = "Events"
		made.Parent = ReplicatedStorage
		found = made
	end
	cached = found :: Folder?
	return cached
end

local REMOTE_TIMEOUT = 10

-- Once a name has timed out, later calls give up IMMEDIATELY instead of parking another thread for
-- ten seconds each -- the caller is usually a button the player keeps pressing. Healed rather than
-- permanent: if the remote does turn up (a service that started late), ChildAdded clears the mark and
-- the next call resolves normally.
local knownMissing: { [string]: boolean } = {}
local missingWatch: RBXScriptConnection? = nil
local function watchForHealing(folder: Folder)
	if missingWatch then
		return
	end
	missingWatch = folder.ChildAdded:Connect(function(child)
		knownMissing[child.Name] = nil
	end)
end

-- One line per name, not per call.
local warnedMissing: { [string]: boolean } = {}
local function warnMissing(remoteName: string, what: string)
	if warnedMissing[remoteName] then
		return
	end
	warnedMissing[remoteName] = true
	warn(string.format(
		"[Network] %s %q: not created after %ds. The service that owns it is off in this place, or the name changed. "
			.. "Calls are being DROPPED (silently, until this line).",
		what, remoteName, REMOTE_TIMEOUT))
end

-- Yields for the folder, but never forever. Callers that must not yield use `events()` and handle nil.
local function eventsWait(): Folder?
	local f = events()
	if f then
		return f
	end
	local found = ReplicatedStorage:WaitForChild("Events", REMOTE_TIMEOUT) :: Folder?
	if not found then
		warnMissing("Events", "folder")
		return nil
	end
	cached = found
	return found
end

-- Get the remote by name; the server creates it if absent, the client waits -- but only for
-- REMOTE_TIMEOUT. A bare WaitForChild here used to park the caller for the whole session on any remote
-- whose service this place skips, and a parked thread runs nothing after the call either, so one
-- missing remote could take a whole controller down without a single line in Output.
local function getRemoteEvent(
	remoteName: string,
	remoteClassName: ("RemoteEvent" | "RemoteFunction" | "UnreliableRemoteEvent")?
): (RemoteEvent | RemoteFunction)?
	local className = remoteClassName or "RemoteEvent"

	local folder = eventsWait()
	if not folder then
		return nil
	end
	local existing = folder:FindFirstChild(remoteName)
	if existing then
		return existing :: any
	end
	if IS_SERVER then
		local new = Instance.new(className)
		new.Name = remoteName
		new.Parent = folder
		return new
	end
	watchForHealing(folder)
	if knownMissing[remoteName] then
		return nil -- already waited the full timeout for this one; warnMissing has said so
	end
	local found = folder:WaitForChild(remoteName, REMOTE_TIMEOUT)
	if not found then
		knownMissing[remoteName] = true
		warnMissing(remoteName, "remote")
		return nil
	end
	return found :: any
end

-- Non-yielding: nil while the remote (or the Events folder) has not replicated. For a FIRE site on
-- an input path, where dropping the press beats parking the thread. getRemoteEvent is the waiting one.
function Network.findEvent(remoteName: string): RemoteEvent?
	local folder = events()
	local r = folder and folder:FindFirstChild(remoteName)
	return if r and r:IsA("RemoteEvent") then r else nil
end

function Network.getRemoteEvent(remoteName: string): RemoteEvent
	return getRemoteEvent(remoteName, "RemoteEvent") :: RemoteEvent
end

function Network.getRemoteFunction(remoteName: string): RemoteFunction
	return getRemoteEvent(remoteName, "RemoteFunction") :: RemoteFunction
end

-- For a STREAM whose latest packet is the only one that matters (an aim heading, a pose): dropped in
-- congestion instead of queued, so a stall never turns into a burst of stale frames. Same API as a
-- RemoteEvent from here on -- FireClient/OnClientEvent both exist on it -- so only the CREATION
-- differs, and the server has to have created it before anything else asks for the name.
function Network.getUnreliableEvent(remoteName: string): RemoteEvent
	return getRemoteEvent(remoteName, "UnreliableRemoteEvent") :: RemoteEvent
end

function Network:FireServer(remoteName: string, ...)
	local remoteEvent = getRemoteEvent(remoteName)
	if not remoteEvent then
		return -- warnMissing already said why, once
	end
	(remoteEvent :: RemoteEvent):FireServer(...)
end

function Network:InvokeServer(remoteName: string, ...)
	local remoteFunction = getRemoteEvent(remoteName, "RemoteFunction")
	if not remoteFunction then
		return nil
	end
	return (remoteFunction :: RemoteFunction):InvokeServer(...)
end

-- A player who left mid-flight is the normal case, not a fault -- they are gone, there is nothing to
-- deliver to. Anything else passed as `client` is a caller bug and would be swallowed by Roblox.
function Network:FireClient(remoteName: string, client: Player, ...)
	if typeof(client) ~= "Instance" or not client:IsA("Player") then
		warn(string.format("[Network] FireClient %q: `client` is %s, not a Player -- dropped", remoteName, typeof(client)))
		return
	end
	if client.Parent == nil then
		return
	end
	local remoteEvent = getRemoteEvent(remoteName)
	if not remoteEvent then
		return
	end
	(remoteEvent :: RemoteEvent):FireClient(client, ...)
end

function Network:FireAllClients(remoteName: string, ...)
	local remoteEvent = getRemoteEvent(remoteName)
	if not remoteEvent then
		return
	end
	(remoteEvent :: RemoteEvent):FireAllClients(...)
end

function Network:InvokeClient(remoteName: string, client: Player, ...)
	local remoteFunction = getRemoteEvent(remoteName, "RemoteFunction")
	if not remoteFunction then
		return nil
	end
	return (remoteFunction :: RemoteFunction):InvokeClient(client, ...)
end

function Network.OnServerEvent(remoteName: string): RBXScriptSignal
	return (getRemoteEvent(remoteName) :: RemoteEvent).OnServerEvent
end

function Network.OnClientEvent(remoteName: string): RBXScriptSignal
	return (getRemoteEvent(remoteName) :: RemoteEvent).OnClientEvent
end

local INVOKE_TIMEOUT = REMOTE_TIMEOUT

-- Ask the server, but give up rather than hanging on a remote that is never coming: a service this
-- place skips (TutorialSkip, MatchOnly) leaves its RemoteFunction uncreated, and a bare InvokeServer
-- parks the calling thread there for the session. Returns ok, result — `false, nil` means the remote
-- never showed, `false, err` means the handler threw. Callers decide whether an absent one is worth
-- a warning; on a place without that service it usually is not.
function Network.invoke(remoteName: string, ...): (boolean, any)
	local folder = events()
	local remote = folder and folder:FindFirstChild(remoteName)
	if not remote and not IS_SERVER then
		folder = eventsWait()
		remote = folder and folder:WaitForChild(remoteName, INVOKE_TIMEOUT)
	end
	if not remote then
		warnMissing(remoteName, "remote function")
		return false, nil
	end
	if not remote:IsA("RemoteFunction") then
		warn(string.format("[Network] invoke %q: found a %s, expected a RemoteFunction", remoteName, remote.ClassName))
		return false, nil
	end
	local ok, result = pcall(function(...)
		return (remote :: RemoteFunction):InvokeServer(...)
	end, ...)
	return ok, result
end

export type Binding = { Disconnect: (Binding) -> () }

-- Listen without ever yielding: a remote its service never created (a service switched off in this
-- place) would otherwise hang the caller's thread forever, which on a lifecycle thread stalls the boot.
-- Binds now if the remote is there, else the moment it replicates; the handle cancels either state.
function Network.onClient(remoteName: string, handler: (...any) -> ()): Binding
	local binding = { _conn = nil :: RBXScriptConnection?, _dead = false }
	local watches: { RBXScriptConnection } = {}

	local function stopWatches()
		for _, c in watches do
			c:Disconnect()
		end
		table.clear(watches)
	end

	function binding:Disconnect()
		self._dead = true
		stopWatches()
		if self._conn then
			self._conn:Disconnect()
			self._conn = nil
		end
	end

	local function bind(remote: RemoteEvent)
		if binding._dead then
			return
		end
		stopWatches()
		-- NO debug.profilebegin/profileend around `handler`. A profile annotation lives on the current
		-- frame's stack, and a remote handler is arbitrary listener code: it yields (WaitForChild,
		-- task.wait, an InvokeServer round-trip) or it errors, and either one leaves the profileend
		-- with nothing open -- "No active profile annotation", once per remote, forever.
		binding._conn = remote.OnClientEvent:Connect(handler)
	end

	local function watchFolder(folder: Folder)
		local found = folder:FindFirstChild(remoteName)
		if found and found:IsA("RemoteEvent") then
			bind(found)
			return
		end
		table.insert(watches, folder.ChildAdded:Connect(function(child)
			if child.Name == remoteName and child:IsA("RemoteEvent") then
				bind(child)
			end
		end))
		-- Closes the gap between the FindFirstChild above and the ChildAdded connect.
		local late = folder:FindFirstChild(remoteName)
		if late and late:IsA("RemoteEvent") then
			bind(late)
		end
	end

	local folder = events()
	if folder then
		watchFolder(folder)
		return binding
	end

	-- The Events folder itself has not replicated yet. Watching ReplicatedStorage for it is the whole
	-- reason this path exists: binding to a folder we invented instead is what silently kills a
	-- client's networking for the session.
	table.insert(watches, ReplicatedStorage.ChildAdded:Connect(function(child)
		if binding._dead or child.Name ~= "Events" or not child:IsA("Folder") then
			return
		end
		cached = child :: Folder
		watchFolder(child :: Folder)
	end))
	local lateFolder = events()
	if lateFolder then
		watchFolder(lateFolder)
	end

	-- A listener that never binds is the quiet half of this: nothing errors, the player just never
	-- receives that message again. Say so once, on the same clock as the send side.
	task.delay(REMOTE_TIMEOUT, function()
		if not binding._dead and binding._conn == nil then
			warnMissing(remoteName, "listener for remote")
		end
	end)

	return binding
end

return Network
