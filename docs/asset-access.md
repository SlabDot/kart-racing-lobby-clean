# Asset access

Every asset the game references must be owned by the group that owns the game (or be public). An asset owned by
someone else does not error at the call site — it resolves to nothing, and only the output window
says why:

```
The experience doesn't have access permission to use asset id <id>. Click to share access
```

That line is the whole diagnosis. Nothing above it names the file, the controller, or the instance,
so the id is all you get; the rest of this page is how to turn one into a location.

## Running an audit

**Sound.** `TimeLength` is the test, not `IsLoaded` — an inaccessible sound preloads "Success" and
still measures 0. Probe Sounds must be **parented into the DataModel** or they never resolve and every
result reads as broken:

```lua
local CP = game:GetService("ContentProvider")
local sounds = {}
for _, svc in game:GetChildren() do
	pcall(function()
		for _, d in svc:GetDescendants() do
			if d:IsA("Sound") and d.SoundId ~= "" then table.insert(sounds, d) end
		end
	end)
end
CP:PreloadAsync(sounds)
for _, s in sounds do
	if s.TimeLength == 0 then warn(s:GetFullName(), s.SoundId) end
end
```

**Ownership.** `https://economy.roblox.com/v2/assets/<id>/details` is public and returns `Name`,
`AssetTypeId` and `Creator`. Anything whose creator is not that group will fail in the live game
regardless of whether it renders in Studio.

**Finding an id's instance.** Searching properties for the id string finds meshes, images and
animations, but **misses two cases**, which is what made the pad lights hard to locate:

- `Content` values do not stringify to their URI. Read `.Uri`, not `tostring(v)`.
- A texture pack is a packed *dependency*, not a property. The pad `SurfaceAppearance`s have no
  `TexturePack` property at all and their four map properties are empty strings — the id appears
  nowhere on the instance. The only thing that names the instance is the console line that precedes
  the permission error:

  ```
  Failed to fetch TexturePack in Workspace.Lobby.QUEUE 1....PadLight.SurfaceAppearance. (0)
  ```

  When a property sweep comes back empty, read the log rather than concluding the id is unused.

## Related

- `docs/material-variants.md` — the other way a surface silently renders as plain plastic.
- `docs/audio.md` — routing; a sound that loads can still be inaudible.
- `docs/skins.md` — asset resolution for karts and abilities.
