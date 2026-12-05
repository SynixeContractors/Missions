// Dead Air - server side contract logic
// Defence. The Sons of the Coming Dawn wiped the software on a hilltop radio relay. A small
// team (4 to 6 players) drives up, clears the hill, reloads the relay from its laptop
// (synixe_missions_fnc_computerUpload, 15 minutes, set up in init.sqf) and holds the hill
// until the reload is done, then leaves.
//
// The hill is picked at mission start and marked, and the relay objects exist from the start.
// The small Coming Dawn team on the hill spawns when a player leaves base. The attack waves
// are timed from the moment the reload starts (the upload's onStart, which runs on the server).
// Players get no scripted information: they see the attackers coming.

if (!isServer) exitWith {};

// ------------------------------------------------------------------
// Settings
// ------------------------------------------------------------------
mission_tag = "DeadAir";
mission_basePos = [1031, 11408, 0];  // Synixe staging area, where the player slots are
mission_departRadius = 700;          // The contract starts when a player gets this far from base
mission_baseGap = 2000;              // Nothing hostile spawns closer to base than this
mission_siteMin = 3000;              // The relay hill is between these distances from base
mission_siteMax = 7000;
mission_uploadTime = 900;            // Seconds to reload the relay, must match init.sqf
// Waves, in seconds after the reload starts
mission_waveTimes = [60, 300, 600];

private _cd = "synixe_factions_comingdawn_militia_OPFOR_";
mission_classes = createHashMapFromArray [
    ["team4",  [_cd + "TeamLeader", _cd + "Rifleman", _cd + "Autorifleman", _cd + "Rifleman"]],
    ["team6",  [_cd + "TeamLeader", _cd + "Rifleman", _cd + "Rifleman", _cd + "Autorifleman", _cd + "Marksman", _cd + "Medic"]],
    ["squad8", [_cd + "SquadLeader", _cd + "TeamLeader", _cd + "Rifleman", _cd + "Rifleman", _cd + "Autorifleman", _cd + "Machinegunner", _cd + "RiflemanMAT", _cd + "Medic"]],
    ["driver", _cd + "Rifleman"],
    ["gunner", _cd + "Rifleman"],
    // The last wave's technical is the only armed vehicle in the mission
    ["technical", _cd + "Offroad_HMG"],
    ["truck", _cd + "LUT_TransportCovered"],
    ["pickup", _cd + "Offroad_Covered"],
    ["mast", "Land_TTowerSmall_1_F"],
    ["generator", "Land_PowerGenerator_F"],
    ["desk", "Land_PortableDesk_01_sand_F"],
    ["laptop", "Land_Laptop_03_sand_F"],
    ["sandbags", "Land_BagFence_Round_F"]
];

// ------------------------------------------------------------------
// State
// ------------------------------------------------------------------
mission_groups = [];
mission_hillGroups = [];
mission_defenceStarted = false;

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

// Open ground between _min and _max metres from _center, away from players
mission_fnc_groundInRing = {
    params ["_center", "_min", "_max", ["_playerGap", 400]];
    private _players = call mission_fnc_players;
    private _result = _center getPos [_min, random 360];
    for "_i" from 1 to 60 do {
        private _pos = _center getPos [_min + random (_max - _min), random 360];
        if (!surfaceIsWater _pos && {(_players findIf { _x distance2D _pos < _playerGap }) == -1}) exitWith {
            _result = _pos;
        };
    };
    _result
};

// ------------------------------------------------------------------
// The relay hill: the highest of many points in range, out of town, with a road close by
// ------------------------------------------------------------------
private _best = [];
private _bestHeight = -1000;
for "_i" from 1 to 600 do {
    private _pos = mission_basePos getPos [mission_siteMin + random (mission_siteMax - mission_siteMin), random 360];
    private _height = getTerrainHeightASL _pos;
    if (
        _height > _bestHeight
        && {!surfaceIsWater _pos}
        && {(surfaceNormal _pos) # 2 > 0.95}
        && {(_pos nearRoads 400) isNotEqualTo []}
        && {(_pos nearRoads 40) isEqualTo []}
        && {(nearestObjects [_pos, ["House"], 200]) isEqualTo []}
    ) then {
        _best = _pos;
        _bestHeight = _height;
    };
};
if (_best isEqualTo []) then {
    ["No hilltop found, using open ground in range"] call mission_fnc_log;
    _best = [mission_basePos, mission_siteMin, mission_siteMax, 0] call mission_fnc_groundInRing;
};
mission_sitePos = _best;
mission_sitePos set [2, 0];
[format ["Relay at %1, %2 m from base, %3 m high", mapGridPosition mission_sitePos, round (mission_sitePos distance2D mission_basePos), round _bestHeight]] call mission_fnc_log;

// ------------------------------------------------------------------
// Briefing markers (present from the start)
// ------------------------------------------------------------------
private _marker = createMarker ["mission_relay", mission_sitePos];
_marker setMarkerTypeLocal "loc_Transmitter";
_marker setMarkerColorLocal "ColorBlack";
_marker setMarkerText "Radio relay";

// ------------------------------------------------------------------
// The relay (objects only, so it exists from the start)
// ------------------------------------------------------------------
{
    _x hideObjectGlobal true;
} forEach (nearestTerrainObjects [mission_sitePos, ["TREE", "SMALL TREE", "BUSH"], 15, false, true]);

private _dir = random 360;
mission_mast = createVehicle [mission_classes get "mast", mission_sitePos, [], 0, "CAN_COLLIDE"];
mission_mast setDir _dir;
mission_mast allowDamage false;

mission_generator = createVehicle [mission_classes get "generator", mission_sitePos getPos [5, _dir + 90], [], 0, "CAN_COLLIDE"];
mission_generator setDir _dir;
mission_generator allowDamage false;

private _deskPos = mission_sitePos getPos [5, _dir - 90];
mission_desk = createVehicle [mission_classes get "desk", _deskPos, [], 0, "CAN_COLLIDE"];
mission_desk setDir (_dir + 90);
mission_desk allowDamage false;
mission_laptop = createVehicle [mission_classes get "laptop", _deskPos, [], 0, "CAN_COLLIDE"];
mission_laptop setPosATL (mission_desk modelToWorld [0, 0, (boundingBoxReal mission_desk) # 1 # 2]);
mission_laptop setDir (_dir + 90);
mission_laptop allowDamage false;
publicVariable "mission_laptop";

// Sandbags left by the Livonian Defence Force
{
    private _bag = createVehicle [mission_classes get "sandbags", mission_sitePos getPos [14, _dir + _x], [], 0, "CAN_COLLIDE"];
    _bag setDir (_dir + _x);
} forEach [0, 120, 240];

[[mission_mast, mission_generator, mission_desk, mission_laptop]] call mission_fnc_zeus;

// ------------------------------------------------------------------
// Spawning
// ------------------------------------------------------------------
mission_fnc_spawnAll = {
    // The team that wiped the relay is still on the hill, with a patrol around it
    private _guard = [mission_sitePos getPos [20, random 360], mission_classes get "team4"] call mission_fnc_spawnGroup;
    [_guard, mission_sitePos, 40] call lambs_wp_fnc_taskDefend;
    private _patrol = [mission_sitePos getPos [200, random 360], mission_classes get "team4"] call mission_fnc_spawnGroup;
    [_patrol, mission_sitePos, 350, 5, [], true, true, false] call lambs_wp_fnc_taskPatrol;
    mission_hillGroups = [_guard, _patrol];
    ["Hill team and patrol spawned"] call mission_fnc_log;
};

mission_fnc_dismounted = {
    params ["_group"];
    [_group, mission_sitePos, 900] call mission_fnc_rush;
};

// ------------------------------------------------------------------
// Defence: called from the upload's onStart (server only)
// ------------------------------------------------------------------
mission_fnc_startDefence = {
    if (mission_defenceStarted) exitWith {};
    mission_defenceStarted = true;
    [format ["Reload started at mission time %1", round CBA_missionTime]] call mission_fnc_log;

    // Anyone left of the hill team goes for the relay
    {
        if (!isNull _x && {units _x findIf {alive _x} != -1}) then {
            [_x, mission_sitePos, 600] call mission_fnc_rush;
        };
    } forEach mission_hillGroups;

    // Wave 1: on foot from the woods
    [{
        private _pos = [mission_sitePos, 500, 700] call mission_fnc_groundInRing;
        private _group = [_pos, mission_classes get "team6"] call mission_fnc_spawnGroup;
        [_group, mission_sitePos, 900] call mission_fnc_rush;
        [format ["Wave 1 on foot from %1", mapGridPosition _pos]] call mission_fnc_log;
    }, [], mission_waveTimes # 0] call CBA_fnc_waitAndExecute;

    // Wave 2: a truck drops a squad below the hill
    [{
        private _drop = ([mission_sitePos getPos [500, random 360], 300] call mission_fnc_nearestRoad) # 0;
        [mission_classes get "truck", mission_classes get "squad8", _drop, "Wave 2 truck"] call mission_fnc_driveIn;
    }, [], mission_waveTimes # 1] call CBA_fnc_waitAndExecute;

    // Wave 3: a pickup of fighters, and the technical drives up close and fights
    [{
        private _drop = ([mission_sitePos getPos [450, random 360], 300] call mission_fnc_nearestRoad) # 0;
        [mission_classes get "pickup", mission_classes get "team4", _drop, "Wave 3 pickup"] call mission_fnc_driveIn;

        ([mission_sitePos, 1500, 2500] call mission_fnc_roadInRing) params ["_pos", "_road"];
        ([mission_classes get "technical", _pos, [_road] call mission_fnc_roadDir, [mission_classes get "driver", mission_classes get "gunner"]] call mission_fnc_spawnVehicle) params ["_tech", "_crew"];
        _crew setBehaviour "AWARE";
        _crew setSpeedMode "FULL";
        private _stop = ([mission_sitePos getPos [300, random 360], 300] call mission_fnc_nearestRoad) # 0;
        private _wp = _crew addWaypoint [_stop, 20];
        _wp setWaypointType "MOVE";
        _wp setWaypointStatements ["true", "if (local this) then { [group this, mission_sitePos, 700] call mission_fnc_hunt; };"];
        [format ["Wave 3 technical from %1", mapGridPosition _pos]] call mission_fnc_log;
    }, [], mission_waveTimes # 2] call CBA_fnc_waitAndExecute;
};

// Called from the upload's onComplete (server only)
mission_fnc_reloaded = {
    if (mission_laptop getVariable ["mission_reloaded", false]) exitWith {};
    mission_laptop setVariable ["mission_reloaded", true, true];
    [format ["Reload finished at mission time %1", round CBA_missionTime]] call mission_fnc_log;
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
