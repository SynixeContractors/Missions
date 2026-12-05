# Synixe Contractors missions

Arma 3 co-op missions for the Synixe Contractors PMC community. Most missions are Zeus-run: the mission sets the scene, and a Zeus runs it live.

## Layout

- Folders are `<TYPE>30_<Author>_<Name>.<world>`: `CO30` contracts, `SCO30` sub-contracts (smaller jobs, for example for 4 to 6 players, still with the standard 30-slot base), `TRA30` training, `SPC30` specials. Contracts live in `contracts/`.
- Every mission needs `mission.sqm`, `do_not_edit/` and `edit_me/`. Copy `do_not_edit/` from a recent mission (template version 3, with `skipLobby = 1`) and never change it.
- `edit_me/description.ext` holds the title, summary, author, `synixe_type` and `synixe_start_time`.
- Missions an AI agent writes are credited to Claude, not to the person who asked for them: name the folder `<TYPE>30_Claude_<Name>.<world>`, and set `author = "Claude, Synixe Contractors";` in `edit_me/description.ext`, plus `author="Claude";` in `ScenarioData` and the matching `sourceName` in `mission.sqm`.
- `edit_me/briefing/` holds `situation.html`, `mission.html` and `objectives.html`. Write objectives as jot notes, not full sentences. In the briefing, write names out instead of acronyms or pronouns.
- Save `mission.sqm` unbinarized ("Binarize the Scenario File" off), so it can be diffed and edited as text.
- Eden saves `mission.sqm` with CRLF line endings. Edit it at the byte level, or keep CRLF when writing, so a small change doesn't rewrite every line.

## CI checks

The [mission reviewer](https://github.com/SynixeContractors/missionreviewer) runs on every push and PR:

- Each briefing `.html` file must be 1960 bytes or less (it's posted to Discord).
- In `mission.sqm`, `Mission >> Intel >> hour` must be exactly one hour before `synixe_start_time` (for example `hour=8;` with `synixe_start_time = 9;`).
- `minute` must be 0. Write `minute=0;` explicitly in the Intel block, because Eden drops it when saving. If it's missing, the checker falls back to the map's entry in `starts.txt`, reads the hour from it by mistake, and fails.
- "No hostiles found in mission" can be ignored when the hostiles are spawned by script.
- PR review rules and lore are in [.github/copilot-instructions.md](.github/copilot-instructions.md). In short: Virelia is friendly, and Calvane and the Calvane Security Pact are the main antagonists. Calvane or its allies can never be the employer. No operations against civilians.

## Mission design rules

- **No magic information.** Don't use `hint`, `systemChat` (not even to Zeus), BIS tasks (`BIS_fnc_taskCreate` or `createTask`), markers that appear mid-mission, or scripted handler/employer updates. Players learn things from the briefing, from what is in the world, and from characters who speak to them in person, and otherwise deal with what happens. `diag_log` for debugging is fine.
- **Markers present at the start are fine**, because they are part of the briefing.
- **The mission can run for an hour before the contract starts**, while players load in, get gear and prep at base. Don't time anything from mission start (`time`, `CBA_missionTime`). Start timers, and spawn AI that acts on its own (searches, patrols that could finish the objective), when players leave base: for example, the first non-Zeus player more than 1 km from the staging area.
- **NPCs don't follow players on their own.** For now, VIPs and sources are tied up with ACE captives (`["ace_captives_setHandcuffed", [_unit, true], _unit] call CBA_fnc_targetEvent`), and players escort them. A follow system may come to the modpack later.
- **NPC speech** means real voice lines: the group makes them with ElevenLabs and plays them with `synixe_missions_fnc_speak` (see `examples/FunctionSpeak.Stratis`). Don't fake speech with subtitles, hints or chat. If there are no voice lines yet, leave the speech out and put what players need in the briefing.
- **Named characters keep their names.** Anyone the briefing names (VIPs, hostages, targets, the dead) must carry that name in game, or players see a random name in the ACE menus. For units spawned by script, run `setName` with the array syntax on every machine with JIP (`[_unit, [_full, _first, _last]] remoteExec ["setName", 0, _unit]`) and set `ACE_Name` and `ACE_NameRaw` publicly. See `mission_fnc_setName` in `contracts/SCO30_Brett_CarrierPigeon.zargabad/contract.sqf`.
- **Ask before using a new mechanic**, meaning anything beyond spawned AI, the briefing, start markers, tied-up NPCs and the modpack helpers. So far:
  - Approved: timed enemy events counted from departure that players can see or hear in the world (for example rocket salvos at an empty field), scripted IEDs/mines on roads (`createMine`, then `east revealMine`), and intel laptops through `synixe_missions_fnc_computerUpload` that show information on their screen texture. For clandestine missions: an alarm siren (`playSound3D` from the compound) when guards go into combat, after which guards hunt and reinforcements drive in; yard floodlights on a generator that players can switch off (`synixe_missions_fnc_action`) or destroy; and guards kept relaxed (`SAFE`, slow, low `spotDistance`/`spotTime`) until the alarm. An unarmed NPC who is to be captured may surrender (`ace_captives_setSurrendered`) when a player gets within a few metres, so players can tie them up.
  - Declined: enemy artillery called onto players (LAMBS `taskArtilleryRegister`).
- **Keep armed vehicles rare.** Large enemy numbers are good, but they should be mostly infantry. Use one or two technicals for a whole mission, not one per roadblock or patrol, and bring reinforcements in unarmed trucks.
- Enemy artillery that has to keep firing gets infinite ammo: a `Fired` handler with `setVehicleAmmo 1`, added on every machine (`remoteExec ["addEventHandler", 0, _veh]`) and guarded with `local`. Send `doArtilleryFire` and `setVehicleAmmo` to the vehicle's owner with `remoteExecCall`.
- Helper functions from the modpack are shown in `examples/`: `synixe_missions_fnc_action`, `synixe_missions_fnc_speak` and `synixe_missions_fnc_computerUpload`.
- `synixe_missions_fnc_computerUpload` ([docs](https://synixe.contractors/MissionTemplate/functions/synixe/computerupload.html)) is called on every machine (`init.sqf`), but its `onStart` and `onComplete` callbacks run only on the server, with `params ["_object"]` for the laptop. Don't use `player` in them, and set state there directly instead of raising a server event.

## Spawning faction units from scripts

The Synixe faction mod ([Factions addons/main](https://github.com/SynixeContractors/Factions/tree/main/addons/main)) gives units their loadout through CBA class event handlers on its base classes:

- `Init`: if `CBA_missionTime <= 1`, the unit is marked `synixe_factions_main_randomLoadoutApplied`, because it is assumed to have been placed in Eden with a saved loadout.
- `InitPost`: if the unit is local and not marked, it calls `synixe_factions_main_fnc_randomizeLoadout`, then always `synixe_factions_main_fnc_addMagazines`.

So **units created by script before `CBA_missionTime > 1` (in `initServer.sqf`, for example) get no loadout.** Wait first:

```sqf
[{CBA_missionTime > 1}, { call mission_fnc_spawnAll }] call CBA_fnc_waitUntilAndExecute;
```

After that, `createUnit` and `createVehicleCrew` get the mod's loadouts automatically. Making units Zeus-editable (`addCuratorEditableObjects`) is a separate step, and doesn't touch loadouts.

## AI

The modpack has [LAMBS Danger](https://github.com/nk3nny/LambsDanger). Give scripted groups LAMBS waypoint tasks, not CBA or vanilla patrol and defend waypoints, so they react and reinforce:

- `lambs_wp_fnc_taskPatrol [group, pos, radius, waypointCount, area, dynamicPattern, enableReinforcement, teleport]`
- `lambs_wp_fnc_taskGarrison [group, pos, radius, area, teleport, sortByHeight, exitCondition, patrol]`
- `lambs_wp_fnc_taskDefend [group, pos, radius, area, teleport, useCover, stealth, patrol]`
- `lambs_wp_fnc_taskCQB [group, pos, radius, cycle, area]` clears buildings one by one, which suits house to house searches.
- `lambs_wp_fnc_taskHunt [group, radius, cycle, area, centerPos, onlyPlayers, enableReinforcement, flare]` and `lambs_wp_fnc_taskRush [group, radius, cycle, area, centerPos, onlyPlayers]`
- `lambs_wp_fnc_taskReset [group]` cancels a task before you give a new one. It returns a **new group** (unless soft reset), so use the return value.
- Set `_group setVariable ["lambs_danger_enableGroupReinforce", true, true]` so groups answer each other's calls for help. `taskReset` clears it, so set it again afterwards.
- Vehicle groups: drive in with a `MOVE` waypoint whose statement starts `taskHunt` or `taskRush` on arrival.

## Reusing a base

Most missions on a map start from the same staging area: 30 `synixe_factions_synixe_Contractor` slots, a `synixe_spectator_screen`, `crate_client_garage_*` spawners and `CargoNet_01_box_F` shop crates. For a new mission, copy those top-level entities from an existing mission on the same map, renumber the items, and set `ItemIDProvider nextID` above the highest copied `id`. Positions in `mission.sqm` are `{x, height, y}`, so `{8722, 0.8, 1249}` is map position `[8722, 1249]`.

## Classnames

- Faction classes follow `synixe_factions_<nation>_<branch>_<role>` and come from the faction mod, not from this repo. Check classnames against the source: `addons/<faction>/<branch>/CfgVehicles.hpp` in [Factions](https://github.com/SynixeContractors/Factions/tree/main/addons) lists the unit roles (`class CLASS(<Role>)`) and the vehicles (`@Vehicles({... "vehicles": [...]})`). Use for example `gh api repos/SynixeContractors/Factions/contents/addons/syndikat/militia/CfgVehicles.hpp -H 'Accept: application/vnd.github.raw'`. Classes already used in another mission's `mission.sqm` are also safe.
- Pick factions that fit the region. The Sons of the Coming Dawn (`comingdawn`) are Livonian. On Tanoa, Syndikat (`syndikat`: `militia` bandits, `army_combat` paramilitary) is a good fit for hostile forces, and the Horizon Islands Volunteer Guard (`nghi`) is the local government force.
- On Kujari, the Swift Response Battalion (`srb_militia`) is an established hostile faction. It has no vehicles of its own: use the generic `synixe_factions_<Vehicle>` classes from `addons/base_vehicles`. Those come with civilian crew, so spawn faction units and `moveInDriver`/`moveInGunner` them instead of `createVehicleCrew`.
- See [migration.md](migration.md) for vehicle classes that were renamed.

## Checking scripts

`hemtt` is installed. There is no standalone SQF linter, but copying mission `.sqf` files into a throwaway HEMTT project (`addons/main` with a stub `config.cpp`) and running `hemtt check` catches syntax errors and common mistakes.
