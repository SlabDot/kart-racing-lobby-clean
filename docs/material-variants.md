# Material variants

Every `MaterialVariant` lives under `MaterialService`. A part references one **by name**, not by
instance, and `KartShopConfig`'s lookup is recursive — so variants can sit in pack folders, and moving
them between folders never breaks a kart. Deleting or **renaming** one does.

A wrap naming a variant that doesn't resolve renders as plain plastic and **warns once**
(`[KartShopConfig] wrap names MaterialVariant "X", which is not in MaterialService`). That warning is
the only symptom, so treat it as an error.

## In use (26)

Kart skins — every one of these is named by a wrap row in `KartShopConfig`:

| variant | base | used by |
|---|---|---|
| `MaterialCandy` | SmoothPlastic | Candy (id `SugarRush`) |
| `MaterialIce` | SmoothPlastic | Glacier |
| `MaterialDiamond` | SmoothPlastic | Diamond |
| `MaterialGold` | SmoothPlastic | — (VIP dropped it; see below) |
| `MaterialRainbow` | SmoothPlastic | Rainbow |
| `KartToxicSlime3` | Slate | Slime |
| `Missing_Texture` | Plastic | Error 404 |
| `Portal` | SmoothPlastic | Green Grid (id `Nether`) |
| `danger` | Metal | Hazard |
| `marble` | Marble | Malachite |
| `wood` | Wood | Timber |
| `Small Stud` | Plastic | Studs |
| `Weld` | Plastic | Fabricator |

Map / lobby build: `Boxmark`, `WALL1`, `WALL2`, `LINES1`, `LINES2`, `LINES4`, `LINES5`, `PANELS`,
`ground`, `Studs`, `MaterialVariant`. (The map's `Studs` variant is unrelated to the **Studs** wrap,
which uses `Small Stud`.)

`MaterialGold` is kept but currently unused by any wrap: VIP is built from plain `Rubber` + `Metal`
via `RoleMaterial`, because a gold TEXTURE on the shell reads as a gold kart rather than black-and-gold.

Terrain overrides — held by **instance reference** on `MaterialService`, so these must stay direct
children or the override drops: `Plaster`, `Water`.

## Dangling references

Names worn by parts that have never existed in this place — they render as the plain base material:

| name | parts |
|---|---:|
| `Weld 2x2 Smooth` | 102 |
| `Water1` | 34 |
| `2022 Stud` | 2 |
| `MaterialVariant1` | 1 |

Most likely imported models whose materials didn't come with them. `Weld 2x2 Smooth` → `Weld` is
probably the right remap.

## Deleted 2026-08-05 (124)

Removed as unused. Kept here so any of them can be re-created rather than re-sourced: a variant is
just a name, a base material, `StudsPerTile` and up to four texture ids.

| variant | pack | base | SPT | ColorMap | Normal | Roughness |
|---|---|---|---:|---|---|---|
| Aluminum | — | Metal | 10 | 10459175116 | 8348649478 | 8348649275 |
| Backrooms | — | SmoothPlastic | 10 | 13474619166 | 13474619166 | 13474619166 |
| Backrooms Ceiling | Ch4rb3n | Brick | 5 | 9594791497 | — | — |
| Backrooms Floor | Ch4rb3n | Fabric | 70 | 9239144738 | — | — |
| Backrooms Wall | Ch4rb3n | Brick | 5 | 9813537302 | — | — |
| Big Diamond Stud | Studs + | Plastic | 2 | 10510052678 | 10510033893 | — |
| Big Inlet | Studs + | Plastic | 2 | 10509827175 | 10509827228 | — |
| Big Metal Studs | Studs + | Metal | 2 | — | 10509831753 | 8397408387 |
| Big Metal Diamond Studs | Studs + | Metal | 2 | — | 10510033893 | 8397408387 |
| Big Stud | Studs + | Plastic | 2 | 10509831729 | 10509831753 | — |
| Big Universal | Studs + | Plastic | 4 | 10509840768 | 10509840812 | — |
| Big Weld | Studs + | Plastic | 4 | 10509843977 | 10509844001 | — |
| Checkered Dirt | textures | Ground | 10 | 185211693 | 9425711784 | 185211693 |
| CheckeredFloor | — | Plastic | 10 | 9468484279 | 9468483806 | 9468483528 |
| CheckeredTile | — | Metal | 22.27 | 10536172734 | 10536172860 | 10536172745 |
| Diamond Stud | Studs + | Plastic | 1 | 10510052678 | 10510033893 | — |
| FnafCheckeredTile | — | Metal | 22.27 | 10536172734 | 10536172860 | 10536172745 |
| Foam | — | Fabric | 3 | 6528959980 | 8564995611 | 8348649275 |
| Gold | — | Metal | 0 | 6300168494 | 8348649478 | 8348649275 |
| Inlet | Studs + | Plastic | 1 | 10509827175 | 10509827228 | — |
| KartCarbonFibre | — | DiamondPlate | 10 | 127601380335608 | 137840297227717 | 102377065472739 |
| KartCarbonFibre1 | — | DiamondPlate | 10 | 127423874224473 | 127311743676535 | 101959312189810 |
| KartCarbonFibre2 | — | DiamondPlate | 10 | 128740334335555 | 132941573946142 | 70707315682609 |
| KartCarbonFibre3 | — | DiamondPlate | 10 | 99468390574233 | 130080519097349 | 110142232645604 |
| KartToxicSlime | — | Slate | 10 | 82911457412395 | 102948509106637 | 132256305853306 |
| KartToxicSlime1 | — | Slate | 10 | 110051237876805 | 92268065484248 | 74005917606852 |
| KartToxicSlime2 | — | Slate | 10 | 137521966275980 | 111283530069043 | 100134937622923 |
| LINES3 | — | Plastic | 10 | — | 113552763984493 | — |
| Lava | — | Plastic | 10 | 14289077141 | — | — |
| MaterialArcadeCarpet | — | Fabric | 10 | 14986168567 | 14986202981 | 14986212742 |
| MaterialBlueGalaxy | — | Asphalt | 10 | 15448201330 | 15448201355 | 15448201275 |
| MaterialFire | — | SmoothPlastic | 12 | 108928237217524 | — | — |
| MaterialVoid | — | Brick | 3.9 | 97797596319706 | 97060849368384 | 106054512711280 |
| Metal Small Universal | Studs + | Metal | 1 | — | 10509840812 | 8397408387 |
| Metal Studs | Studs + | Metal | 1 | — | 10509831753 | 8397408387 |
| Metal Universal | Studs + | Metal | 2 | — | 10509840812 | 8397408387 |
| Metal Big Universal | Studs + | Metal | 4 | — | 10509840812 | 8397408387 |
| Metal Diamond Studs | Studs + | Metal | 1 | — | 10510033893 | 8397408387 |
| Small Inlet | Studs + | Plastic | 0.5 | 10509827175 | 10509827228 | — |
| Small Metal Diamond Studs | Studs + | Metal | 0.5 | — | 10510033893 | 8397408387 |
| Small Diamond Stud | Studs + | Plastic | 0.5 | 10510052678 | 10510033893 | — |
| Small Metal Studs | Studs + | Metal | 0.5 | — | 10509831753 | 8397408387 |
| Small Universal | Studs + | Plastic | 1 | 10509840768 | 10509840812 | — |
| Small Weld | Studs + | Plastic | 1 | 10509843977 | 10509844001 | — |
| Steel | — | Metal | 3 | 2129345445 | 8564995611 | 8348649275 |
| Stud | Studs + | Plastic | 1 | 10509831729 | 10509831753 | — |
| Universal | Studs + | Plastic | 2 | 10509840768 | 10509840812 | — |
| blue rust | — | Plastic | 10 | 16650993619 | — | — |
| triajirick | — | Plastic | 10 | — | 10971839150 | 11282544724 |
| RustyMetal | Rust | CorrodedMetal | 11 | 15891747971 | 15891747880 | 15891747768 |
| RustyMetal 2 | Rust | CorrodedMetal | 10.1 | 15891803535 | 15891803536 | 15891803504 |
| RustyMetal 3 | Rust | CorrodedMetal | 12 | 15891823785 | 15891823773 | 15891823770 |
| RustyMetal 4 | Rust | CorrodedMetal | 9.3 | 15891867658 | 15891867655 | 15891867623 |
| RustyMetal 5 | Rust | CorrodedMetal | 10 | 15891874120 | 15891874161 | 15891874083 |
| blankGhzGrass | textures | Grass | 5 | 12662760579 | 9425119267 | 1198630677 |
| bloodyMaterial | textures | Salt | 10 | 15135237892 | 15135237874 | 15135237845 |
| brick | textures | Plastic | 25 | 11388579990 | 11388581721 | 11388586166 |
| ghzGrass | textures | Grass | 5 | 12662718330 | 9425119267 | 1198630677 |
| ghzStone | textures | Slate | 10 | 12681190726 | 9425711784 | 185211693 |
| goryMaterial | textures | Salt | 2 | 15135255423 | 15135255397 | 15135255374 |
| grass | textures | Grass | 15 | 11392735189 | 11392737578 | 11392741965 |
| kafTiles | textures | Marble | 5 | 12282207774 | 8440505202 | 8440505014 |
| metalBlock | textures | Metal | 6 | 121205771240372 | 13901577468 | 13901588358 |
| metalFloor | textures | DiamondPlate | 25 | 5324314653 | 5324315242 | 5324315546 |
| metalGrid | textures | Metal | 30 | 12483739711 | 12483740975 | 12483741822 |
| metalGrill | textures | Metal | 10 | 13462177398 | 13462180419 | 13462181787 |
| metalTileFloor | textures | DiamondPlate | 9 | 5489087715 | 5489088420 | 6102603539 |
| missingTexture | textures | Plastic | 10 | 8693349028 | — | — |
| notReflective | textures | SmoothPlastic | 10 | — | — | 7424327574 |
| pavement | textures | Pavement | 3 | 17638808923 | 17638842851 | 14489531069 |
| rustyMetal | textures | CorrodedMetal | 8 | 8440512403 | 8440511995 | 8440511774 |
| snowyGhzGrass | textures | Grass | 5 | 82980319052061 | 9425119267 | 1198630677 |
| steelPlate | textures | Metal | 10 | 12483896604 | 12483897934 | 12483898698 |
| stone | textures | Cobblestone | 15 | 8444092526 | 11392737578 | 8444093882 |
| tileFloor | textures | Marble | 20 | 8440505519 | 8440505202 | 8440505014 |
| water | textures | Ice | 50 | 11326653297 | — | 11326670735 |
| wetGhzGrass | textures | Grass | 6 | 12662718330 | 9425119267 | 14401241683 |
| wip | textures | Plastic | 8 | 9624577540 | 12261059746 | 12261112725 |
| PH_AntiSlip | — | DiamondPlate | 3 | — | 131428183849495 | 87914054938713 |
| PH_BlueMetalPlate | — | Metal | 5 | — | 72333744306857 | 71646216828674 |
| PH_BrushedConcrete | — | Concrete | 6 | — | 137793332433261 | 91764840597270 |
| PH_CorrugatedIron | — | Metal | 6 | — | 118054894566523 | 134500025583438 |
| PH_CrackedConcrete | — | Concrete | 8 | — | 135232535119751 | 132331802869080 |
| PH_Denim | — | Fabric | 3 | — | 117014141922630 | 94273775339037 |
| PH_Fleece | — | Fabric | 3 | — | 118958294028081 | 71382581073985 |
| PH_Leather | — | Leather | 3 | — | 125966032382000 | 80337595964825 |
| PH_MetalGrate | — | DiamondPlate | 3 | — | 100362019439887 | 139586360111532 |
| PH_MetalPlate | — | Metal | 4 | — | 131937898443157 | 135916680633465 |
| PH_RustCoarse | — | CorrodedMetal | 4 | — | 99723583376126 | 113023708858749 |
| PH_RustyMetal | — | CorrodedMetal | 5 | — | 116765138659052 | 132992655748816 |

The 35 Minecraft variants (`MC` folder, `Grass`/`Ground`/`Ice` bases, 9 of them exact duplicates) were
deleted too — **including `Minecraft Nether Portal Terrain Portal`**, which the Nether wrap still named
until 2026-08-09. It had been rendering as plain plastic ever since, which is the failure mode this
whole page exists to warn about: a wrap naming a variant that isn't there warns once and then looks
merely dull, not broken. Nether points at `Portal` now. Their ColorMaps are the public Roblox ids from
the original pack.

## Reference builds

`ServerStorage.KartTexturesBackup` holds the showcase models these wraps were designed from —
`KartLineup` (108 karts, 6 karts x 18 skins), `TextureKarts`, `WrapPatterns`, and `SavedSkin` (the 13
source Trucks). **Nothing loads them at runtime.** They are documentation; the `KartShopConfig` rows
are the actual skins.
