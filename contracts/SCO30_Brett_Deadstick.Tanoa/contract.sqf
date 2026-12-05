// Deadstick - server side contract logic
// A Virelian Coast Guard patrol plane came down in the Tanoa jungle before dawn. A small team
// (4 to 6 players) has to reach the wreck before Syndikat, copy the data from the analyst's
// laptop, wipe it and get out. Bringing back the crew's bodies is a secondary.
//
// The crash site is picked at mission start: in jungle, away from roads and houses, with
// land between it and base. The wreck, the smoke above it, the dead crew and the laptop exist
// from the start (the smoke is what players and Syndikat both follow).
// Syndikat search parties spawn when a player leaves base and walk towards the wreck. The
// first to arrive holds the wreck and the rest search the jungle around it. Once there is
// shooting, every searching group hunts the team and pickups bring more fighters.
// Players get no scripted information.
//
// Approved mechanics (see AGENTS.md): intel laptop through synixe_missions_fnc_computerUpload,
// and an action (synixe_missions_fnc_action) to wipe it afterwards. Both are set up in init.sqf.

if (!isServer) exitWith {};

// ------------------------------------------------------------------
// Settings
// ------------------------------------------------------------------
mission_basePos = [5431, 4305, 0];  // Synixe staging area, where the player slots are
mission_departRadius = 700;         // Syndikat sets out when a player gets this far from base
mission_siteMin = 2500;             // The wreck is between these distances from base
mission_siteMax = 4500;
mission_areaRadius = 400;           // Search area marker, the wreck is somewhere inside it
mission_searchMin = 1500;           // Search parties start between these distances from the wreck
mission_searchMax = 2200;
mission_pickupDelay = 480;          // Seconds after departure that a pickup of fighters sets off
mission_reinforceDelay = 120;       // Seconds after first contact that two more pickups set off
mission_huntRadius = 800;           // Syndikat hunts the team this far around the wreck

private _m = "synixe_factions_syndikat_militia_";      // Bandits, the search parties
private _a = "synixe_factions_syndikat_army_combat_";  // Paramilitary, sent in by pickup
mission_classes = createHashMapFromArray [
    ["search", [_m + "TeamLeader", _m + "Rifleman", _m + "Rifleman", _m + "Autorifleman", _m + "Marksman", _m + "Medic"]],
    ["team4", [_a + "TeamLeader", _a + "Rifleman", _a + "Autorifleman", _a + "Rifleman"]],
    // Unarmed: the pickups are the only enemy vehicles in the mission
    ["pickup", _a + "Offroad_Covered"],
    ["plane", "C_Plane_Civil_01_F"],
    ["crew", "C_man_pilot_F"],
    ["laptop", "Land_Laptop_03_black_F"]
];

// ------------------------------------------------------------------
// State
// ------------------------------------------------------------------
mission_groups = [];      // Every Syndikat group, for contact checks
mission_holder = grpNull; // The group holding the wreck
mission_contact = false;

// ------------------------------------------------------------------
// Helpers
// ------------------------------------------------------------------
// Server RPT only, for debugging
mission_fnc_log = {
    params ["_text"];
    diag_log format ["[Deadstick] %1", _text];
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

// True if there is no water on a straight line between the two positions,
// so AI on foot can get from one to the other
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
// away from players and from base
mission_fnc_roadInRing = {
    params ["_center", "_min", "_max", ["_playerGap", 800], ["_dir", -1], ["_spread", 360]];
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
                && {_road distance2D mission_basePos > 1200}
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

// Searching: alert, but walking, not running
mission_fnc_setSearching = {
    params ["_group"];
    _group setBehaviour "AWARE";
    _group setSpeedMode "LIMITED";
    _group setCombatMode "YELLOW";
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

mission_fnc_hunt = {
    params ["_group"];
    _group = [_group] call lambs_wp_fnc_taskReset;
    _group setVariable ["lambs_danger_enableGroupReinforce", true, true];
    _group setBehaviour "AWARE";
    _group setSpeedMode "NORMAL";
    [_group, mission_huntRadius, 20, [], mission_sitePos, true, true, 0] spawn lambs_wp_fnc_taskHunt;
    _group
};

// ------------------------------------------------------------------
// The crash site: jungle, no roads or houses close by, flat enough for the wreck
// ------------------------------------------------------------------
mission_fnc_goodSite = {
    params ["_pos", "_strict"];
    !(surfaceIsWater _pos)
    && {(_pos nearRoads 150) isEqualTo []}
    && {(surfaceNormal _pos) # 2 > 0.92}
    && {(nearestObjects [_pos, ["House"], 200]) isEqualTo []}
    && {!_strict || {count (nearestTerrainObjects [_pos, ["TREE"], 40, false, true]) >= 12}}
    && {!_strict || {[mission_basePos, _pos] call mission_fnc_overland}}
};

mission_sitePos = [];
{
    private _strict = _x;
    for "_i" from 1 to 400 do {
        private _pos = mission_basePos getPos [mission_siteMin + random (mission_siteMax - mission_siteMin), random 360];
        if ([_pos, _strict] call mission_fnc_goodSite) exitWith { mission_sitePos = _pos };
    };
    if (mission_sitePos isNotEqualTo []) exitWith {};
    ["No jungle site found overland from base, relaxing the checks"] call mission_fnc_log;
} forEach [true, false];
if (mission_sitePos isEqualTo []) then {
    ["No site found, using any land in range"] call mission_fnc_log;
    for "_i" from 1 to 400 do {
        private _pos = mission_basePos getPos [mission_siteMin + random (mission_siteMax - mission_siteMin), random 360];
        if (!surfaceIsWater _pos) exitWith { mission_sitePos = _pos };
    };
};
mission_sitePos set [2, 0];

// The marked area is not centred on the wreck
mission_areaPos = mission_sitePos getPos [random (mission_areaRadius * 0.6), random 360];

[format [
    "Wreck at %1, %2 m from base, search area centred %3 m from the wreck",
    mapGridPosition mission_sitePos,
    round (mission_sitePos distance2D mission_basePos),
    round (mission_areaPos distance2D mission_sitePos)
]] call mission_fnc_log;

// ------------------------------------------------------------------
// Briefing markers (present from the start)
// ------------------------------------------------------------------
private _area = createMarker ["mission_search_area", mission_areaPos];
_area setMarkerShapeLocal "ELLIPSE";
_area setMarkerSizeLocal [mission_areaRadius, mission_areaRadius];
_area setMarkerBrushLocal "Border";
_area setMarkerColor "ColorOrange";
private _label = createMarker ["mission_search_label", mission_areaPos];
_label setMarkerTypeLocal "mil_unknown";
_label setMarkerColorLocal "ColorOrange";
_label setMarkerText "Search area";

// ------------------------------------------------------------------
// The wreck (objects only, so it exists from the start)
// ------------------------------------------------------------------
private _heading = random 360;

// A clearing where the plane hit, and a line of broken trees behind it where it came in
{
    _x hideObjectGlobal true;
} forEach (nearestTerrainObjects [mission_sitePos, ["TREE", "SMALL TREE", "BUSH"], 10, false, true]);
for "_d" from 15 to 75 step 15 do {
    {
        _x setDamage 1;
    } forEach (nearestTerrainObjects [mission_sitePos getPos [_d, _heading + 180], ["TREE", "SMALL TREE"], 6, false, true]);
};

mission_wreck = createVehicle [mission_classes get "plane", mission_sitePos, [], 0, "CAN_COLLIDE"];
mission_wreck setDir _heading;
mission_wreck setVectorUp (surfaceNormal mission_sitePos);
mission_wreck setDamage [1, false];
mission_wreck lock 2;

// The smoke is a local effect, each player creates it in init.sqf
publicVariable "mission_sitePos";

// The analyst's laptop, thrown clear of the wreck
private _laptopPos = mission_sitePos getPos [7, _heading + 70];
mission_laptop = createVehicle [mission_classes get "laptop", _laptopPos, [], 0, "CAN_COLLIDE"];
mission_laptop setDir random 360;
mission_laptop setPosATL [_laptopPos # 0, _laptopPos # 1, 0];
mission_laptop allowDamage false;
publicVariable "mission_laptop";

// The pilot, the observer and the analyst, named as in the briefing
private _crewGroup = createGroup [civilian, true];
mission_crew = [];
{
    private _body = _crewGroup createUnit [mission_classes get "crew", mission_sitePos getPos [4 + random 5, _heading + (_x # 0)], [], 0, "CAN_COLLIDE"];
    _body setDir random 360;
    [_body, _x # 1] call mission_fnc_setName;
    _body setDamage 1;
    mission_crew pushBack _body;
} forEach [[40, "Erik Sandvall"], [160, "Maren Holt"], [250, "Lukas Brenner"]];

[[mission_wreck, mission_laptop] + mission_crew] call mission_fnc_zeus;

["mission_wiped", {
    if (mission_laptop getVariable ["mission_wiped", false]) exitWith {};
    mission_laptop setVariable ["mission_wiped", true, true];
    [format ["Laptop wiped at mission time %1", round CBA_missionTime]] call mission_fnc_log;
}] call CBA_fnc_addEventHandler;

// ------------------------------------------------------------------
// Syndikat
// ------------------------------------------------------------------
mission_arriveStatement = "if (local this) then { [group this] call mission_fnc_searchArrived; };";

mission_fnc_walkToWreck = {
    params ["_group"];
    [_group] call mission_fnc_setSearching;
    private _wp = _group addWaypoint [mission_sitePos, 30];
    _wp setWaypointType "MOVE";
    _wp setWaypointCompletionRadius 40;
    _wp setWaypointStatements ["true", mission_arriveStatement];
};

// The first group at the wreck holds it, the rest search the jungle around it
mission_fnc_searchArrived = {
    params ["_group"];
    if (mission_contact) exitWith { [_group] call mission_fnc_hunt };
    if (isNull mission_holder || {units mission_holder findIf {alive _x} == -1}) then {
        mission_holder = _group;
        [_group, mission_sitePos, 40] call lambs_wp_fnc_taskDefend;
        [format ["%1 is holding the wreck", groupId _group]] call mission_fnc_log;
    } else {
        [_group, mission_sitePos, 300, 5, [], true, true, false] call lambs_wp_fnc_taskPatrol;
        [format ["%1 is searching around the wreck", groupId _group]] call mission_fnc_log;
    };
};

// Fighters dismounted from a pickup: walk in, or hunt if there is already shooting
mission_fnc_dismounted = {
    params ["_group"];
    if (mission_contact) then {
        [_group] call mission_fnc_hunt;
    } else {
        [_group] call mission_fnc_walkToWreck;
    };
};

// A pickup drives to the road nearest the wreck and drops its fighters there
mission_fnc_sendPickup = {
    params ["_label"];
    ([mission_sitePos, 2000, 3000] call mission_fnc_roadInRing) params ["_pos", "_road"];

    private _drops = (mission_sitePos nearRoads 900) select { [getPosATL _x, mission_sitePos] call mission_fnc_overland };
    private _dropPos = if (_drops isEqualTo []) then { mission_sitePos getPos [300, mission_sitePos getDir _pos] } else {
        getPosATL (([_drops, [], { _x distance2D mission_sitePos }, "ASCEND"] call BIS_fnc_sortBy) # 0)
    };

    private _veh = createVehicle [mission_classes get "pickup", _pos, [], 0, "NONE"];
    _veh setDir ([_road] call mission_fnc_roadDir);
    createVehicleCrew _veh;
    [[_veh] + crew _veh] call mission_fnc_zeus;
    if (isNull driver _veh) exitWith {
        [format ["%1 spawned without a driver", _label]] call mission_fnc_log;
    };
    private _crew = group driver _veh;
    mission_groups pushBack _crew;
    _crew setSpeedMode "FULL";
    _crew setBehaviour "SAFE";
    private _unload = _crew addWaypoint [_dropPos, 20];
    _unload setWaypointType "TR UNLOAD";

    private _cargo = [_pos, mission_classes get "team4"] call mission_fnc_spawnGroup;
    {
        _x moveInCargo _veh;
        if (isNull objectParent _x) then { deleteVehicle _x };
    } forEach units _cargo;
    private _getOut = _cargo addWaypoint [_dropPos, 20];
    _getOut setWaypointType "GETOUT";
    _getOut setWaypointStatements ["true", "if (local this) then { [group this] call mission_fnc_dismounted; };"];
    _unload synchronizeWaypoint [_getOut];

    [format ["%1 from %2, dropping at %3", _label, mapGridPosition _pos, mapGridPosition _dropPos]] call mission_fnc_log;
};

mission_fnc_spawnAll = {
    // Three search parties from different sides, walking towards the smoke
    private _firstDir = random 360;
    for "_i" from 0 to 2 do {
        ([mission_sitePos, mission_searchMin, mission_searchMax, 800, _firstDir + _i * 120, 90] call mission_fnc_roadInRing) params ["_pos"];
        private _group = [_pos, mission_classes get "search"] call mission_fnc_spawnGroup;
        [_group] call mission_fnc_walkToWreck;
        [format ["Search party %1 from %2, %3 m from the wreck", _i + 1, mapGridPosition _pos, round (_pos distance2D mission_sitePos)]] call mission_fnc_log;
    };

    [{ ["Pickup 1"] call mission_fnc_sendPickup }, [], mission_pickupDelay] call CBA_fnc_waitAndExecute;

    call mission_fnc_startLoops;
};

// First contact: everyone still searching goes after the team, the group at the wreck stays
// put, and two more pickups set off
mission_fnc_contact = {
    if (mission_contact) exitWith {};
    mission_contact = true;
    [format ["First contact at mission time %1", round CBA_missionTime]] call mission_fnc_log;

    {
        if (_x != mission_holder && {units _x findIf {alive _x && {isNull objectParent _x}} != -1}) then {
            [_x] call mission_fnc_hunt;
        };
    } forEach (+mission_groups);

    [{
        ["Pickup 2"] call mission_fnc_sendPickup;
        ["Pickup 3"] call mission_fnc_sendPickup;
    }, [], mission_reinforceDelay] call CBA_fnc_waitAndExecute;
};

// ------------------------------------------------------------------
// Loops
// ------------------------------------------------------------------
mission_fnc_startLoops = {
    [{
        params ["", "_handle"];
        if (mission_contact) exitWith { [_handle] call CBA_fnc_removePerFrameHandler };
        private _fighting = mission_groups findIf {
            !isNull leader _x && {alive leader _x} && {behaviour leader _x == "COMBAT"}
        } != -1;
        if (_fighting) then { call mission_fnc_contact };
    }, 2] call CBA_fnc_addPerFrameHandler;

    // Debug: note when the team gets back with the data
    [{
        params ["", "_handle"];
        if !(mission_laptop getVariable ["mission_uploaded", false]) exitWith {};
        private _players = call mission_fnc_players;
        if (_players isNotEqualTo [] && {_players findIf { _x distance2D mission_basePos > 150 } == -1}) then {
            [_handle] call CBA_fnc_removePerFrameHandler;
            [format [
                "Team back at base with the data at mission time %1, laptop wiped: %2, bodies at base: %3",
                round CBA_missionTime,
                mission_laptop getVariable ["mission_wiped", false],
                count ((mission_basePos nearObjects ["ACE_bodyBagObject", 150]) + (mission_crew select { _x distance2D mission_basePos < 150 }))
            ]] call mission_fnc_log;
        };
    }, 10] call CBA_fnc_addPerFrameHandler;
};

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
