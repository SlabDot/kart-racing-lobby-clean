local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = {}

local remotesFolder = ReplicatedStorage:FindFirstChild("Events")
if not remotesFolder then
	remotesFolder = Instance.new("Folder")
	remotesFolder.Name = "Events"
	remotesFolder.Parent = ReplicatedStorage
end

-- Returns a remote event or creates and returns a new one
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

-- Exposed get method, returns a remote function object
function Network.getRemoteFunction(remoteName: string): RemoteFunction
	return getRemoteEvent(remoteName, "RemoteFunction")
end

-- Fire server
function Network:FireServer(remoteName: string, ...)
	local remoteEvent = getRemoteEvent(remoteName)
	remoteEvent:FireServer(...)
end

-- Invoke server
function Network:InvokeServer(remoteName: string, ...)
	local remoteFunction = getRemoteEvent(remoteName, "RemoteFunction")
	return remoteFunction:InvokeServer(...)
end

-- Fire client
function Network:FireClient(remoteName: string, client: Player, ...)
	local remoteEvent = getRemoteEvent(remoteName)
	remoteEvent:FireClient(client, ...)
end

-- Fire all clients
function Network:FireAllClients(remoteName: string, ...)
	local remoteEvent = getRemoteEvent(remoteName)
	remoteEvent:FireAllClients(...)
end

-- Invoke client
function Network:InvokeClient(remoteName: string, client: Player, ...)
	local remoteFunction = getRemoteEvent(remoteName, "RemoteFunction")
	return remoteFunction:InvokeClient(client, ...)
end

-- onServerEvent listener
function Network.OnServerEvent(remoteName: string): RBXScriptSignal
	local remoteEvent = getRemoteEvent(remoteName)
	return remoteEvent.OnServerEvent
end

-- onClientEvent listener
function Network.OnClientEvent(remoteName: string): RBXScriptSignal
	local remoteEvent = getRemoteEvent(remoteName)
	return remoteEvent.OnClientEvent
end

return Network
