// Short Fuse - server side contract logic
// Find and kill or capture. Viliami Taufa builds Syndikat's roadside bombs. He is in one of
// three marked hamlets, but not which. A small team (4 to 6 players) finds him, kills or
// captures him, confirms who he is (his name shows in the ACE menus) and wrecks his workshop.
//
// The hamlets are picked at mission start and marked. Nothing hostile spawns until a player
// leaves base. When his hamlet is attacked, Viliami Taufa runs for a hiding place in the
// jungle with his two bodyguards, and pickups bring fighters to the hamlet under attack.
// Players get no scripted information.

if (!isServer) exitWith {};

// ------------------------------------------------------------------
// Settings
// ------------------------------------------------------------------
mission_tag = "ShortFuse";
mission_basePos = [5431, 4305, 0];  // Synixe staging area, where the player slots are
mission_departRadius = 700;         // The contract starts when a player gets this far from base
mission_baseGap = 2000;             // Nothing hostile spawns closer to base than this
mission_hamletMin = 3000;           // The hamlets are between these distances from base
mission_hamletMax = 9000;
mission_reinforceDelay = 180;       // Seconds after an alarm that the first pickup arrives
mission_targetName = "Viliami Taufa";

private _m = "synixe_factions_syndikat_militia_";      // Bandits, hold the hamlets
private _a = "synixe_factions_syndikat_army_combat_";  // Paramilitary, bodyguards and reinforcements
mission_classes = createHashMapFromArray [
    ["team4",  [_m + "TeamLeader", _m + "Rifleman", _m + "Autorifleman", _m + "Rifleman"]],
    ["team6",  [_m + "TeamLeader", _m + "Rifleman", _m + "Rifleman", _m + "Autorifleman", _m + "Marksman", _m + "Medic"]],
    ["bodyguards", [_a + "Rifleman", _a + "Rifleman"]],
    ["qrfTeam", [_a + "TeamLeader", _a + "Rifleman", _a + "Autorifleman", _a + "RiflemanMAT"]],
    ["driver", _a + "Rifleman"],
    ["gunner", _a + "Rifleman"],
    // The roaming technical is the only armed vehicle in the mission
    ["technical", _a + "Offroad_HMG"],
    ["pickup", _a + "Offroad_Covered"],
    ["target", "synixe_factions_civilians_Citizen_Polo_Pants_Tanoan"],
    ["workshop", ["Box_IND_AmmoOrd_F", "Box_IND_Support_F", "Box_IND_AmmoOrd_F"]]
];

// ------------------------------------------------------------------
// State
// ------------------------------------------------------------------
mission_groups = [];
mission_hamletGroups = [[], [], []];  // Syndikat groups per hamlet
mission_alarms = [false, false, false];
mission_target = objNull;
mission_targetGroup = grpNull;
mission_targetFled = false;
mission_qrfCount = 0;

// ------------------------------------------------------------------
// Helpers
// ------------------------------------------------------------------
// Server RPT only, for debugging
mission_fnc_log = {
    params ["_text"];
    diag_log format ["[%1] %2", mission_tag, _text];
};

mission_fnc_players = {
    private _zeus = allCurators apply { getAssignedCuratorUnit _x };
    allPlayers - entities "HeadlessClient_F" - _zeus
};

mission_fnc_zeus = {
    params ["_objects"];
    {
        _x addCuratorEditableObjects [_objects, true];
    } forEach allCurators;
};

// Give a unit the name the briefing uses: on every machine and for players joining later
// (setName on a person only takes effect where it runs), and for ACE menus (medical, captives)
mission_fnc_setName = {
    params ["_unit", "_name"];
    private _parts = _name splitString " ";
    [_unit, [_name, _parts # 0, _parts select [1] joinString " "]] remoteExec ["setName", 0, _unit];
    _unit setVariable ["ACE_Name", _name, true];
    _unit setVariable ["ACE_NameRaw", _name, true];
};

// True if there is no water on a straight line between the two positions
mission_fnc_overland = {
    params ["_from", "_to"];
    private _dist = _from distance2D _to;
    private _dir = _from getDir _to;
    private _wet = false;
    for "_d" from 0 to _dist step 50 do {
        if (surfaceIsWater (_from getPos [_d, _dir])) exitWith { _wet = true };
    };
    !_wet
};

// Road position between _min and _max metres from _center, on the same land as _center,
// away from players and from base. Returns [position, road] (road may be objNull).
mission_fnc_roadInRing = {
    params ["_center", "_min", "_max", ["_playerGap", 700], ["_dir", -1], ["_spread", 360]];
    private _result = [];
    private _players = call mission_fnc_players;
    private _tries = 0;
    while {_result isEqualTo [] && {_tries < 80}} do {
        _tries = _tries + 1;
        private _probeDir = [random 360, _dir - _spread / 2 + random _spread] select (_dir >= 0);
        private _probe = _center getPos [_min + random (_max - _min), _probeDir];
        private _roads = _probe nearRoads 200;
        if (_roads isNotEqualTo []) then {
            private _road = selectRandom _roads;
            private _dist = _road distance2D _center;
            if (
                _dist > _min && {_dist < _max}
                && {_road distance2D mission_basePos > mission_baseGap}
                && {(_players findIf {_x distance2D _road < _playerGap}) == -1}
                && {[getPosATL _road, _center] call mission_fnc_overland}
            ) then {
                _result = [getPosATL _road, _road];
            };
        };
    };
    if (_result isEqualTo []) then {
        ["No road found in ring, using open ground"] call mission_fnc_log;
        private _pos = _center getPos [_min, random 360];
        for "_i" from 1 to 36 do {
            if (!surfaceIsWater _pos) exitWith {};
            _pos = _center getPos [_min, _i * 10];
        };
        _result = [_pos, objNull];
    };
    _result
};

mission_fnc_roadDir = {
    params ["_road"];
    if (isNull _road) exitWith { random 360 };
    private _connected = roadsConnectedTo _road;
    if (_connected isEqualTo []) exitWith { random 360 };
    _road getDir (_connected # 0)
};

// Nearest road to a position. Returns [position, road] (road may be objNull).
mission_fnc_nearestRoad = {
    params ["_pos", ["_radius", 300]];
    private _roads = _pos nearRoads _radius;
    if (_roads isEqualTo []) exitWith { [_pos, objNull] };
    private _road = ([_roads, [], { _x distance2D _pos }, "ASCEND"] call BIS_fnc_sortBy) # 0;
    [getPosATL _road, _road]
};

// Faction units must be created after CBA_missionTime > 1, see AGENTS.md
mission_fnc_spawnGroup = {
    params ["_pos", "_classes"];
    private _group = createGroup [east, true];
    {
        _group createUnit [_x, _pos, [], 3, "NONE"];
    } forEach _classes;
    _group setCombatMode "YELLOW";
    _group setVariable ["lambs_danger_enableGroupReinforce", true, true];
    [units _group] call mission_fnc_zeus;
    mission_groups pushBack _group;
    _group
};

// A vehicle crewed by faction units: the first class drives, the second (if any) is gunner
mission_fnc_spawnVehicle = {
    params ["_class", "_pos", "_dir", "_crewClasses"];
    private _veh = createVehicle [_class, _pos, [], 0, "NONE"];
    _veh setDir _dir;
    private _group = [_pos, _crewClasses] call mission_fnc_spawnGroup;
    private _units = units _group;
    (_units # 0) moveInDriver _veh;
    if (count _units > 1) then { (_units # 1) moveInGunner _veh };
    [[_veh]] call mission_fnc_zeus;
    [_veh, _group]
};

// Fighters into a vehicle's passenger seats, anyone who doesn't fit is deleted
mission_fnc_loadCargo = {
    params ["_veh", "_group"];
    {
        _x moveInCargo _veh;
        if (isNull objectParent _x) then { deleteVehicle _x };
    } forEach units _group;
};

mission_fnc_hunt = {
    params ["_group", "_center", "_radius"];
    _group = [_group] call lambs_wp_fnc_taskReset;
    _group setVariable ["lambs_danger_enableGroupReinforce", true, true];
    _group setBehaviour "AWARE";
    _group setSpeedMode "NORMAL";
    [_group, _radius, 20, [], _center, true, true, 0] spawn lambs_wp_fnc_taskHunt;
    mission_groups pushBackUnique _group;
    _group
};

mission_fnc_rush = {
    params ["_group", "_center", "_radius"];
    _group = [_group] call lambs_wp_fnc_taskReset;
    _group setVariable ["lambs_danger_enableGroupReinforce", true, true];
    _group setBehaviour "AWARE";
    _group setSpeedMode "FULL";
    [_group, _radius, 15, [], _center, true] spawn lambs_wp_fnc_taskRush;
    mission_groups pushBackUnique _group;
    _group
};

// An unarmed vehicle drives fighters in from a road out of sight and drops them at _dropPos.
// On getting out, the fighters call mission_fnc_dismounted (defined by each mission).
mission_fnc_driveIn = {
    params ["_class", "_cargoClasses", "_dropPos", "_label", ["_min", 1500], ["_max", 2500]];
    ([_dropPos, _min, _max] call mission_fnc_roadInRing) params ["_pos", "_road"];
    ([_class, _pos, [_road] call mission_fnc_roadDir, [mission_classes get "driver"]] call mission_fnc_spawnVehicle) params ["_veh", "_crew"];
    _crew setSpeedMode "FULL";
    _crew setBehaviour "SAFE";
    private _unload = _crew addWaypoint [_dropPos, 20];
    _unload setWaypointType "TR UNLOAD";
    private _cargo = [_pos, _cargoClasses] call mission_fnc_spawnGroup;
    [_veh, _cargo] call mission_fnc_loadCargo;
    _cargo setBehaviour "AWARE";
    private _getOut = _cargo addWaypoint [_dropPos, 20];
    _getOut setWaypointType "GETOUT";
    _getOut setWaypointStatements ["true", "if (local this) then { [group this] call mission_fnc_dismounted; };"];
    _unload synchronizeWaypoint [_getOut];
    [format ["%1 from %2, dropping at %3", _label, mapGridPosition _pos, mapGridPosition _dropPos]] call mission_fnc_log;
    [_veh, _crew, _cargo]
};

// True once any of the groups is fighting
mission_fnc_anyFighting = {
    params ["_groups"];
    _groups findIf {
        !isNull _x && {!isNull leader _x} && {alive leader _x} && {behaviour leader _x == "COMBAT"}
    } != -1
};

// ------------------------------------------------------------------
// The hamlets: three neighbours in range of base, on the same land, 700 m to 3 km apart
// ------------------------------------------------------------------
private _candidates = (nearestLocations [mission_basePos, ["NameVillage", "NameLocal", "NameCity"], 15000]) select {
    private _pos = locationPosition _x;
    private _d = _pos distance2D mission_basePos;
    text _x != ""
    && {_d > mission_hamletMin} && {_d < mission_hamletMax}
    && {count ((nearestObjects [_pos, ["House"], 150]) select { count (_x buildingPos -1) >= 2 }) >= 3}
    && {[mission_basePos, _pos] call mission_fnc_overland}
};
mission_hamlets = [];
{
    private _first = _x;
    private _near = (_candidates - [_first]) select {
        private _d = locationPosition _x distance2D locationPosition _first;
        _d > 700 && {_d < 3000}
    };
    if (count _near >= 2) exitWith {
        mission_hamlets = [_first] + ((_near call BIS_fnc_arrayShuffle) select [0, 2]);
    };
} forEach (_candidates call BIS_fnc_arrayShuffle);
if (count mission_hamlets < 3) then {
    ["No three neighbouring hamlets on the same land, using any three in range"] call mission_fnc_log;
    private _any = (nearestLocations [mission_basePos, ["NameVillage", "NameLocal", "NameCity"], 15000]) select {
        text _x != "" && {locationPosition _x distance2D mission_basePos > 2000}
    };
    mission_hamlets = _any select [0, 3];
};
mission_hamletPos = mission_hamlets apply { private _p = locationPosition _x; _p set [2, 0]; _p };
mission_targetHamlet = floor random 3;

// Viliami Taufa's house: one with room inside, near the middle of his hamlet
private _houses = (nearestObjects [mission_hamletPos # mission_targetHamlet, ["House"], 150]) select { count (_x buildingPos -1) >= 3 && {alive _x} };
mission_targetHouse = if (_houses isEqualTo []) then { objNull } else { selectRandom _houses };
mission_targetHousePos = if (isNull mission_targetHouse) then { mission_hamletPos # mission_targetHamlet } else { getPosATL mission_targetHouse };

[format [
    "Hamlets %1, Viliami Taufa in %2 at %3",
    mission_hamlets apply { format ["%1 (%2)", text _x, mapGridPosition locationPosition _x] },
    text (mission_hamlets # mission_targetHamlet),
    mapGridPosition mission_targetHousePos
]] call mission_fnc_log;

// ------------------------------------------------------------------
// Briefing markers (present from the start)
// ------------------------------------------------------------------
{
    private _area = createMarker [format ["mission_hamlet_%1", _forEachIndex], _x];
    _area setMarkerShapeLocal "ELLIPSE";
    _area setMarkerSizeLocal [150, 150];
    _area setMarkerBrushLocal "Border";
    _area setMarkerColor "ColorOPFOR";
    private _label = createMarker [format ["mission_hamlet_label_%1", _forEachIndex], _x];
    _label setMarkerTypeLocal "mil_unknown";
    _label setMarkerColorLocal "ColorOPFOR";
    _label setMarkerText text (mission_hamlets # _forEachIndex);
} forEach mission_hamletPos;

// ------------------------------------------------------------------
// Spawning
// ------------------------------------------------------------------
mission_fnc_addHamletGroup = {
    params ["_group", "_hamlet"];
    (mission_hamletGroups # _hamlet) pushBack _group;
};

mission_fnc_spawnTarget = {
    private _positions = if (isNull mission_targetHouse) then { [mission_targetHousePos] } else { mission_targetHouse buildingPos -1 };
    private _pos = selectRandom _positions;

    // Two paramilitary bodyguards, with Viliami Taufa in their group
    mission_targetGroup = [_pos, mission_classes get "bodyguards"] call mission_fnc_spawnGroup;
    mission_target = mission_targetGroup createUnit [mission_classes get "target", _pos, [], 0, "CAN_COLLIDE"];
    mission_target setPosATL _pos;
    [mission_target, mission_targetName] call mission_fnc_setName;
    mission_target disableAI "PATH";
    mission_target allowFleeing 0;
    [[mission_target]] call mission_fnc_zeus;
    { _x setPosATL (_pos getPos [2, random 360]) } forEach (units mission_targetGroup - [mission_target]);
    [mission_targetGroup, mission_targetHamlet] call mission_fnc_addHamletGroup;

    // As the briefing describes him: a red cap and a pistol. After the faction mod's
    // InitPost, which can change clothing.
    [{
        removeHeadgear mission_target;
        mission_target addHeadgear "H_Cap_red";
        [mission_target, "hgun_Rook40_F", 2] call BIS_fnc_addWeapon;
    }, [], 2] call CBA_fnc_waitAndExecute;

    mission_target addMPEventHandler ["MPKilled", {
        if (!isServer) exitWith {};
        [format ["%1 was killed at %2", mission_targetName, mapGridPosition mission_target]] call mission_fnc_log;
    }];

    // His workshop, next to the house
    private _workshopPos = mission_targetHousePos getPos [8, random 360];
    {
        private _crate = createVehicle [_x, _workshopPos, [], 2, "NONE"];
        _crate setDir random 360;
        _crate addMPEventHandler ["MPKilled", {
            if (!isServer) exitWith {};
            [format ["Workshop crate %1 destroyed", typeOf (_this # 0)]] call mission_fnc_log;
        }];
        [[_crate]] call mission_fnc_zeus;
    } forEach (mission_classes get "workshop");
};

mission_fnc_spawnAll = {
    {
        private _hamlet = _forEachIndex;
        private _garrison = [_x, mission_classes get "team6"] call mission_fnc_spawnGroup;
        [_garrison, _x, 120, [], true] call lambs_wp_fnc_taskGarrison;
        [_garrison, _hamlet] call mission_fnc_addHamletGroup;
        if (_hamlet == mission_targetHamlet) then {
            private _patrol = [_x getPos [100, random 360], mission_classes get "team4"] call mission_fnc_spawnGroup;
            [_patrol, _x, 300, 5, [], true, true, false] call lambs_wp_fnc_taskPatrol;
            [_patrol, _hamlet] call mission_fnc_addHamletGroup;
        };
    } forEach mission_hamletPos;

    call mission_fnc_spawnTarget;

    // The technical drives between the hamlets
    private _centre = [0, 0, 0];
    { _centre = _centre vectorAdd (_x vectorMultiply (1 / 3)) } forEach mission_hamletPos;
    ([_centre, 300, 1500, 600] call mission_fnc_roadInRing) params ["_techPos", "_techRoad"];
    ([mission_classes get "technical", _techPos, [_techRoad] call mission_fnc_roadDir, [mission_classes get "driver", mission_classes get "gunner"]] call mission_fnc_spawnVehicle) params ["", "_techGroup"];
    [_techGroup, _centre, 1500, 6, [], true, true, false] call lambs_wp_fnc_taskPatrol;

    [format ["Spawned %1 Syndikat", { side group _x == east } count allUnits]] call mission_fnc_log;
    call mission_fnc_startLoops;
};

// ------------------------------------------------------------------
// Alarms
// ------------------------------------------------------------------
// Viliami Taufa runs for the jungle with his bodyguards, away from the nearest player
mission_fnc_targetFlee = {
    if (mission_targetFled || {!alive mission_target} || {mission_target getVariable ["ace_captives_isHandcuffed", false]}) exitWith {};
    mission_targetFled = true;
    private _players = call mission_fnc_players;
    private _away = if (_players isEqualTo []) then { random 360 } else {
        private _nearest = ([_players, [], { _x distance2D mission_target }, "ASCEND"] call BIS_fnc_sortBy) # 0;
        (_nearest getDir mission_target) - 45 + random 90
    };
    private _hide = mission_targetHousePos getPos [500 + random 300, _away];
    for "_i" from 1 to 20 do {
        if (!surfaceIsWater _hide && {(_hide nearRoads 100) isEqualTo []}) exitWith {};
        _hide = mission_targetHousePos getPos [500 + random 300, _away - 90 + random 180];
    };
    mission_target enableAI "PATH";
    mission_targetGroup selectLeader mission_target;
    mission_targetGroup setBehaviour "AWARE";
    mission_targetGroup setSpeedMode "FULL";
    mission_targetGroup setCombatMode "GREEN";
    private _wp = mission_targetGroup addWaypoint [_hide, 20];
    _wp setWaypointType "MOVE";
    _wp setWaypointStatements ["true", "if (local this) then { call mission_fnc_targetHidden; };"];
    [format ["%1 running for %2", mission_targetName, mapGridPosition _hide]] call mission_fnc_log;
};

mission_fnc_targetHidden = {
    [format ["%1 hiding at %2", mission_targetName, mapGridPosition mission_target]] call mission_fnc_log;
    if (alive mission_target) then { mission_target disableAI "PATH" };
    mission_targetGroup setCombatMode "YELLOW";
    [mission_targetGroup, getPosATL mission_target, 25] call lambs_wp_fnc_taskDefend;
};

mission_fnc_raiseAlarm = {
    params ["_hamlet"];
    if (mission_alarms # _hamlet) exitWith {};
    mission_alarms set [_hamlet, true];
    [format ["Alarm in %1", text (mission_hamlets # _hamlet)]] call mission_fnc_log;

    if (_hamlet == mission_targetHamlet) then { call mission_fnc_targetFlee };

    // Up to two pickups for the whole mission, to the first hamlets attacked
    if (mission_qrfCount < 2) then {
        mission_qrfCount = mission_qrfCount + 1;
        [{
            params ["_hamlet", "_count"];
            private _drop = ([(mission_hamletPos # _hamlet) getPos [300, random 360], 300] call mission_fnc_nearestRoad) # 0;
            [mission_classes get "pickup", mission_classes get "qrfTeam", _drop, format ["Pickup %1", _count]] call mission_fnc_driveIn;
        }, [_hamlet, mission_qrfCount], mission_reinforceDelay + 60 * (mission_qrfCount - 1)] call CBA_fnc_waitAndExecute;
    };
};

mission_fnc_dismounted = {
    params ["_group"];
    [_group, getPosATL leader _group, 600] call mission_fnc_hunt;
};

// ------------------------------------------------------------------
// Loops
// ------------------------------------------------------------------
mission_fnc_startLoops = {
    [{
        {
            if (!(mission_alarms # _forEachIndex) && {[_x] call mission_fnc_anyFighting}) then {
                [_forEachIndex] call mission_fnc_raiseAlarm;
            };
        } forEach mission_hamletGroups;
        // Shot at or hurt before anyone in his hamlet noticed
        if (!mission_targetFled && {alive mission_target} && {damage mission_target > 0.1}) then {
            [mission_targetHamlet] call mission_fnc_raiseAlarm;
        };
    }, 2] call CBA_fnc_addPerFrameHandler;

    // Debug: captured and brought back
    [{
        params ["", "_handle"];
        if (!alive mission_target) exitWith { [_handle] call CBA_fnc_removePerFrameHandler };
        if (mission_target getVariable ["ace_captives_isHandcuffed", false] && {mission_target distance2D mission_basePos < 100}) then {
            [_handle] call CBA_fnc_removePerFrameHandler;
            [format ["%1 was brought back to base alive", mission_targetName]] call mission_fnc_log;
        };
    }, 10] call CBA_fnc_addPerFrameHandler;
};

// ------------------------------------------------------------------
// Departure
// ------------------------------------------------------------------
// Players can spend an hour at base gearing up before they leave, so nothing is
// spawned until the first player (not Zeus) leaves the staging area.
// This also keeps spawning after CBA_missionTime 1: the faction mod skips loadout
// randomization for units that exist before then (it assumes they were placed in Eden).
[{
    params ["", "_handle"];
    if (CBA_missionTime <= 1) exitWith {};
    if ((call mission_fnc_players) findIf { _x distance2D mission_basePos > mission_departRadius } == -1) exitWith {};
    [_handle] call CBA_fnc_removePerFrameHandler;
    [format ["Contractors left base at mission time %1", round CBA_missionTime]] call mission_fnc_log;
    call mission_fnc_spawnAll;
}, 2] call CBA_fnc_addPerFrameHandler;
