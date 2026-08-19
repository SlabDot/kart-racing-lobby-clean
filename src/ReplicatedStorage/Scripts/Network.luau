local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = {}

local remotesFolder = ReplicatedStorage:FindFirstChild("Events")
if not remotesFolder then
	remotesFolder = Instance.new("Folder")
	remotesFolder.Name = "Events"
	remotesFolder.Parent = ReplicatedStorage
end

-- Get the remote by name; on the server create it if absent, on the client wait for it.
local function getRemoteEvent(remoteName: string, remoteClassName: "RemoteEvent" | "RemoteFunction"?): RemoteEvent | RemoteFunction
	remoteClassName = remoteClassName or "RemoteEvent"
	
	local existing = remotesFolder:FindFirstChild(remoteName)
	if existing then
		return existing
	else
		if RunService:IsClient() then
			return remotesFolder:WaitForChild(remoteName)
		else
			local new = Instance.new(remoteClassName)
			new.Name = remoteName
			new.Parent = remotesFolder
			return new
		end
	end
end

function Network.getRemoteEvent(remoteName: string): RemoteEvent
	return getRemoteEvent(remoteName, "RemoteEvent")
end

function Network.getRemoteFunction(remoteName: string): RemoteFunction
	return getRemoteEvent(remoteName, "RemoteFunction")
end

function Network:FireServer(remoteName: string, ...)
	local remoteEvent = getRemoteEvent(remoteName)
	remoteEvent:FireServer(...)
end

function Network:InvokeServer(remoteName: string, ...)
	local remoteFunction = getRemoteEvent(remoteName, "RemoteFunction")
	return remoteFunction:InvokeServer(...)
end

function Network:FireClient(remoteName: string, client: Player, ...)
	local remoteEvent = getRemoteEvent(remoteName)
	remoteEvent:FireClient(client, ...)
end

function Network:FireAllClients(remoteName: string, ...)
	local remoteEvent = getRemoteEvent(remoteName)
	remoteEvent:FireAllClients(...)
end

function Network:InvokeClient(remoteName: string, client: Player, ...)
	local remoteFunction = getRemoteEvent(remoteName, "RemoteFunction")
	return remoteFunction:InvokeClient(client, ...)
end

function Network.OnServerEvent(remoteName: string): RBXScriptSignal
	local remoteEvent = getRemoteEvent(remoteName)
	return remoteEvent.OnServerEvent
end

function Network.OnClientEvent(remoteName: string): RBXScriptSignal
	local remoteEvent = getRemoteEvent(remoteName)
	return remoteEvent.OnClientEvent
end

local INVOKE_TIMEOUT = 10

-- Ask the server, but give up rather than hanging on a remote that is never coming: a service this
-- place skips (TutorialSkip, MatchOnly) leaves its RemoteFunction uncreated, and a bare InvokeServer
-- parks the calling thread there for the session. Returns ok, result — `false, nil` means the remote
-- never showed, `false, err` means the handler threw. Callers decide whether an absent one is worth
-- a warning; on a place without that service it usually is not.
function Network.invoke(remoteName: string, ...): (boolean, any)
	local remote = remotesFolder:FindFirstChild(remoteName)
	if not remote and RunService:IsClient() then
		remote = remotesFolder:WaitForChild(remoteName, INVOKE_TIMEOUT)
	end
	if not remote or not remote:IsA("RemoteFunction") then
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

	function binding:Disconnect()
		self._dead = true
		if self._conn then
			self._conn:Disconnect()
			self._conn = nil
		end
	end

	local function bind(remote: Instance)
		if binding._dead then
			return
		end
		binding._conn = (remote :: RemoteEvent).OnClientEvent:Connect(handler)
	end

	local existing = remotesFolder:FindFirstChild(remoteName)
	if existing then
		bind(existing)
		return binding
	end

	local watch: RBXScriptConnection
	watch = remotesFolder.ChildAdded:Connect(function(child)
		if child.Name ~= remoteName or not child:IsA("RemoteEvent") then
			return
		end
		watch:Disconnect()
		bind(child)
	end)
	binding._conn = watch

	-- Closes the gap between the FindFirstChild above and the ChildAdded connect.
	local late = remotesFolder:FindFirstChild(remoteName)
	if late and late:IsA("RemoteEvent") then
		watch:Disconnect()
		bind(late)
	end

	return binding
end

return Network
