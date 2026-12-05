// Cold Chain - server side contract logic
// Ambush. The Swift Response Battalion is moving a stolen Mercy Tide van, with its driver
// Ibrahim Sow tied up inside, between two towns. A small team (4 to 6 players) picks its
// ambush site, stops the convoy, and brings the van and Ibrahim Sow back to base.
//
// The two towns are picked at mission start and marked. Nothing hostile spawns until a
// player leaves base. The convoy sets off a set time after that (the briefing says so).
// When it is attacked the escort fights, the van runs for the destination town, and pickups
// bring more fighters. Players get no scripted information.

if (!isServer) exitWith {};

// ------------------------------------------------------------------
// Settings
// ------------------------------------------------------------------
mission_tag = "ColdChain";
mission_basePos = [12010, 15080, 0];  // Synixe staging area, where the player slots are
mission_departRadius = 1000;          // The contract starts when a player gets this far from base
mission_baseGap = 2500;               // Nothing hostile spawns closer to base than this
mission_convoyDelay = 900;            // Seconds after departure that the convoy sets off
mission_reinforceDelay = 180;         // Seconds after first contact that the first pickup arrives
mission_deliverRadius = 100;          // How close to base counts as back

private _srb = "synixe_factions_srb_militia_OPFOR_";
mission_classes = createHashMapFromArray [
    ["team4",  [_srb + "TeamLeader", _srb + "Rifleman", _srb + "Autorifleman", _srb + "Rifleman"]],
    ["team6",  [_srb + "TeamLeader", _srb + "Rifleman", _srb + "Rifleman", _srb + "Autorifleman", _srb + "Marksman", _srb + "Medic"]],
    ["squad8", [_srb + "SquadLeader", _srb + "TeamLeader", _srb + "Rifleman", _srb + "Rifleman", _srb + "Autorifleman", _srb + "Machinegunner", _srb + "RiflemanMAT", _srb + "Medic"]],
    ["driver", _srb + "Rifleman"],
    ["gunner", _srb + "Rifleman"],
    // The faction has no vehicles of its own, so generic ones are crewed with its men.
    // The convoy's technical is the only armed vehicle in the mission.
    ["technical", "synixe_factions_Offroad_HMG"],
    ["pickup", "synixe_factions_Offroad_Covered"],
    ["van", "synixe_factions_Van_Cargo"],
    ["hostage", "synixe_factions_civilians_Citizen_Polo_Pants_Ngabiri"]
];

// ------------------------------------------------------------------
// State
// ------------------------------------------------------------------
mission_groups = [];
mission_convoy = grpNull;
mission_escort = grpNull;
mission_vanGroup = grpNull;
mission_van = objNull;
mission_lead = objNull;
mission_hostage = objNull;
mission_convoyVehicles = [];
mission_convoyUnits = [];
mission_contact = false;
mission_contactPos = [0, 0, 0];
mission_convoyArrived = false;
mission_vanStopped = false;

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
// The two towns: 4 to 12 km from base, 3 to 7 km apart
// ------------------------------------------------------------------
mission_fnc_isTown = {
    params ["_loc", "_minBase"];
    private _pos = locationPosition _loc;
    text _loc != ""
    && {_pos distance2D mission_basePos > _minBase}
    && {count ((nearestObjects [_pos, ["House"], 200]) select { count (_x buildingPos -1) >= 2 }) >= 4}
};

private _towns = (nearestLocations [mission_basePos, ["NameCityCapital", "NameCity", "NameVillage"], 16000]) select {
    [_x, 4000] call mission_fnc_isTown && {locationPosition _x distance2D mission_basePos < 12000}
};
private _pairs = [];
{
    private _a = _x;
    {
        private _d = locationPosition _a distance2D locationPosition _x;
        if (_d > 3000 && {_d < 7000}) then { _pairs pushBack [_a, _x] };
    } forEach (_towns - [_a]);
} forEach _towns;
if (_pairs isEqualTo []) then {
    ["No town pair 3-7 km apart, using the two furthest towns over 2 km from base"] call mission_fnc_log;
    _towns = (nearestLocations [mission_basePos, ["NameCityCapital", "NameCity", "NameVillage"], 16000]) select { [_x, 2000] call mission_fnc_isTown };
    _pairs = [[_towns # 0, _towns select (count _towns - 1)]];
};
(selectRandom _pairs) params ["_startTown", "_endTown"];
mission_startPos = ([locationPosition _startTown, 300] call mission_fnc_nearestRoad) # 0;
mission_endPos = ([locationPosition _endTown, 300] call mission_fnc_nearestRoad) # 0;

[format [
    "Convoy from %1 (%2) to %3 (%4), %5 m apart",
    text _startTown, mapGridPosition mission_startPos,
    text _endTown, mapGridPosition mission_endPos,
    round (mission_startPos distance2D mission_endPos)
]] call mission_fnc_log;

// ------------------------------------------------------------------
// Briefing markers (present from the start)
// ------------------------------------------------------------------
{
    _x params ["_name", "_pos", "_type", "_text"];
    private _marker = createMarker [_name, _pos];
    _marker setMarkerTypeLocal _type;
    _marker setMarkerColorLocal "ColorOPFOR";
    _marker setMarkerText _text;
} forEach [
    ["mission_convoy_start", mission_startPos, "mil_start", "Convoy start"],
    ["mission_convoy_end", mission_endPos, "mil_end", "Convoy destination"]
];

// ------------------------------------------------------------------
// Spawning
// ------------------------------------------------------------------
mission_fnc_spawnAll = {
    // The convoy waits on the road out of the start town, facing the destination
    ([mission_startPos, 300] call mission_fnc_nearestRoad) params ["_roadPos", "_road"];
    private _dir = [_road] call mission_fnc_roadDir;
    private _toEnd = _roadPos getDir mission_endPos;
    if (abs ((_dir - _toEnd + 540) % 360 - 180) > 90) then { _dir = _dir + 180 };
    private _slots = [0, 25, 50] apply { _roadPos getPos [_x, _dir + 180] };

    ([mission_classes get "pickup", _slots # 0, _dir, [mission_classes get "driver"]] call mission_fnc_spawnVehicle) params ["_lead", "_leadGroup"];
    ([mission_classes get "van", _slots # 1, _dir, [mission_classes get "driver"]] call mission_fnc_spawnVehicle) params ["_van", "_vanGroup"];
    ([mission_classes get "technical", _slots # 2, _dir, [mission_classes get "driver", mission_classes get "gunner"]] call mission_fnc_spawnVehicle) params ["_tech", "_techGroup"];
    mission_lead = _lead;
    mission_van = _van;
    mission_convoyVehicles = [_lead, _van, _tech];
    mission_convoy = _leadGroup;
    (units _vanGroup + units _techGroup) joinSilent mission_convoy;
    mission_convoy setFormation "COLUMN";
    mission_convoy setBehaviour "SAFE";
    mission_convoy setSpeedMode "LIMITED";

    // A guard rides in the van
    private _guard = mission_convoy createUnit [mission_classes get "driver", _slots # 1, [], 3, "NONE"];
    _guard moveInCargo _van;
    [[_guard]] call mission_fnc_zeus;

    // Ibrahim Sow, tied up in the back of the van
    private _hostageGroup = createGroup [civilian, true];
    mission_hostage = _hostageGroup createUnit [mission_classes get "hostage", _slots # 1, [], 3, "NONE"];
    [mission_hostage, "Ibrahim Sow"] call mission_fnc_setName;
    removeAllWeapons mission_hostage;
    mission_hostage allowFleeing 0;
    mission_hostage moveInCargo _van;
    if (isNull objectParent mission_hostage) then {
        ["Ibrahim Sow did not fit in the van, standing him next to it"] call mission_fnc_log;
        mission_hostage setPosATL (_van getRelPos [5, 90]);
        mission_hostage disableAI "PATH";
    };
    [{
        ["ace_captives_setHandcuffed", [_this, true], _this] call CBA_fnc_targetEvent;
    }, mission_hostage, 1] call CBA_fnc_waitAndExecute;
    mission_hostage addMPEventHandler ["MPKilled", {
        if (!isServer) exitWith {};
        ["Ibrahim Sow was killed"] call mission_fnc_log;
    }];
    [[mission_hostage]] call mission_fnc_zeus;

    // Fighters in the back of the lead pickup
    mission_escort = [_slots # 0, mission_classes get "team4"] call mission_fnc_spawnGroup;
    [_lead, mission_escort] call mission_fnc_loadCargo;

    mission_convoyUnits = units mission_convoy + units mission_escort;

    _van addMPEventHandler ["MPKilled", {
        if (!isServer) exitWith {};
        ["The van was destroyed"] call mission_fnc_log;
    }];

    // Fighters holding both towns
    private _startGuard = [mission_startPos, mission_classes get "team6"] call mission_fnc_spawnGroup;
    [_startGuard, mission_startPos, 150, [], true] call lambs_wp_fnc_taskGarrison;
    private _endGarrison = [mission_endPos, mission_classes get "squad8"] call mission_fnc_spawnGroup;
    [_endGarrison, mission_endPos, 150, [], true] call lambs_wp_fnc_taskGarrison;
    private _endPatrol = [mission_endPos getPos [100, random 360], mission_classes get "team4"] call mission_fnc_spawnGroup;
    [_endPatrol, mission_endPos, 300, 5, [], true, true, false] call lambs_wp_fnc_taskPatrol;

    [format ["Convoy waiting at %1, leaving in %2 s", mapGridPosition _roadPos, mission_convoyDelay]] call mission_fnc_log;
    [{ call mission_fnc_convoyGo }, [], mission_convoyDelay] call CBA_fnc_waitAndExecute;

    call mission_fnc_startLoops;
};

mission_fnc_convoyGo = {
    if (mission_contact) exitWith { ["Convoy did not set off, it was already attacked"] call mission_fnc_log };
    private _wp = mission_convoy addWaypoint [mission_endPos, 0];
    _wp setWaypointType "MOVE";
    _wp setWaypointCompletionRadius 30;
    _wp setWaypointStatements ["true", "if (local this) then { call mission_fnc_convoyArrived; };"];
    ["Convoy set off"] call mission_fnc_log;
};

// Unopposed: everyone gets out and holds the destination, the van is parked there
mission_fnc_convoyArrived = {
    if (mission_contact || {mission_convoyArrived}) exitWith {};
    mission_convoyArrived = true;
    ["Convoy reached its destination"] call mission_fnc_log;
    {
        private _group = _x;
        { unassignVehicle _x } forEach units _group;
        { _group leaveVehicle _x } forEach mission_convoyVehicles;
        [{
            params ["_group"];
            [_group, mission_endPos, 120, [], false] call lambs_wp_fnc_taskGarrison;
        }, [_group], 5] call CBA_fnc_waitAndExecute;
    } forEach [mission_escort, mission_convoy];
};

// ------------------------------------------------------------------
// Ambush: the escort fights, the van runs, pickups come
// ------------------------------------------------------------------
mission_fnc_contact = {
    if (mission_contact) exitWith {};
    mission_contact = true;
    [format ["First contact at %1, mission time %2", mapGridPosition mission_contactPos, round CBA_missionTime]] call mission_fnc_log;

    if (!mission_convoyArrived) then {
        // The van keeps going for the destination with its driver and guard
        if (alive mission_van && {canMove mission_van} && {alive driver mission_van}) then {
            private _vanCrew = (crew mission_van) select { alive _x && {group _x == mission_convoy} };
            mission_vanGroup = createGroup [east, true];
            _vanCrew joinSilent mission_vanGroup;
            mission_groups pushBack mission_vanGroup;
            mission_vanGroup setBehaviour "CARELESS";
            mission_vanGroup setSpeedMode "FULL";
            private _wp = mission_vanGroup addWaypoint [mission_endPos, 0];
            _wp setWaypointCompletionRadius 30;
            _wp setWaypointStatements ["true", "if (local this) then { call mission_fnc_vanStop; };"];
            ["The van is running for the destination"] call mission_fnc_log;
        };

        // The escort gets out and fights, the technical goes after the team
        if (units mission_escort findIf {alive _x} != -1) then {
            { unassignVehicle _x } forEach units mission_escort;
            mission_escort leaveVehicle mission_lead;
            [{
                [_this, mission_contactPos, 600] call mission_fnc_hunt;
            }, mission_escort, 4] call CBA_fnc_waitAndExecute;
        };
        if (units mission_convoy findIf {alive _x} != -1) then {
            [mission_convoy, mission_contactPos, 600] call mission_fnc_hunt;
        };
    };

    // Pickups from the destination town, then from further away
    [{
        private _drop = ([mission_contactPos getPos [350, mission_contactPos getDir mission_endPos], 400] call mission_fnc_nearestRoad) # 0;
        [mission_classes get "pickup", mission_classes get "team4", _drop, "Pickup 1", 1200, 2000] call mission_fnc_driveIn;
    }, [], mission_reinforceDelay] call CBA_fnc_waitAndExecute;
    [{
        private _drop = ([mission_contactPos getPos [350, random 360], 400] call mission_fnc_nearestRoad) # 0;
        [mission_classes get "pickup", mission_classes get "team4", _drop, "Pickup 2", 1500, 2500] call mission_fnc_driveIn;
    }, [], mission_reinforceDelay + 120] call CBA_fnc_waitAndExecute;
};

// The van has stopped (disabled, driver dead, or at the destination): its crew defend it
mission_fnc_vanStop = {
    if (mission_vanStopped || {isNull mission_vanGroup}) exitWith {};
    mission_vanStopped = true;
    [format ["The van stopped at %1", mapGridPosition mission_van]] call mission_fnc_log;
    { unassignVehicle _x } forEach units mission_vanGroup;
    mission_vanGroup leaveVehicle mission_van;
    [{
        if (units mission_vanGroup findIf {alive _x} == -1) exitWith {};
        mission_vanGroup setBehaviour "COMBAT";
        [mission_vanGroup, getPosATL mission_van, 40] call lambs_wp_fnc_taskDefend;
    }, [], 4] call CBA_fnc_waitAndExecute;
};

mission_fnc_dismounted = {
    params ["_group"];
    [_group, mission_contactPos, 800] call mission_fnc_hunt;
};

// ------------------------------------------------------------------
// Loops
// ------------------------------------------------------------------
mission_fnc_startLoops = {
    // Contact: anyone fighting, or the convoy hit
    [{
        params ["", "_handle"];
        if (mission_contact) exitWith { [_handle] call CBA_fnc_removePerFrameHandler };
        private _hit = (mission_convoyVehicles findIf { !alive _x || {damage _x > 0.2} || {!canMove _x} } != -1)
            || {mission_convoyUnits findIf { !alive _x } != -1};
        private _fighting = mission_groups findIf {
            !isNull _x && {!isNull leader _x} && {alive leader _x} && {behaviour leader _x == "COMBAT"}
        };
        if (_hit || {_fighting != -1}) then {
            mission_contactPos = if (_fighting != -1) then { getPosATL leader (mission_groups # _fighting) } else { getPosATL mission_van };
            call mission_fnc_contact;
        };
    }, 1] call CBA_fnc_addPerFrameHandler;

    // The running van stops when it can't go on
    [{
        params ["", "_handle"];
        if (mission_vanStopped) exitWith { [_handle] call CBA_fnc_removePerFrameHandler };
        if (isNull mission_vanGroup) exitWith {};
        if (!alive mission_van || {!canMove mission_van} || {!alive driver mission_van} || {fuel mission_van == 0}) then {
            call mission_fnc_vanStop;
        };
    }, 1] call CBA_fnc_addPerFrameHandler;

    // Debug: the van and Ibrahim Sow back at base
    [{
        params ["", "_handle"];
        private _vanBack = alive mission_van && {mission_van distance2D mission_basePos < mission_deliverRadius};
        private _hostageBack = alive mission_hostage && {mission_hostage distance2D mission_basePos < mission_deliverRadius};
        if (_vanBack && {!(missionNamespace getVariable ["mission_vanLogged", false])}) then {
            mission_vanLogged = true;
            ["The van is back at base"] call mission_fnc_log;
        };
        if (_hostageBack && {!(missionNamespace getVariable ["mission_hostageLogged", false])}) then {
            mission_hostageLogged = true;
            ["Ibrahim Sow is back at base"] call mission_fnc_log;
        };
        if (_vanBack && {_hostageBack}) then { [_handle] call CBA_fnc_removePerFrameHandler };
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
