// Carrier Pigeon - server side contract logic
// A small team (4 to 6 players) snatches a courier from a guarded house in Zargabad at
// night and brings him back to base, tied up.
//
// Approved mechanics (see AGENTS.md):
// - Quiet takedowns: guards are on SAFE, slow patrols with poor spotting until the alarm.
// - Lights out: floodlights in the yard run off a generator, which can be switched off
//   (ACE action, see init.sqf) or destroyed.
// - Base alarm siren: when any guard group goes into combat, a siren sounds from the
//   house, the guards start hunting and reinforcements come in on foot, then in unarmed
//   pickups and a truck.
//
// The house is picked at mission start from the map. Nothing hostile spawns until a
// player leaves base. Players get no scripted information.

if (!isServer) exitWith {};

// ------------------------------------------------------------------
// Settings
// ------------------------------------------------------------------
mission_basePos = [4998, 1918, 0];  // Synixe staging area, where the player slots are
mission_departRadius = 1000;        // Hostiles spawn when a player gets this far from base
mission_minHouseDistance = 1800;    // The house is at least this far from base
mission_surrenderRange = 5;         // The courier gives up when a player gets this close
mission_sirenSound = "A3\Sounds_F\sfx\alarm_independent.wss";
mission_sirenRepeats = 12;
mission_sirenInterval = 7;

private _ias = "synixe_factions_ikhwanassayf_militia_OPFOR_";
mission_classes = createHashMapFromArray [
    ["pair",   [_ias + "Rifleman", _ias + "Rifleman"]],
    ["team4",  [_ias + "TeamLeader", _ias + "Rifleman", _ias + "Autorifleman", _ias + "Rifleman"]],
    ["team6",  [_ias + "TeamLeader", _ias + "Rifleman", _ias + "Rifleman", _ias + "Autorifleman", _ias + "Marksman", _ias + "Medic"]],
    ["squad8", [_ias + "SquadLeader", _ias + "TeamLeader", _ias + "Rifleman", _ias + "Rifleman", _ias + "Autorifleman", _ias + "Machinegunner", _ias + "RiflemanMAT", _ias + "Medic"]],
    // Unarmed: the reinforcements are the only vehicles in the mission
    ["pickup", _ias + "Offroad_Covered"],
    ["truck", _ias + "LUT_TransportCovered"],
    ["courier", "synixe_factions_civilians_Citizen_Suit_Formal_Takistan"],
    ["light", "Land_PortableLight_02_quad_yellow_F"],
    ["generator", "Land_PowerGenerator_F"]
];

// ------------------------------------------------------------------
// State
// ------------------------------------------------------------------
mission_guardGroups = [];  // [group, kind]
mission_lights = [];
mission_lightsOn = true;
mission_alarm = false;
mission_reinforced = false;
mission_delivered = false;

// ------------------------------------------------------------------
// Helpers
// ------------------------------------------------------------------
// Server RPT only, for debugging
mission_fnc_log = {
    params ["_text"];
    diag_log format ["[CarrierPigeon] %1", _text];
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

// Road position between _min and _max metres from _center, away from players
mission_fnc_roadInRing = {
    params ["_center", "_min", "_max", ["_playerGap", 600]];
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

// Quiet: relaxed, slow and poor at spotting, so a careful approach can work
mission_fnc_setQuiet = {
    params ["_group"];
    _group setBehaviour "SAFE";
    _group setSpeedMode "LIMITED";
    {
        _x setSkill ["spotDistance", 0.25];
        _x setSkill ["spotTime", 0.3];
    } forEach units _group;
};

mission_fnc_setAlert = {
    params ["_group"];
    _group setBehaviour "AWARE";
    _group setSpeedMode "NORMAL";
    _group setCombatMode "YELLOW";
    {
        _x setSkill ["spotDistance", 0.7];
        _x setSkill ["spotTime", 0.7];
    } forEach units _group;
};

// Faction units must be created after CBA_missionTime > 1, see AGENTS.md
mission_fnc_spawnGroup = {
    params ["_pos", "_classes", ["_side", east]];
    private _group = createGroup [_side, true];
    {
        _group createUnit [_x, _pos, [], 3, "NONE"];
    } forEach _classes;
    _group setCombatMode "YELLOW";
    _group setVariable ["lambs_danger_enableGroupReinforce", true, true];
    [units _group] call mission_fnc_zeus;
    _group
};

mission_fnc_addGuard = {
    params ["_group", "_kind"];
    [_group] call mission_fnc_setQuiet;
    mission_guardGroups pushBack [_group, _kind];
};

// ------------------------------------------------------------------
// The courier's house: a large house in Zargabad with walls around it
// ------------------------------------------------------------------
private _cities = (nearestLocations [mission_basePos, ["NameCityCapital", "NameCity"], 10000]) select { text _x == "Zargabad" };
if (_cities isEqualTo []) then {
    _cities = nearestLocations [mission_basePos, ["NameCityCapital", "NameCity"], 10000];
};
mission_cityPos = if (_cities isEqualTo []) then { mission_basePos getPos [2500, 0] } else { locationPosition (_cities # 0) };
mission_cityPos set [2, 0];

private _houses = (nearestObjects [mission_cityPos, ["House"], 900]) select {
    count (_x buildingPos -1) >= 6
    && {_x distance2D mission_basePos > mission_minHouseDistance}
    && {alive _x}
};
private _walled = _houses select { count (nearestTerrainObjects [_x, ["WALL"], 20, false]) >= 4 };
mission_house = selectRandom ([_houses, _walled] select (_walled isNotEqualTo []));
if (isNil "mission_house") then {
    ["No suitable house found, using the largest building near the city"] call mission_fnc_log;
    mission_house = (nearestObjects [mission_cityPos, ["House"], 900]) # 0;
};
mission_housePos = getPosATL mission_house;
mission_housePos set [2, 0];

// ------------------------------------------------------------------
// Briefing markers (present from the start)
// ------------------------------------------------------------------
private _area = createMarker ["mission_house_area", mission_housePos];
_area setMarkerShapeLocal "ELLIPSE";
_area setMarkerSizeLocal [60, 60];
_area setMarkerBrushLocal "Border";
_area setMarkerColor "ColorOPFOR";
private _label = createMarker ["mission_house", mission_housePos];
_label setMarkerTypeLocal "mil_objective";
_label setMarkerColorLocal "ColorOPFOR";
_label setMarkerText "Courier's house";

[format ["House %1 at %2, %3 m from base", typeOf mission_house, mapGridPosition mission_house, round (mission_house distance2D mission_basePos)]] call mission_fnc_log;

// ------------------------------------------------------------------
// Yard lights and their generator (objects only, so they exist from the start)
// ------------------------------------------------------------------
private _bbox = boundingBoxReal mission_house;
mission_houseRadius = ((_bbox # 1) # 0) max ((_bbox # 1) # 1);
{
    private _pos = mission_housePos getPos [mission_houseRadius + 4, getDir mission_house + _x];
    private _light = createVehicle [mission_classes get "light", _pos, [], 0, "NONE"];
    _light setDir (_pos getDir mission_housePos);
    mission_lights pushBack _light;
} forEach [45, 165, 285];

mission_generator = createVehicle [mission_classes get "generator", mission_housePos getPos [mission_houseRadius + 6, getDir mission_house + 225], [], 0, "NONE"];
mission_generator setDir random 360;
mission_generator addEventHandler ["Killed", {
    ["Generator destroyed"] call mission_fnc_log;
    call mission_fnc_lightsOut;
}];
publicVariable "mission_generator";
[mission_lights + [mission_generator]] call mission_fnc_zeus;

mission_fnc_lightsOut = {
    if (!mission_lightsOn) exitWith {};
    mission_lightsOn = false;
    mission_generator setVariable ["mission_off", true, true];
    {
        [_x, "OFF"] remoteExec ["switchLight", 0, _x];
    } forEach mission_lights;
    ["Yard lights off"] call mission_fnc_log;
};

["mission_lightsOut", {
    params ["_player"];
    [format ["%1 switched off the generator", name _player]] call mission_fnc_log;
    call mission_fnc_lightsOut;
}] call CBA_fnc_addEventHandler;

// ------------------------------------------------------------------
// Spawning
// ------------------------------------------------------------------
mission_fnc_spawnAll = {
    // The courier, upstairs if the house has an upper floor
    private _positions = [mission_house buildingPos -1, [], { _x # 2 }, "DESCEND"] call BIS_fnc_sortBy;
    private _courierGroup = [mission_housePos, [mission_classes get "courier"], civilian] call mission_fnc_spawnGroup;
    mission_courier = leader _courierGroup;
    [mission_courier, "Omid Rahbar"] call mission_fnc_setName;
    mission_courier setPosATL (_positions # 0);
    mission_courier disableAI "PATH";
    mission_courier setUnitPos "MIDDLE";
    _courierGroup setBehaviour "CARELESS";
    mission_courier addEventHandler ["Killed", {
        ["The courier was killed"] call mission_fnc_log;
    }];
    publicVariable "mission_courier";

    // Bodyguards inside the house
    private _inside = [mission_housePos, mission_classes get "team4"] call mission_fnc_spawnGroup;
    [_inside, mission_housePos, 20, [], true] call lambs_wp_fnc_taskGarrison;
    [_inside, "inside"] call mission_fnc_addGuard;

    // Two pairs walking the yard
    for "_i" from 1 to 2 do {
        private _pos = mission_housePos getPos [mission_houseRadius + 3, random 360];
        private _pair = [_pos, mission_classes get "pair"] call mission_fnc_spawnGroup;
        [_pair, mission_housePos, mission_houseRadius + 15, 4, [], true, true, false] call lambs_wp_fnc_taskPatrol;
        [_pair, "yard"] call mission_fnc_addGuard;
    };

    // Post on the nearest street
    private _roads = mission_housePos nearRoads 80;
    private _postPos = if (_roads isEqualTo []) then { mission_housePos getPos [mission_houseRadius + 15, random 360] } else {
        getPosATL (([_roads, [], { _x distance2D mission_housePos }, "ASCEND"] call BIS_fnc_sortBy) # 0)
    };
    private _post = [_postPos, mission_classes get "team4"] call mission_fnc_spawnGroup;
    [_post, _postPos, 20] call lambs_wp_fnc_taskDefend;
    [_post, "post"] call mission_fnc_addGuard;

    // Two patrols in the streets around the house
    for "_i" from 1 to 2 do {
        private _pos = mission_housePos getPos [150 + random 100, random 360];
        private _patrol = [_pos, mission_classes get "team4"] call mission_fnc_spawnGroup;
        [_patrol, mission_housePos, 300, 5, [], true, true, false] call lambs_wp_fnc_taskPatrol;
        [_patrol, "street"] call mission_fnc_addGuard;
    };

    // A second house nearby where off-duty fighters sleep
    private _others = (nearestObjects [mission_housePos, ["House"], 280]) select {
        _x distance2D mission_housePos > 150 && {count (_x buildingPos -1) >= 3}
    };
    private _restPos = if (_others isEqualTo []) then { mission_housePos getPos [200, random 360] } else { getPosATL (selectRandom _others) };
    private _rest = [_restPos, mission_classes get "team6"] call mission_fnc_spawnGroup;
    [_rest, _restPos, 25, [], true] call lambs_wp_fnc_taskGarrison;
    [_rest, "resting"] call mission_fnc_addGuard;

    [format [
        "Spawned %1 Ikhwan as-Sayf fighters in %2 groups, courier at %3, resting group at %4",
        { side group _x == east } count allUnits,
        count mission_guardGroups,
        mapGridPosition mission_courier,
        mapGridPosition _restPos
    ]] call mission_fnc_log;

    call mission_fnc_startLoops;
};

// ------------------------------------------------------------------
// Alarm: siren, guards hunt, reinforcements drive in
// ------------------------------------------------------------------
mission_fnc_siren = {
    params ["_count"];
    if (_count <= 0) exitWith {};
    playSound3D [mission_sirenSound, objNull, false, AGLToASL mission_housePos vectorAdd [0, 0, 6], 5, 1, 1500];
    [mission_fnc_siren, [_count - 1], mission_sirenInterval] call CBA_fnc_waitAndExecute;
};

mission_fnc_raiseAlarm = {
    if (mission_alarm) exitWith {};
    mission_alarm = true;
    ["Alarm raised"] call mission_fnc_log;
    [mission_sirenRepeats] call mission_fnc_siren;

    private _hunt = [];
    {
        _x params ["_group", "_kind"];
        if (!isNull _group && {units _group isNotEqualTo []}) then {
            [_group] call mission_fnc_setAlert;
            // The bodyguards and the street post stay put, everyone else goes looking
            if (_kind in ["yard", "street", "resting"]) then { _hunt pushBack _group };
        };
    } forEach mission_guardGroups;
    {
        private _group = [_x] call lambs_wp_fnc_taskReset;
        _group setVariable ["lambs_danger_enableGroupReinforce", true, true];
        [_group] call mission_fnc_setAlert;
        [_group, 350, 15, [], mission_housePos, true, true, 0] spawn lambs_wp_fnc_taskHunt;
    } forEach _hunt;

    call mission_fnc_reinforce;
};

// Reinforcements come in three steps once the alarm goes:
// - straight away, two groups on foot from nearby streets
// - after a minute, two pickups with four fighters each
// - after three minutes, a covered truck with twelve fighters
mission_huntStatement = "if (local this) then { [group this, 400, 15, [], [], true, true, 0] spawn lambs_wp_fnc_taskHunt; };";

mission_fnc_driveIn = {
    params ["_class", "_cargoGroups", "_label"];
    ([mission_housePos, 1200, 2000] call mission_fnc_roadInRing) params ["_pos", "_road"];
    private _veh = createVehicle [_class, _pos, [], 0, "NONE"];
    _veh setDir ([_road] call mission_fnc_roadDir);
    createVehicleCrew _veh;
    [[_veh] + crew _veh] call mission_fnc_zeus;
    if (isNull driver _veh) exitWith {
        [format ["%1 spawned without a driver", _label]] call mission_fnc_log;
    };
    private _dropPos = mission_housePos getPos [150 + random 50, (mission_housePos getDir _pos) + (random 60) - 30];
    private _crew = group driver _veh;
    _crew setSpeedMode "FULL";
    private _unload = _crew addWaypoint [_dropPos, 30];
    _unload setWaypointType "TR UNLOAD";
    {
        private _cargo = [_pos, _x] call mission_fnc_spawnGroup;
        {
            _x moveInCargo _veh;
            if (isNull objectParent _x) then { deleteVehicle _x };
        } forEach units _cargo;
        [_cargo] call mission_fnc_setAlert;
        private _getOut = _cargo addWaypoint [_dropPos, 30];
        _getOut setWaypointType "GETOUT";
        _getOut setWaypointStatements ["true", mission_huntStatement];
        _unload synchronizeWaypoint [_getOut];
    } forEach _cargoGroups;
    [format ["%1 from %2", _label, mapGridPosition _pos]] call mission_fnc_log;
};

mission_fnc_reinforce = {
    if (mission_reinforced) exitWith {};
    mission_reinforced = true;

    // On foot from the streets nearby, out of sight of the team
    for "_i" from 1 to 2 do {
        ([mission_housePos, 400, 650, 300] call mission_fnc_roadInRing) params ["_pos"];
        private _group = [_pos, mission_classes get "team6"] call mission_fnc_spawnGroup;
        [_group] call mission_fnc_setAlert;
        [_group, 400, 15, [], mission_housePos, true, true, 0] spawn lambs_wp_fnc_taskHunt;
        [format ["Foot reinforcements %1 from %2", _i, mapGridPosition _pos]] call mission_fnc_log;
    };

    [{
        for "_i" from 1 to 2 do {
            [mission_classes get "pickup", [mission_classes get "team4"], format ["Reinforcement pickup %1", _i]] call mission_fnc_driveIn;
        };
    }, [], 60] call CBA_fnc_waitAndExecute;

    [{
        [mission_classes get "truck", [mission_classes get "squad8", mission_classes get "team4"], "Reinforcement truck"] call mission_fnc_driveIn;
    }, [], 180] call CBA_fnc_waitAndExecute;
};

// ------------------------------------------------------------------
// Loops
// ------------------------------------------------------------------
mission_fnc_startLoops = {
    [{
        if (!mission_alarm) then {
            private _fighting = mission_guardGroups findIf {
                _x params ["_group"];
                !isNull leader _group && {alive leader _group} && {behaviour leader _group == "COMBAT"}
            } != -1;
            if (_fighting) then { call mission_fnc_raiseAlarm };
        };

        if (!alive mission_courier || {mission_delivered}) exitWith {};

        // An unarmed man cornered by armed men gives up, and can then be tied up with ACE
        private _handcuffed = mission_courier getVariable ["ace_captives_isHandcuffed", false];
        if (!_handcuffed && {!(mission_courier getVariable ["ace_captives_isSurrendering", false])}) then {
            if ((call mission_fnc_players) findIf { _x distance mission_courier < mission_surrenderRange } != -1) then {
                ["ace_captives_setSurrendered", [mission_courier, true], mission_courier] call CBA_fnc_targetEvent;
                ["The courier surrendered"] call mission_fnc_log;
            };
        };

        if (_handcuffed && {mission_courier distance2D mission_basePos < 100}) then {
            mission_delivered = true;
            ["The courier was brought back to base"] call mission_fnc_log;
        };
    }, 1] call CBA_fnc_addPerFrameHandler;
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
