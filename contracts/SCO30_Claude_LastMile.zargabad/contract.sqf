// Last Mile - server side contract logic
// Delivery. A small team (4 to 6 players) drives a van of medical supplies from base to a
// village clinic that Ikhwan as-Sayf is cutting off, parks it at the clinic door for Doctor
// Laila Karimi, and gets back out.
//
// The village and clinic are picked at mission start and marked, and the van waits at base.
// Nothing hostile spawns until a player leaves base: a roadblock and IEDs on the roads in,
// a patrol around the village and the mission's one technical. Once the van is parked at the
// clinic, Ikhwan as-Sayf attacks it. Players get no scripted information.

if (!isServer) exitWith {};

// ------------------------------------------------------------------
// Settings
// ------------------------------------------------------------------
mission_tag = "LastMile";
mission_basePos = [4998, 1918, 0];  // Synixe staging area, where the player slots are
mission_departRadius = 700;         // The contract starts when a player gets this far from base
mission_baseGap = 1500;             // Nothing hostile spawns closer to base than this
mission_clinicMin = 2500;           // The village is between these distances from base
mission_clinicMax = 7000;
mission_deliverRadius = 30;         // The van counts as delivered parked this close to the door
mission_iedCount = 3;
mission_attackDelay = 120;          // Seconds after delivery that the attack on the clinic starts

private _ias = "synixe_factions_ikhwanassayf_militia_OPFOR_";
mission_classes = createHashMapFromArray [
    ["team4",  [_ias + "TeamLeader", _ias + "Rifleman", _ias + "Autorifleman", _ias + "Rifleman"]],
    ["team6",  [_ias + "TeamLeader", _ias + "Rifleman", _ias + "Rifleman", _ias + "Autorifleman", _ias + "Marksman", _ias + "Medic"]],
    ["driver", _ias + "Rifleman"],
    ["gunner", _ias + "Rifleman"],
    // The roaming technical is the only armed vehicle in the mission
    ["technical", _ias + "Offroad_HMG"],
    ["pickup", _ias + "Offroad_Covered"],
    ["van", "synixe_factions_Van_Cargo"],
    ["doctor", "synixe_factions_civilians_Citizen_Polo_Pants_Takistan"],
    ["ieds", ["IEDLandSmall_F", "IEDLandSmall_F", "IEDUrbanSmall_F"]]
];

// ------------------------------------------------------------------
// State
// ------------------------------------------------------------------
mission_groups = [];
mission_doctor = objNull;
mission_delivered = false;
mission_parkedSince = -1;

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
// The clinic: a large house in a village away from base
// ------------------------------------------------------------------
private _villages = (nearestLocations [mission_basePos, ["NameVillage", "NameCity", "NameLocal"], 10000]) select {
    private _pos = locationPosition _x;
    private _d = _pos distance2D mission_basePos;
    text _x != "" && {_d > mission_clinicMin} && {_d < mission_clinicMax}
    && {count ((nearestObjects [_pos, ["House"], 200]) select { count (_x buildingPos -1) >= 3 }) >= 2}
};
// Prefer villages over the city, if there are any
private _small = _villages select { type _x != "NameCity" };
if (_small isNotEqualTo []) then { _villages = _small };
mission_villagePos = if (_villages isEqualTo []) then {
    ["No village found in range, using a point in range"] call mission_fnc_log;
    mission_basePos getPos [mission_clinicMin, random 360]
} else {
    locationPosition (selectRandom _villages)
};
mission_villagePos set [2, 0];

private _houses = (nearestObjects [mission_villagePos, ["House"], 250]) select {
    count (_x buildingPos -1) >= 3 && {alive _x} && {(_x buildingExit 0) isNotEqualTo [0, 0, 0]}
};
mission_clinic = if (_houses isEqualTo []) then { objNull } else {
    // The largest house near the middle of the village
    ([_houses, [], { count (_x buildingPos -1) }, "DESCEND"] call BIS_fnc_sortBy) # 0
};
mission_doorPos = if (isNull mission_clinic) then { mission_villagePos } else { mission_clinic buildingExit 0 };
mission_doorPos set [2, 0];

[format ["Clinic at %1, %2 m from base", mapGridPosition mission_doorPos, round (mission_doorPos distance2D mission_basePos)]] call mission_fnc_log;

// ------------------------------------------------------------------
// Briefing markers (present from the start)
// ------------------------------------------------------------------
private _marker = createMarker ["mission_clinic", mission_doorPos];
_marker setMarkerTypeLocal "mil_flag";
_marker setMarkerColorLocal "ColorBLUFOR";
_marker setMarkerText "Clinic";

// ------------------------------------------------------------------
// The van, waiting at base with the supplies (an object, so it exists from the start)
// ------------------------------------------------------------------
private _vanPos = mission_basePos findEmptyPosition [15, 80, mission_classes get "van"];
if (_vanPos isEqualTo []) then { _vanPos = mission_basePos getPos [30, random 360] };
mission_van = createVehicle [mission_classes get "van", _vanPos, [], 0, "NONE"];
mission_van setDir random 360;
mission_van addMPEventHandler ["MPKilled", {
    if (!isServer) exitWith {};
    ["The van was destroyed"] call mission_fnc_log;
}];
publicVariable "mission_van";
[[mission_van]] call mission_fnc_zeus;
[format ["Van waiting at %1", mapGridPosition mission_van]] call mission_fnc_log;

// ------------------------------------------------------------------
// Spawning
// ------------------------------------------------------------------
mission_fnc_spawnAll = {
    private _toBase = mission_doorPos getDir mission_basePos;

    // Doctor Laila Karimi waits at the clinic door
    private _doctorGroup = createGroup [civilian, true];
    mission_doctor = _doctorGroup createUnit [mission_classes get "doctor", mission_doorPos, [], 0, "CAN_COLLIDE"];
    [mission_doctor, "Laila Karimi"] call mission_fnc_setName;
    removeAllWeapons mission_doctor;
    mission_doctor disableAI "PATH";
    mission_doctor setDir _toBase;
    mission_doctor addMPEventHandler ["MPKilled", {
        if (!isServer) exitWith {};
        ["Doctor Laila Karimi was killed"] call mission_fnc_log;
    }];
    [[mission_doctor]] call mission_fnc_zeus;

    // A patrol around the village
    private _patrol = [mission_villagePos getPos [150, random 360], mission_classes get "team6"] call mission_fnc_spawnGroup;
    [_patrol, mission_villagePos, 400, 6, [], true, true, false] call lambs_wp_fnc_taskPatrol;

    // A roadblock on the road in from base
    ([mission_doorPos, 600, 1000, 500, _toBase, 100] call mission_fnc_roadInRing) params ["_blockPos"];
    private _block = [_blockPos, mission_classes get "team4"] call mission_fnc_spawnGroup;
    [_block, _blockPos, 30] call lambs_wp_fnc_taskDefend;
    [format ["Roadblock at %1", mapGridPosition _blockPos]] call mission_fnc_log;

    // IEDs on the roads in from base
    for "_i" from 1 to mission_iedCount do {
        ([mission_doorPos, 300, 1500, 300, _toBase, 140] call mission_fnc_roadInRing) params ["_roadPos", "_road"];
        if (!isNull _road) then {
            private _ied = createMine [selectRandom (mission_classes get "ieds"), _roadPos, [], 1.5];
            east revealMine _ied;
            [format ["IED at %1", mapGridPosition _roadPos]] call mission_fnc_log;
        };
    };

    // The technical drives the roads around the village
    ([mission_villagePos, 800, 1500, 600] call mission_fnc_roadInRing) params ["_techPos", "_techRoad"];
    ([mission_classes get "technical", _techPos, [_techRoad] call mission_fnc_roadDir, [mission_classes get "driver", mission_classes get "gunner"]] call mission_fnc_spawnVehicle) params ["", "_techGroup"];
    [_techGroup, mission_villagePos, 1200, 5, [], true, true, false] call lambs_wp_fnc_taskPatrol;
    [format ["Technical starting at %1", mapGridPosition _techPos]] call mission_fnc_log;

    call mission_fnc_startLoops;
};

mission_fnc_dismounted = {
    params ["_group"];
    [_group, mission_doorPos, 700] call mission_fnc_rush;
};

// The van is at the clinic: Ikhwan as-Sayf comes for it
mission_fnc_attackClinic = {
    for "_i" from 1 to 2 do {
        private _pos = ([mission_doorPos, 600, 900, 400] call mission_fnc_roadInRing) # 0;
        private _group = [_pos, mission_classes get "team6"] call mission_fnc_spawnGroup;
        [_group, mission_doorPos, 700] call mission_fnc_rush;
        [format ["Clinic attack group %1 from %2", _i, mapGridPosition _pos]] call mission_fnc_log;
    };
    [{
        private _drop = ([mission_doorPos getPos [400, random 360], 300] call mission_fnc_nearestRoad) # 0;
        [mission_classes get "pickup", mission_classes get "team4", _drop, "Clinic attack pickup"] call mission_fnc_driveIn;
    }, [], 180] call CBA_fnc_waitAndExecute;
};

// ------------------------------------------------------------------
// Loops
// ------------------------------------------------------------------
mission_fnc_startLoops = {
    // Delivered: the van parked at the clinic door for ten seconds
    [{
        params ["", "_handle"];
        if (!alive mission_van) exitWith { [_handle] call CBA_fnc_removePerFrameHandler };
        if (mission_van distance2D mission_doorPos < mission_deliverRadius && {speed mission_van < 2}) then {
            if (mission_parkedSince < 0) then { mission_parkedSince = CBA_missionTime };
            if (CBA_missionTime - mission_parkedSince > 10) then {
                [_handle] call CBA_fnc_removePerFrameHandler;
                mission_delivered = true;
                [format ["Van delivered at mission time %1", round CBA_missionTime]] call mission_fnc_log;
                [{ call mission_fnc_attackClinic }, [], mission_attackDelay] call CBA_fnc_waitAndExecute;
            };
        } else {
            mission_parkedSince = -1;
        };
    }, 2] call CBA_fnc_addPerFrameHandler;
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
