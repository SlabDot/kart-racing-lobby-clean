--@title: ServerInit
--@author: Catalizn9
--@date: 04/22/26
--[[@description:
    Client entry point. ModuleLoader requires each Controllers child, runs :Init() on
    all, then :Start() on all. Add a controller by dropping a ModuleScript with :Init()/:Start().

    Controllers are grouped into folders (Menu/, Race/, Results/, Audio/, Monetization/,
    Shared/). The loader's FolderSearchDepth is 1, so it only auto-loads direct children of
    Controllers (DataController, KartController). A controller inside a group folder must carry
    a meta.json with Tags ["LOAD_MODULE"] (CollectionService loads it at any depth) AND the
    ClientOnly attribute -- without ClientOnly the server, which can see StarterPlayerScripts,
    would also require it. Shared/ holds lifecycle-free helpers (HudScale/Notice/UiConfig/
    MenuManager); they have no tag and are required on demand by the controllers that need them.
]]

local StarterPlayer = game:GetService("StarterPlayer")

if script.Parent == StarterPlayer.StarterPlayerScripts then
	return
end

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local ModuleLoader = require(ReplicatedStorage.ModuleLoader)

ModuleLoader.Start(script.Parent.Controllers)