# Sound memory — where the MB go

Measured 2026-08-21 on an idle client: `Sounds` category = **245 MB** (vs all textures 241 MB).
Every replicated Sound decodes at join; same id decodes once however many instances share it.
MB ≈ length × 0.34 (stereo 44.1k).

| What | ~MB | Verdict |
|---|---:|---|
| Playing music track (one at a time) | ~0.5 | fine — long audio STREAMS (small rolling buffer), never fully decoded |
| Kart/skin engine voices | ~180 | EVICT + re-export shorter |
| Long ability sounds | ~40 | EVICT |
| ~100 short SFX | ~25 | keep authored |

## Every sound, ranked by MB

| MB | Len | Id | Sound |
|---:|---:|---|---|
| ~0.5 | 179s | 109104310033261 | Race Lobby loop (music — STREAMED while playing, not resident) |
| 10.3 | 30s | 104840385428051 | DiscoFever DiscoMusic |
| 9.2 | 27s | 102934372423077 | Car Idle (default EngineIdle, shared ×8) |
| 8.2 | 24s | 130230011783464 | Drive Forward (default EngineDrive, shared ×7) |
| 6.9 | 20s | 110473577428559 | Paraglider Wind |
| 6.5 | 19s | 113043912841839 | UFO Hovering |
| 5.2 | 15s | 130318476827216 | Reverse Engine (default, shared ×8) |
| 5.1 | 15s | 91932137217330 | Kart5_VIP EngineDrive |
| 5.0 | 15s | 70990826428849 | DiscoFever_Sun DiscoMusic |
| 4.9 | 14s | 88580396746987 | Kart5_HotShot EngineIdle |
| 4.1 | 12s | 87597055278011 | Tank EngineDrive |
| 4.1 | 12s | 125357183753556 | Kart1_HoverKart EngineReverse |
| 3.9 | 11s | 123675018458924 | Reverse Loop |
| 3.8 | 11s | 82069622122017 | Kart6_ArminSupercar EngineReverse |
| 3.8 | 11s | 135120002418164 | Tank EngineIdle |
| 3.5 | 10s | 116430311238780 | Kart7_RoadHog EngineDrive |
| 3.4 | 10s | 99453458840942 | Kart5_Slime EngineDrive |
| 3.4 | 10s | 139550656465813 | Kart7_RoadHog EngineIdle |
| 3.4 | 10s | 80036470263489 | SmokeScreen Hiss |
| 3.3 | 10s | 135323237338265 | Car Skid Loop |
| 3.3 | 10s | 87177204306031 | Kart3_Ambulance EngineIdle |
| 3.2 | 9s | 103316529820643 | Engine Air Loop |
| 3.1 | 9s | 104100891614495 | Kart5 EngineDrive |
| 3.1 | 9s | 107724673005893 | Kart5_Slime EngineIdle |
| 3.0 | 9s | 121860342301309 | BlackHole_Tornado Hum |
| 2.9 | 9s | 82062388460688 | Kart6_ArminSupercar EngineDrive |
| 2.8 | 8s | 71819023020598 | Kart1_HoverKart EngineIdle |
| 2.8 | 8s | 95979245398819 | Kart4_BananaDenis EngineIdle |
| 2.8 | 8s | 140607233703081 | DiscoFever_Sun ToPlayers |
| 2.8 | 8s | 76543486621695 | Kart5_VIP EngineIdle |
| 2.8 | 8s | 134304259600743 | Kart3_Ambulance EngineReverse |
| 2.8 | 8s | 99614163408851 | BlackHole Hum |
| 2.8 | 8s | 113264704089915 | Kart5_VIP EngineReverse |
| 2.8 | 8s | 84016310988142 | Kart6_ArminSupercar EngineIdle |
| 2.7 | 8s | 123072753473189 | Kart5_HotShot EngineDrive |
| 2.4 | 7s | 109437738170537 | Magnetizer Chime |
| 2.4 | 7s | 136103454358529 | Kart1_HoverKart AmbientLoop |
| 2.4 | 7s | 111970044180088 | Boost Loop |
| 2.2 | 6.5s | 95134665043844 | Logo Sting (UI) |
| 2.2 | 6.5s | 84950679033358 | Skate EngineDrive |
| 2.1 | 6s | 100024876250459 | Kart4_BananaDenis EngineReverse |
| 2.0 | 6s | 82520105091308 | Boot sting (ReplicatedFirst spare) |
| 2.0 | 6s | 105787614604059 | Tank EngineReverse |
| 1.9 | 5.4s | 136037738290842 | Skate EngineReverse |
| 1.9 | 5.4s | 75015818754017 | Kart1_HoverKart EngineDrive |
| 1.7 | 5s | 134504478825980 | Kart7_RoadHog EngineReverse |

| 1.5 | 4.4s | 115279037860164 | Kart3_Ambulance AmbientLoop |
| 1.4 | 4.0s | 136136517020200 | Kart5_Slime EngineReverse |
| 1.3 | 3.9s | 131780076596311 | Victory Sting |
| 1.3 | 3.8s | 102197420956678 | Kart5_HotShot EngineReverse |
| 1.3 | 3.8s | 105579132466186 | Kart4_BananaDenis EngineDrive |
| 1.2 | 3.6s | 99038038766579 | NitroBoost Turbo |
| 1.2 | 3.6s | 134444515298181 | Kart3_Ambulance EngineDrive |
| 1.0 | 3.0s | 84460135523378 | Turbo 1 / default BoostPop (shared ×10) |
| 1.0 | 3.0s | 85376794279545 | Kart6_ArminSupercar BoostPop |
| 1.0 | 3.0s | 83866799220853 | Kart7_RoadHog BoostPop |
| 1.0 | 2.9s | 119152766660187 | Countdown |
| 1.0 | 2.8s | 114945885119676 | Kart3_Ambulance BoostPop |
| 0.9 | 2.6s | 103870210580091 | Invisibility Vanish |
| 0.9 | 2.5s | 107448917476967 | Kart5_Slime BoostPop |
| 0.8 | 2.4s | 121565388369094 | Tank BoostPop |
| 0.8 | 2.2s | 82685932934779 | Turbo Alt A |
| 0.8 | 2.2s | 129612274235248 | Turbo 2 |
| 0.8 | 2.2s | 94450491094118 | Turbo 3 |
| 0.8 | 2.2s | 127640952499743 | Drift Skid |
| 0.7 | 2.1s | 103607738665997 | TNT Fuse |
| 0.7 | 2.1s | 74960722737551 | Tank Shoot |
| 0.7 | 2.1s | 92508325315497 | Shield Raise |
| 0.7 | 2.0s | 103107429679886 | Kart5_VIP BoostPop |
| 0.7 | 2.0s | 96564625133350 | Defeat Sting |
| 0.7 | 1.9s | 138394335846442 | Spray Paint v2 |
| 0.7 | 1.9s | 110564711808742 | Paraglider Liftoff |
| 0.7 | 1.9s | 86342160093649 | Wheel Spin |
| 0.7 | 1.9s | 100668817048258 | Kart5_HotShot BoostPop Alt |
| 0.6 | 1.8s | 87272726343109 | Spraypaint |
| 0.6 | 1.8s | 106266256306777 | Spray Can Shake |
| 0.6 | 1.6s | 127395989701510 | CloneCar/FreakyFriday Despawn (shared ×2) |
| 0.6 | 1.6s | 81629588521032 | Crate Hit |
| 0.6 | 1.6s | 135090158011354 | MiniMode Shrink |
| 0.5 | 1.5s | 115262469683867 | Tire Screech |
| 0.5 | 1.5s | 110649961173603 | Scuff |
| 0.5 | 1.4s | 133931650309577 | Mini/Giant Grow (shared ×2) |
| 0.5 | 1.4s | 121239947807350 | Jump Boing |
| 0.5 | 1.4s | 85353450239159 | Kart5_HotShot BoostPop |
| 0.5 | 1.4s | 128688536976469 | Kart4_BananaDenis BoostPop |
| 0.5 | 1.4s | 77816295110806 | Summon Rarity 3 |
| 0.5 | 1.4s | 71636860075833 | Turbo Alt B |
| 0.5 | 1.4s | 137582423207576 | Car Bump |
| 0.4 | 1.3s | 74213246213795 | Go |
| 0.4 | 1.3s | 122803768130892 | Purchase |
| 0.4 | 1.3s | 130821183412989 | Invisibility Reappear |
| 0.4 | 1.3s | 76407377038215 | GiantMode Shrink |
| 0.4 | 1.2s | 134234282750006 | Rocket Launch |
| 0.4 | 1.2s | 108568255790173 | Summon Rarity 4 |
| 0.4 | 1.2s | 86127780394402 | Summon Rarity 2 |
| 0.4 | 1.2s | 107770222688479 | Summon Rarity 1 |
| 0.4 | 1.2s | 86557030712478 | Car Slam |
| 0.4 | 1.2s | 88787479437491 | OilSpill Slip |
| 0.4 | 1.2s | 122187423860473 | TNT Boom |
| 0.4 | 1.2s | 93024904400542 | SlimeThrow Splat |
| 0.4 | 1.2s | 96662759315985 | Rocket Boom |
| 0.4 | 1.2s | 132440411194277 | Shield Break |
| 0.4 | 1.2s | 76684529375710 | Shockwave Boom |
| 0.4 | 1.2s | 127217916118875 | Barrel Hit |
| 0.4 | 1.1s | 106793382382005 | Turbo 1 v2 / Nitro Fizz (shared ×2) |
| 0.4 | 1.1s | 86768467751517 | Tripmine Explosion |
| 0.4 | 1.1s | 132909565415882 | CloneCar/FreakyFriday/BEWARE Spawn (shared ×3) |
| 0.4 | 1.1s | 125568715057201 | Turbo 3 v2 |
| 0.4 | 1.1s | 108334375249353 | Sell |
| 0.4 | 1.1s | 82356661571852 | Turbo 2 v2 |
| 0.3 | 1.0s | 111539387147437 | Car Scrape |
| 0.3 | 0.9s | 74825950080858 | Wrong Way |
| 0.3 | 0.9s | 83988200070755 | CutTheBrakes Screech |
| 0.3 | 0.9s | 88100075010819 | Timer Tick |
| 0.3 | 0.9s | 97013191587260 | Ball Hit |
| 0.3 | 0.9s | 82470298955910 | Coin |
| 0.3 | 0.9s | 96911548069188 | Volta |
| 0.3 | 0.8s | 115665036785232 | Finish |
| 0.3 | 0.8s | 135143275967334 | Land / DiveStomp Stomp (shared ×2) |
| 0.3 | 0.8s | 73558023693668 | Open UI |
| 0.2 | 0.7s | 88206236385149 | Hop |
| 0.2 | 0.7s | 85802584683731 | Footstep 2 (shared ×2) |
| 0.2 | 0.7s | 130769311446993 | Skate BoostPop |
| 0.2 | 0.7s | 130838799046621 | Close Ui |
| 0.2 | 0.7s | 103303399608382 | Footstep 1 (shared ×2) |
| 0.2 | 0.7s | 9120996719 | Banner Dash |
| 0.2 | 0.7s | 131520300229125 | Wall Slam |
| 0.2 | 0.7s | 110398254079899 | Wheel Hit |
| 0.2 | 0.7s | 136159784468160 | Notif Bad |
| 0.2 | 0.6s | 121342521566914 | Wheel Open |
| 0.2 | 0.6s | 95895084690102 | Traffic Cone Hit |
| 0.2 | 0.6s | 121676585859035 | SlimeThrow Throw |
| 0.2 | 0.6s | 94819162884405 | BalloonBoost Liftoff |
| 0.2 | 0.5s | 73008256975151 | Character Jump (shared ×2) |
| 0.2 | 0.5s | 84934212823962 | SpikeStrip TirePop |
| 0.2 | 0.5s | 96152422213058 | Notif Good |
| 0.1 | 0.4s | 134027314657850 | Lap |
| 0.1 | 0.4s | 127739788923279 | TripMine Alarm |
| 0.1 | 0.4s | 89232301178142 | Wheel Obtain |
| 0.1 | 0.2s | 79421786645116 | Ability Denied |
| 0.1 | 0.2s | 106443240427474 | BalloonBoost Pop |
| 0.0 | 0.1s | 93559396055838 | Ability Cast |

**Reclaimable by evicting everything from DiscoMusic down through the engine voices (~5s+): ~170 MB.**
Re-exporting the engine loops at 3–5s shrinks the surviving voices ~5× further.
