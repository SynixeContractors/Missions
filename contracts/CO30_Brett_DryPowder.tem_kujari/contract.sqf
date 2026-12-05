// Dry Powder - server side contract logic
// The Swift Response Battalion is stockpiling weapons in three neighbouring villages
// ahead of an offensive. Each village has a cache hidden in one building, a garrison,
// patrols, a sentry post on the road in and homemade bombs on the approaches.
//
// The force is almost all on foot: one technical at the headquarters village, and
// reinforcements that arrive in unarmed trucks.
//
// The villages and cache buildings are picked at mission start from the map. Nothing
// hostile spawns until a player leaves base (see AGENTS.md). Players get no scripted
// information.

if (!isServer) exitWith {};

// ------------------------------------------------------------------
// Settings
// ------------------------------------------------------------------
mission_basePos = [12010, 15080, 0];  // Synixe staging area, where the player slots are
mission_departRadius = 1000;          // The contract starts when a player gets this far from base
mission_villageCount = 3;
mission_iedsPerVillage = 2;
mission_qrfMax = 3;                   // Reinforcement waves, at most one per alerted village

private _srb = "synixe_factions_srb_militia_OPFOR_";
mission_classes = createHashMapFromArray [
    ["team4",  [_srb + "TeamLeader", _srb + "Rifleman", _srb + "Autorifleman", _srb + "Rifleman"]],
    ["team6",  [_srb + "TeamLeader", _srb + "Rifleman", _srb + "Rifleman", _srb + "Autorifleman", _srb + "Marksman", _srb + "Medic"]],
    ["squad8", [_srb + "SquadLeader", _srb + "TeamLeader", _srb + "Rifleman", _srb + "Rifleman", _srb + "Autorifleman", _srb + "Machinegunner", _srb + "RiflemanMAT", _srb + "Medic"]],
    ["driver", _srb + "Rifleman"],
    ["gunner", _srb + "Rifleman"],
    // The faction has no vehicles of its own, so generic ones are crewed with its men.
    // Only one armed vehicle in the whole mission.
    ["technical", "synixe_factions_Offroad_HMG"],
    ["truck", "synixe_factions_LUT_TransportCovered"],
    ["pickup", "synixe_factions_Offroad_Covered"],
    ["crates", ["Box_IND_Wps_F", "Box_IND_AmmoOrd_F", "Box_East_WpsLaunch_F"]],
    ["ieds", ["IEDLandSmall_F", "IEDLandSmall_F", "IEDUrbanSmall_F"]]
];

// ------------------------------------------------------------------
// State
// ------------------------------------------------------------------
mission_departTime = -1;
mission_hostileGroups = [];  // [group, village index, kind]
mission_caches = [];         // [crates, village index]
mission_alarms = [];
mission_qrfCount = 0;

// ------------------------------------------------------------------
// Helpers
// ------------------------------------------------------------------
// Server RPT only, for debugging
mission_fnc_log = {
    params ["_text"];
    diag_log format ["[DryPowder] %1", _text];
};

mission_fnc_players = {
    allPlayers - entities "HeadlessClient_F"
};

mission_fnc_zeus = {
    params ["_objects"];
    {
        _x addCuratorEditableObjects [_objects, true];
    } forEach allCurators;
};

// Road position between _min and _max metres from _center, not near players
mission_fnc_roadInRing = {
    params ["_center", "_min", "_max", ["_playerGap", 700]];
    private _result = [];
    private _tries = 0;
    private _players = call mission_fnc_players;
    while {_result isEqualTo [] && {_tries < 60}} do {
        _tries = _tries + 1;
        private _probe = _center getPos [_min + random (_max - _min), random 360];
        private _roads = _probe nearRoads 150;
        if (_roads isNotEqualTo []) then {
            private _road = selectRandom _roads;
            private _dist = _road distance2D _center;
            if (_dist > _min && {_dist < _max} && {(_players findIf {_x distance2D _road < _playerGap}) == -1}) then {
                _result = [getPosATL _road, _road];
            };
        };
    };
    if (_result isEqualTo []) then {
        _result = [_center getPos [_min, random 360], objNull];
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

// Faction units must be created after CBA_missionTime > 1, see AGENTS.md
mission_fnc_spawnGroup = {
    params ["_pos", "_classes"];
    private _group = createGroup [east, true];
    {
        _group createUnit [_x, _pos, [], 8, "NONE"];
    } forEach _classes;
    _group setBehaviour "AWARE";
    _group setCombatMode "YELLOW";
    _group setVariable ["lambs_danger_enableGroupReinforce", true, true];
    [units _group] call mission_fnc_zeus;
    _group
};

// Generic vehicles come with civilian crew, so they are crewed by hand.
// Returns [vehicle, crew group]
mission_fnc_spawnVehicle = {
    params ["_class", "_pos", "_road", ["_gunner", false]];
    private _veh = createVehicle [_class, _pos, [], 0, "NONE"];
    _veh setDir ([_road] call mission_fnc_roadDir);
    private _classes = [mission_classes get "driver"];
    if (_gunner) then { _classes pushBack (mission_classes get "gunner") };
    private _group = [_pos, _classes] call mission_fnc_spawnGroup;
    private _units = units _group;
    (_units # 0) moveInDriver _veh;
    if (_gunner && {count _units > 1}) then { (_units # 1) moveInGunner _veh };
    [[_veh]] call mission_fnc_zeus;
    [_veh, _group]
};

mission_fnc_addHostile = {
    params ["_group", "_village", "_kind"];
    mission_hostileGroups pushBack [_group, _village, _kind];
};

// ------------------------------------------------------------------
// Villages: three neighbours 5 to 11 km from base, 900 m to 3 km apart
// ------------------------------------------------------------------
private _towns = (nearestLocations [mission_basePos, ["NameCityCapital", "NameCity", "NameVillage"], 16000]) select {
    private _pos = locationPosition _x;
    private _d = _pos distance2D mission_basePos;
    text _x != ""
    && {_d > 5000} && {_d < 11000}
    && {count ((nearestObjects [_pos, ["House"], 200]) select { count (_x buildingPos -1) >= 2 }) >= 4}
};
if (count _towns < mission_villageCount) then {
    ["Not enough villages 5-11 km from base, using any village over 3 km away"] call mission_fnc_log;
    _towns = (nearestLocations [mission_basePos, ["NameCityCapital", "NameCity", "NameVillage", "NameLocal"], 20000]) select {
        text _x != "" && {(locationPosition _x) distance2D mission_basePos > 3000}
        && {(nearestObjects [locationPosition _x, ["House"], 200]) isNotEqualTo []}
    };
};

private _bestCluster = [];
{
    private _anchor = _x;
    private _anchorPos = locationPosition _anchor;
    private _cluster = [_anchor];
    {
        private _pos = locationPosition _x;
        private _d = _pos distance2D _anchorPos;
        if (
            count _cluster < mission_villageCount
            && {_d > 900} && {_d < 3000}
            && {(_cluster findIf { (locationPosition _x) distance2D _pos < 900 }) == -1}
        ) then {
            _cluster pushBack _x;
        };
    } forEach (_towns call BIS_fnc_arrayShuffle);
    if (count _cluster > count _bestCluster) then { _bestCluster = _cluster };
    if (count _bestCluster >= mission_villageCount) exitWith {};
} forEach (_towns call BIS_fnc_arrayShuffle);

if (count _bestCluster < mission_villageCount) then {
    [format ["Only found %1 neighbouring villages", count _bestCluster]] call mission_fnc_log;
};

// The village with the most buildings is the headquarters, and comes first
_bestCluster = [_bestCluster, [], { -(count (nearestObjects [locationPosition _x, ["House"], 200])) }, "ASCEND"] call BIS_fnc_sortBy;
mission_villages = _bestCluster apply {
    private _pos = locationPosition _x;
    _pos set [2, 0];
    [text _x, _pos]
};
mission_alarms = mission_villages apply { false };

// Cache building: near the middle of the village, with room inside for the crates
mission_cacheBuildings = mission_villages apply {
    _x params ["", "_pos"];
    private _houses = (nearestObjects [_pos, ["House"], 150]) select {
        count (_x buildingPos -1) >= 2 && {alive _x}
    };
    if (_houses isEqualTo []) then {
        _houses = (nearestObjects [_pos, ["House"], 300]) select { count (_x buildingPos -1) >= 1 };
    };
    if (_houses isEqualTo []) then { objNull } else { selectRandom _houses }
};

// ------------------------------------------------------------------
// Briefing markers (present from the start)
// ------------------------------------------------------------------
{
    _x params ["_name", "_pos"];
    private _marker = createMarker [format ["mission_village_%1", _forEachIndex], _pos];
    _marker setMarkerTypeLocal "mil_unknown";
    _marker setMarkerColorLocal "ColorOPFOR";
    _marker setMarkerText format ["Suspected cache: %1", _name];
    private _area = createMarker [format ["mission_village_area_%1", _forEachIndex], _pos];
    _area setMarkerShapeLocal "ELLIPSE";
    _area setMarkerSizeLocal [250, 250];
    _area setMarkerBrushLocal "Border";
    _area setMarkerColor "ColorOPFOR";
} forEach mission_villages;

[format [
    "Villages %1, cache buildings at %2",
    mission_villages apply { _x # 0 },
    mission_cacheBuildings apply { if (isNull _x) then { "none" } else { mapGridPosition _x } }
]] call mission_fnc_log;

// ------------------------------------------------------------------
// Spawning
// ------------------------------------------------------------------
mission_fnc_spawnCache = {
    params ["_index"];
    private _house = mission_cacheBuildings # _index;
    private _villagePos = (mission_villages # _index) # 1;
    // Lowest positions first, so the crates sit on the ground floor where possible
    private _positions = if (isNull _house) then { [] } else {
        [_house buildingPos -1, [], { _x # 2 }, "ASCEND"] call BIS_fnc_sortBy
    };
    if (_positions isEqualTo []) then { _positions = [_villagePos getPos [20, random 360]] };
    private _crates = [];
    {
        private _pos = _positions # (_forEachIndex min (count _positions - 1));
        if (_forEachIndex >= count _positions) then { _pos = _pos getPos [0.9 * _forEachIndex, random 360] };
        private _crate = createVehicle [_x, [0, 0, 0], [], 0, "CAN_COLLIDE"];
        _crate setPosATL _pos;
        _crate setDir random 360;
        // Nothing to loot: the crates are there to be blown up
        clearWeaponCargoGlobal _crate;
        clearMagazineCargoGlobal _crate;
        clearItemCargoGlobal _crate;
        clearBackpackCargoGlobal _crate;
        _crate setVariable ["mission_village", _index];
        _crate addEventHandler ["Killed", {
            params ["_crate"];
            [format ["Cache crate in village %1 destroyed", _crate getVariable ["mission_village", -1]]] call mission_fnc_log;
        }];
        _crates pushBack _crate;
    } forEach (mission_classes get "crates");
    [_crates] call mission_fnc_zeus;
    mission_caches pushBack [_crates, _index];
    if (isNull _house) then { getPosATL (_crates # 0) } else { getPosATL _house }
};

mission_fnc_spawnVillage = {
    params ["_index"];
    (mission_villages # _index) params ["_name", "_pos"];
    private _cachePos = [_index] call mission_fnc_spawnCache;

    // Garrison in the buildings around the cache
    private _garrison = [_cachePos, mission_classes get "squad8"] call mission_fnc_spawnGroup;
    [_garrison, _cachePos, 90, [], true] call lambs_wp_fnc_taskGarrison;
    [_garrison, _index, "garrison"] call mission_fnc_addHostile;

    // Guards on the cache itself
    private _guard = [_cachePos, mission_classes get "team6"] call mission_fnc_spawnGroup;
    [_guard, _cachePos, 40] call lambs_wp_fnc_taskDefend;
    [_guard, _index, "guard"] call mission_fnc_addHostile;

    // Patrol through and around the village
    private _patrol = [_pos getPos [120, random 360], mission_classes get "team6"] call mission_fnc_spawnGroup;
    [_patrol, _pos, 300, 5, [], true, true, false] call lambs_wp_fnc_taskPatrol;
    [_patrol, _index, "patrol"] call mission_fnc_addHostile;

    // Sentry post on a road in
    ([_pos, 250, 450, 0] call mission_fnc_roadInRing) params ["_sentryPos"];
    private _sentry = [_sentryPos, mission_classes get "team4"] call mission_fnc_spawnGroup;
    [_sentry, _sentryPos, 30] call lambs_wp_fnc_taskDefend;
    [_sentry, _index, "sentry"] call mission_fnc_addHostile;

    // Headquarters: a second garrison squad and the only technical in the area
    if (_index == 0) then {
        private _hq = [_pos, mission_classes get "squad8"] call mission_fnc_spawnGroup;
        [_hq, _pos, 200, [], true] call lambs_wp_fnc_taskGarrison;
        [_hq, _index, "headquarters"] call mission_fnc_addHostile;

        ([_pos, 30, 150, 0] call mission_fnc_roadInRing) params ["_techPos", "_techRoad"];
        ([mission_classes get "technical", _techPos, _techRoad, true] call mission_fnc_spawnVehicle) params ["_tech", "_crew"];
        [_crew, _index, "technical"] call mission_fnc_addHostile;
    };

    // IEDs on the roads in, 200 to 450 m out, known to the Swift Response Battalion
    private _roads = ((_pos nearRoads 450) select {
        private _d = _x distance2D _pos;
        _d > 200 && {_d < 450} && {_x distance2D _sentryPos > 60}
    }) call BIS_fnc_arrayShuffle;
    private _placed = [];
    {
        if (count _placed >= mission_iedsPerVillage) exitWith {};
        private _roadPos = getPosATL _x;
        if ((_placed findIf { _x distance2D _roadPos < 80 }) == -1) then {
            private _ied = createMine [selectRandom (mission_classes get "ieds"), _roadPos, [], 1.5];
            east revealMine _ied;
            _placed pushBack _roadPos;
        };
    } forEach _roads;

    [format ["Village %1 (%2): cache at %3, sentry at %4, %5 IEDs", _index, _name, mapGridPosition _cachePos, mapGridPosition _sentryPos, count _placed]] call mission_fnc_log;
};

mission_fnc_spawnAll = {
    for "_i" from 0 to (count mission_villages - 1) do {
        [_i] call mission_fnc_spawnVillage;
    };

    // Foot patrols in the country between the villages
    if (mission_villages isNotEqualTo []) then {
        private _centroid = [0, 0, 0];
        { _centroid = _centroid vectorAdd ((_x # 1) vectorMultiply (1 / count mission_villages)) } forEach mission_villages;
        for "_i" from 1 to 3 do {
            private _start = _centroid getPos [300 + random 600, random 360];
            private _group = [_start, mission_classes get "team6"] call mission_fnc_spawnGroup;
            [_group, _centroid, 1200, 6, [], true, true, false] call lambs_wp_fnc_taskPatrol;
            [_group, -1, "roam"] call mission_fnc_addHostile;
        };
    };

    [format [
        "Spawned %1 Swift Response Battalion units in %2 groups",
        { side group _x == east } count allUnits,
        count mission_hostileGroups
    ]] call mission_fnc_log;

    call mission_fnc_startLoops;
};

// ------------------------------------------------------------------
// Reinforcements: a truck of fighters and a pickup, both unarmed
// ------------------------------------------------------------------
mission_fnc_spawnQRF = {
    params ["_village"];
    if (mission_qrfCount >= mission_qrfMax) exitWith {};
    mission_qrfCount = mission_qrfCount + 1;
    private _target = (mission_villages # _village) # 1;
    ([_target, 2500, 3500, 900] call mission_fnc_roadInRing) params ["_pos", "_road"];
    private _unloadPos = _target getPos [400, _target getDir _pos];
    private _hunt = "if (local this) then { [group this, 500, 15, [], [], true, true, 0] spawn lambs_wp_fnc_taskHunt; };";

    {
        _x params ["_class", "_cargoClasses", "_offset"];
        private _spawnPos = _pos getPos [_offset, ([_road] call mission_fnc_roadDir) + 180];
        ([_class, _spawnPos, _road] call mission_fnc_spawnVehicle) params ["_veh", "_crew"];
        _crew setSpeedMode "FULL";
        _crew setBehaviour "CARELESS";
        private _unload = _crew addWaypoint [_unloadPos, 50];
        _unload setWaypointType "TR UNLOAD";
        _unload setWaypointStatements ["true", "if (local this) then { (group this) setBehaviour 'AWARE'; };"];

        private _cargo = [_spawnPos, _cargoClasses] call mission_fnc_spawnGroup;
        {
            _x moveInCargo _veh;
            if (isNull objectParent _x) then { deleteVehicle _x };
        } forEach units _cargo;
        private _getOut = _cargo addWaypoint [_unloadPos, 50];
        _getOut setWaypointType "GETOUT";
        _getOut setWaypointStatements ["true", _hunt];
        _unload synchronizeWaypoint [_getOut];
        [_crew, _village, "qrf"] call mission_fnc_addHostile;
        [_cargo, _village, "qrf"] call mission_fnc_addHostile;
    } forEach [
        [mission_classes get "truck", mission_classes get "squad8", 0],
        [mission_classes get "pickup", mission_classes get "team4", 30]
    ];
    [format ["QRF %1 moving to village %2 from %3", mission_qrfCount, _village, mapGridPosition _pos]] call mission_fnc_log;
};

// ------------------------------------------------------------------
// Loops
// ------------------------------------------------------------------
mission_fnc_startLoops = {
    // Alarm: a group at a village fighting
    [{
        {
            private _village = _forEachIndex;
            if (!_x) then {
                private _alarmed = mission_hostileGroups findIf {
                    _x params ["_group", "_v"];
                    _v == _village
                    && {!isNull leader _group}
                    && {alive leader _group}
                    && {behaviour leader _group == "COMBAT"}
                } != -1;
                if (_alarmed) then {
                    mission_alarms set [_village, true];
                    [format ["Alarm at village %1", _village]] call mission_fnc_log;
                    [_village] call mission_fnc_spawnQRF;
                };
            };
        } forEach mission_alarms;

        private _left = mission_caches select { (_x # 0) findIf { alive _x } != -1 };
        if (_left isEqualTo [] && {mission_caches isNotEqualTo []} && {isNil "mission_cachesLogged"}) then {
            mission_cachesLogged = true;
            ["All caches destroyed"] call mission_fnc_log;
        };
    }, 3] call CBA_fnc_addPerFrameHandler;
};

// Players can spend an hour at base gearing up before they leave, so nothing is
// spawned until the first player (not Zeus) leaves the staging area.
// This also keeps spawning after CBA_missionTime 1: the faction mod skips loadout
// randomization for units that exist before then (it assumes they were placed in Eden).
mission_fnc_departed = {
    private _zeus = allCurators apply { getAssignedCuratorUnit _x };
    ((call mission_fnc_players) - _zeus) findIf { _x distance2D mission_basePos > mission_departRadius } != -1
};

[{
    params ["", "_handle"];
    if (CBA_missionTime <= 1 || {!(call mission_fnc_departed)}) exitWith {};
    [_handle] call CBA_fnc_removePerFrameHandler;
    mission_departTime = CBA_missionTime;
    [format ["Contractors left base at mission time %1", round mission_departTime]] call mission_fnc_log;
    call mission_fnc_spawnAll;
}, 2] call CBA_fnc_addPerFrameHandler;
