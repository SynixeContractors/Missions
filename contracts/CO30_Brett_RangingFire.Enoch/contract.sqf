// Ranging Fire - server side contract logic
// The Sons of the Coming Dawn have stolen four rocket launcher trucks and hidden them
// at camps in the forest. Every so often a launcher fires a ranging salvo at a field
// outside the target town, which gives away where it is. Each camp has a laptop that
// shows the other sites once downloaded, and IEDs on the roads in.
//
// The town, field and camps are picked at mission start from the map. Nothing hostile
// spawns until a player leaves base (see AGENTS.md). Players get no scripted information.

if (!isServer) exitWith {};

// ------------------------------------------------------------------
// Settings
// ------------------------------------------------------------------
mission_basePos = [1031, 11408, 0];  // Synixe staging area, where the player slots are
mission_departRadius = 1000;         // The contract starts when a player gets this far from base
mission_siteCount = 4;
mission_firstSalvo = 10 * 60;        // After leaving base
mission_salvoInterval = 15 * 60;
mission_salvoRounds = 4;
mission_iedsPerSite = 2;
mission_qrfMax = 2;                  // Reinforcement waves, one per alerted camp

private _cd = "synixe_factions_comingdawn_militia_OPFOR_";
mission_classes = createHashMapFromArray [
    ["team4",  [_cd + "TeamLeader", _cd + "Rifleman", _cd + "Autorifleman", _cd + "Rifleman"]],
    ["team6",  [_cd + "TeamLeader", _cd + "Rifleman", _cd + "Rifleman", _cd + "Autorifleman", _cd + "Marksman", _cd + "Medic"]],
    ["squad8", [_cd + "SquadLeader", _cd + "TeamLeader", _cd + "Rifleman", _cd + "Rifleman", _cd + "Autorifleman", _cd + "Machinegunner", _cd + "RiflemanMAT", _cd + "Medic"]],
    ["launchers", [_cd + "Ram_MRL", _cd + "LUT_MRL", _cd + "Ram_MRL", _cd + "LUT_MRL"]],
    ["technical", _cd + "Offroad_HMG"],
    ["armoured", _cd + "Offroad_Armored_HMG"],
    ["truck", _cd + "LUT_TransportCovered"],
    ["ieds", ["IEDLandSmall_F", "IEDLandSmall_F", "IEDLandBig_F"]]
];

// ------------------------------------------------------------------
// State
// ------------------------------------------------------------------
mission_departTime = -1;
mission_hostileGroups = [];  // [group, site index, kind]
mission_launchers = [];      // published once spawned
mission_laptops = [];        // [laptop, site index], published once spawned
mission_alarms = [];
mission_qrfCount = 0;
mission_salvoCount = 0;

// ------------------------------------------------------------------
// Helpers
// ------------------------------------------------------------------
// Server RPT only, for debugging
mission_fnc_log = {
    params ["_text"];
    diag_log format ["[RangingFire] %1", _text];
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

mission_fnc_spawnVehicle = {
    params ["_class", "_pos", "_road", ["_crew", true]];
    private _veh = createVehicle [_class, _pos, [], 0, "NONE"];
    _veh setDir ([_road] call mission_fnc_roadDir);
    if (_crew) then {
        createVehicleCrew _veh;
        if (isNull driver _veh && {isNull gunner _veh}) exitWith {};
        private _group = group ((crew _veh) # 0);
        _group setVariable ["lambs_danger_enableGroupReinforce", true, true];
        [crew _veh] call mission_fnc_zeus;
    };
    [[_veh]] call mission_fnc_zeus;
    _veh
};

mission_fnc_addHostile = {
    params ["_group", "_site", "_kind"];
    mission_hostileGroups pushBack [_group, _site, _kind];
};

mission_fnc_ableUnits = {
    params ["_units"];
    _units select {
        alive _x
        && {lifeState _x in ["HEALTHY", "INJURED"]}
        && {!captive _x}
    }
};

// ------------------------------------------------------------------
// Target town and the field the launchers range on, 4 to 9 km from base
// ------------------------------------------------------------------
private _towns = (nearestLocations [mission_basePos, ["NameCity", "NameVillage"], 15000]) select {
    private _d = (locationPosition _x) distance2D mission_basePos;
    text _x != "" && {_d > 4000} && {_d < 9000}
    && {count (nearestObjects [locationPosition _x, ["House"], 300]) > 15}
};
if (_towns isEqualTo []) then {
    diag_log "[RangingFire] No town found 4-9 km from base, using the nearest town over 4 km";
    _towns = (nearestLocations [mission_basePos, ["NameCity", "NameVillage"], 15000]) select {
        (locationPosition _x) distance2D mission_basePos > 4000
    };
};
mission_town = selectRandom _towns;
mission_townPos = locationPosition mission_town;
mission_townPos set [2, 0];

// Open ground 500 to 900 m outside the town, nothing built within 200 m
mission_fieldPos = [];
for "_i" from 1 to 80 do {
    if (mission_fieldPos isNotEqualTo []) exitWith {};
    private _probe = mission_townPos getPos [500 + random 400, random 360];
    if (
        !surfaceIsWater _probe
        && {(nearestObjects [_probe, ["House"], 200]) isEqualTo []}
        && {(nearestTerrainObjects [_probe, ["TREE", "BUSH"], 40, false]) isEqualTo []}
    ) then {
        mission_fieldPos = _probe;
    };
};
if (mission_fieldPos isEqualTo []) then {
    mission_fieldPos = mission_townPos getPos [700, mission_townPos getDir mission_basePos];
};

// ------------------------------------------------------------------
// Launcher sites: forest next to a road, 3 to 6 km from the field, 1.5 km apart,
// and at least 2.5 km from base
// ------------------------------------------------------------------
private _forest = selectBestPlaces [mission_townPos, 7000, "forest - houses", 60, 200];
private _candidates = [];
{
    _x params ["_p"];
    _p set [2, 0];
    private _dField = _p distance2D mission_fieldPos;
    if (_dField > 3000 && {_dField < 6000} && {_p distance2D mission_basePos > 2500} && {!surfaceIsWater _p}) then {
        private _roads = _p nearRoads 120;
        if (_roads isNotEqualTo []) then {
            _candidates pushBack [_p, _roads # 0];
        };
    };
} forEach _forest;
_candidates = _candidates call BIS_fnc_arrayShuffle;

mission_sites = [];  // [camp position, access road]
{
    if (count mission_sites >= mission_siteCount) exitWith {};
    _x params ["_p"];
    if ((mission_sites findIf { (_x # 0) distance2D _p < 1500 }) == -1) then {
        mission_sites pushBack _x;
    };
} forEach _candidates;
if (count mission_sites < mission_siteCount) then {
    [format ["Only found %1 launcher sites", count mission_sites]] call mission_fnc_log;
};
mission_alarms = mission_sites apply { false };
mission_siteGrids = mission_sites apply { mapGridPosition (_x # 0) };
publicVariable "mission_siteGrids";

// ------------------------------------------------------------------
// Briefing markers (present from the start)
// ------------------------------------------------------------------
private _townMarker = createMarker ["mission_town", mission_townPos];
_townMarker setMarkerTypeLocal "mil_warning";
_townMarker setMarkerColorLocal "ColorOPFOR";
_townMarker setMarkerText format ["Target: %1", text mission_town];

private _fieldMarker = createMarker ["mission_field", mission_fieldPos];
_fieldMarker setMarkerShapeLocal "ELLIPSE";
_fieldMarker setMarkerSizeLocal [200, 200];
_fieldMarker setMarkerBrushLocal "FDiagonal";
_fieldMarker setMarkerColor "ColorOPFOR";

if (mission_sites isNotEqualTo []) then {
    private _centroid = [0, 0, 0];
    { _centroid = _centroid vectorAdd ((_x # 0) vectorMultiply (1 / count mission_sites)) } forEach mission_sites;
    private _radius = 0;
    { _radius = _radius max ((_x # 0) distance2D _centroid) } forEach mission_sites;
    // Offset the circle so the sites are not at its centre
    private _center = _centroid getPos [random (_radius * 0.3), random 360];
    private _area = createMarker ["mission_search_area", _center];
    _area setMarkerShapeLocal "ELLIPSE";
    _area setMarkerSizeLocal [_radius * 1.3 + 800, _radius * 1.3 + 800];
    _area setMarkerBrushLocal "Border";
    _area setMarkerColor "ColorOPFOR";
    private _label = createMarker ["mission_search_label", _center];
    _label setMarkerTypeLocal "mil_unknown";
    _label setMarkerColorLocal "ColorOPFOR";
    _label setMarkerText "Suspected launcher area";
};

[format [
    "Target %1, field at %2, sites at %3",
    text mission_town, mapGridPosition mission_fieldPos, mission_siteGrids joinString ", "
]] call mission_fnc_log;

// ------------------------------------------------------------------
// Spawning
// ------------------------------------------------------------------
mission_fnc_spawnSite = {
    params ["_index"];
    (mission_sites # _index) params ["_pos", "_road"];

    // Launcher pulled off the access road toward the camp, crewed, facing the field
    private _roadPos = getPosATL _road;
    private _launcherPos = _roadPos getPos [(15 max ((_roadPos distance2D _pos) / 2)) min 40, _roadPos getDir _pos];
    private _launcher = [(mission_classes get "launchers") # (_index % 4), _launcherPos, objNull] call mission_fnc_spawnVehicle;
    _launcher setDir (_launcherPos getDir mission_fieldPos);
    _launcher setFuel 0.3;
    _launcher setVariable ["mission_site", _index, true];
    // Infinite ammo: refill after every shot, on whichever machine owns the launcher
    [_launcher, ["Fired", {
        params ["_veh"];
        if (local _veh) then { _veh setVehicleAmmo 1 };
    }]] remoteExec ["addEventHandler", 0, _launcher];
    _launcher addMPEventHandler ["MPKilled", {
        params ["_veh"];
        if (!isServer) exitWith {};
        [format ["Launcher at site %1 destroyed", _veh getVariable ["mission_site", -1]]] call mission_fnc_log;
    }];
    mission_launchers pushBack _launcher;
    if ((crew _launcher) isNotEqualTo []) then {
        [group ((crew _launcher) # 0), _index, "launcher"] call mission_fnc_addHostile;
    };

    // Camp in the trees: tents, a fire, and the laptop on a desk
    private _campPos = _pos;
    {
        _x params ["_class", "_dist"];
        private _obj = createVehicle [_class, _campPos getPos [_dist, random 360], [], 0, "NONE"];
        _obj setDir random 360;
    } forEach [
        ["Land_TentA_F", 6], ["Land_TentA_F", 8], ["Land_TentA_F", 7],
        ["Campfire_burning_F", 2], ["Land_CampingChair_V2_F", 3], ["Land_CampingChair_V2_F", 3]
    ];
    private _desk = createVehicle ["Land_PortableDesk_01_sand_F", _campPos getPos [4, random 360], [], 0, "NONE"];
    _desk setDir random 360;
    private _laptop = createVehicle ["Land_Laptop_03_sand_F", [0, 0, 0], [], 0, "CAN_COLLIDE"];
    private _deskTop = ((boundingBoxReal _desk) # 1) # 2;
    private _laptopBottom = ((boundingBoxReal _laptop) # 0) # 2;
    _laptop attachTo [_desk, [0, 0, _deskTop - _laptopBottom]];
    _laptop setVariable ["mission_site", _index, true];
    mission_laptops pushBack [_laptop, _index];
    [[_desk, _laptop]] call mission_fnc_zeus;

    // Defenders
    private _camp = [_campPos, mission_classes get "squad8"] call mission_fnc_spawnGroup;
    [_camp, _campPos, 60, [], true, true] call lambs_wp_fnc_taskCamp;
    [_camp, _index, "camp"] call mission_fnc_addHostile;

    private _defend = [_pos, mission_classes get "team6"] call mission_fnc_spawnGroup;
    [_defend, _pos, 120] call lambs_wp_fnc_taskDefend;
    [_defend, _index, "defend"] call mission_fnc_addHostile;

    private _patrol = [_pos getPos [150, random 360], mission_classes get "team6"] call mission_fnc_spawnGroup;
    [_patrol, _pos, 400, 6, [], true, true, false] call lambs_wp_fnc_taskPatrol;
    [_patrol, _index, "patrol"] call mission_fnc_addHostile;

    // IEDs on the roads in, 150 to 350 m out, known to the Sons of the Coming Dawn
    private _roads = ((_pos nearRoads 400) select {
        private _d = _x distance2D _pos;
        _d > 150 && {_d < 350}
    }) call BIS_fnc_arrayShuffle;
    private _placed = [];
    {
        if (count _placed >= mission_iedsPerSite) exitWith {};
        private _roadPos = getPosATL _x;
        if ((_placed findIf { _x distance2D _roadPos < 60 }) == -1) then {
            private _ied = createMine [selectRandom (mission_classes get "ieds"), _roadPos, [], 1.5];
            east revealMine _ied;
            _placed pushBack _roadPos;
        };
    } forEach _roads;
    [format ["Site %1 at %2: launcher %3, %4 IEDs", _index, mapGridPosition _pos, typeOf _launcher, count _placed]] call mission_fnc_log;
};

mission_fnc_spawnAll = {
    for "_i" from 0 to (count mission_sites - 1) do {
        [_i] call mission_fnc_spawnSite;
    };

    // Roadblocks on the roads near two of the sites
    {
        private _site = _x;
        ([(mission_sites # _site) # 0, 600, 1000, 0] call mission_fnc_roadInRing) params ["_pos", "_road"];
        private _tech = [mission_classes get "armoured", _pos, _road] call mission_fnc_spawnVehicle;
        if ((crew _tech) isNotEqualTo []) then { [group ((crew _tech) # 0), _site, "roadblock"] call mission_fnc_addHostile };
        private _team = [_pos, mission_classes get "team4"] call mission_fnc_spawnGroup;
        [_team, _pos, 40] call lambs_wp_fnc_taskDefend;
        [_team, _site, "roadblock"] call mission_fnc_addHostile;
    } forEach ((([0, 1, 2, 3] select [0, count mission_sites]) call BIS_fnc_arrayShuffle) select [0, 2]);

    // Technicals driving between the sites
    for "_i" from 0 to 1 do {
        private _start = (mission_sites # (_i min (count mission_sites - 1))) # 0;
        ([_start, 300, 700, 0] call mission_fnc_roadInRing) params ["_pos", "_road"];
        private _tech = [mission_classes get "technical", _pos, _road] call mission_fnc_spawnVehicle;
        if ((crew _tech) isNotEqualTo []) then {
            private _group = group ((crew _tech) # 0);
            _group setBehaviour "SAFE";
            _group setSpeedMode "LIMITED";
            {
                private _roads = (_x # 0) nearRoads 400;
                private _wpPos = if (_roads isEqualTo []) then { _x # 0 } else { getPosATL (selectRandom _roads) };
                private _wp = _group addWaypoint [_wpPos, 30];
                _wp setWaypointType "MOVE";
            } forEach (mission_sites call BIS_fnc_arrayShuffle);
            private _cycle = _group addWaypoint [_pos, 0];
            _cycle setWaypointType "CYCLE";
            [_group, -1, "roam"] call mission_fnc_addHostile;
        };
    };

    publicVariable "mission_launchers";
    publicVariable "mission_laptops";
    [format [
        "Spawned %1 Sons of the Coming Dawn units in %2 groups",
        { side group _x == east } count allUnits,
        count mission_hostileGroups
    ]] call mission_fnc_log;

    call mission_fnc_startLoops;
};

// ------------------------------------------------------------------
// Salvos and reactions
// ------------------------------------------------------------------
mission_fnc_salvo = {
    private _ready = mission_launchers select {
        alive _x && {canFire _x} && {!isNull gunner _x} && {alive gunner _x}
    };
    if (_ready isEqualTo []) exitWith {
        ["No launcher left to fire"] call mission_fnc_log;
    };
    private _launcher = selectRandom _ready;
    private _mags = getArtilleryAmmo [_launcher];
    if (_mags isEqualTo []) exitWith {
        [format ["Launcher %1 has no artillery ammo", typeOf _launcher]] call mission_fnc_log;
    };
    private _target = mission_fieldPos getPos [random 150, random 360];
    private _mag = _mags # 0;
    if (_launcher getArtilleryETA [_target, _mag] < 0) exitWith {
        [format ["Field out of range for the launcher at site %1", _launcher getVariable ["mission_site", -1]]] call mission_fnc_log;
    };
    [_launcher, 1] remoteExecCall ["setVehicleAmmo", _launcher];
    [_launcher, [_target, _mag, mission_salvoRounds]] remoteExecCall ["doArtilleryFire", _launcher];
    mission_salvoCount = mission_salvoCount + 1;
    [format ["Salvo %1 from site %2", mission_salvoCount, _launcher getVariable ["mission_site", -1]]] call mission_fnc_log;
};

mission_fnc_spawnQRF = {
    params ["_site"];
    if (mission_qrfCount >= mission_qrfMax) exitWith {};
    mission_qrfCount = mission_qrfCount + 1;
    private _target = (mission_sites # _site) # 0;
    ([_target, 2500, 3500, 900] call mission_fnc_roadInRing) params ["_pos", "_road"];
    private _approach = _target getPos [350, _target getDir _pos];
    private _hunt = "if (local this) then { [group this, 600, 15, [], [], true, true, 0] spawn lambs_wp_fnc_taskHunt; };";

    private _tech = [mission_classes get "technical", _pos, _road] call mission_fnc_spawnVehicle;
    if ((crew _tech) isNotEqualTo []) then {
        private _group = group ((crew _tech) # 0);
        _group setSpeedMode "FULL";
        _group setCombatMode "RED";
        private _wp = _group addWaypoint [_approach, 50];
        _wp setWaypointType "MOVE";
        _wp setWaypointStatements ["true", _hunt];
        [_group, _site, "qrf"] call mission_fnc_addHostile;
    };

    private _truck = [mission_classes get "truck", _pos getPos [30, ([_road] call mission_fnc_roadDir) + 180], _road] call mission_fnc_spawnVehicle;
    if (!isNull driver _truck) then {
        private _crew = group driver _truck;
        _crew setSpeedMode "FULL";
        private _unload = _crew addWaypoint [_approach, 50];
        _unload setWaypointType "TR UNLOAD";

        private _cargo = [getPosATL _truck, mission_classes get "squad8"] call mission_fnc_spawnGroup;
        {
            _x moveInCargo _truck;
            if (isNull objectParent _x) then { deleteVehicle _x };
        } forEach units _cargo;
        private _getOut = _cargo addWaypoint [_approach, 50];
        _getOut setWaypointType "GETOUT";
        _getOut setWaypointStatements ["true", _hunt];
        _unload synchronizeWaypoint [_getOut];
        [_crew, _site, "qrf"] call mission_fnc_addHostile;
        [_cargo, _site, "qrf"] call mission_fnc_addHostile;
    };
    [format ["QRF %1 moving to site %2 from %3", mission_qrfCount, _site, mapGridPosition _pos]] call mission_fnc_log;
};

["mission_intel", {
    params ["_site", "_player"];
    [format ["%1 downloaded the laptop at site %2", name _player, _site]] call mission_fnc_log;
}] call CBA_fnc_addEventHandler;

// ------------------------------------------------------------------
// Loops
// ------------------------------------------------------------------
mission_fnc_startLoops = {
    // Salvos, timed from leaving base
    [{
        [{
            params ["", "_handle"];
            if (mission_launchers findIf { alive _x } == -1) exitWith {
                [_handle] call CBA_fnc_removePerFrameHandler;
                ["All launchers destroyed"] call mission_fnc_log;
            };
            call mission_fnc_salvo;
        }, mission_salvoInterval] call CBA_fnc_addPerFrameHandler;
        call mission_fnc_salvo;
    }, [], mission_firstSalvo] call CBA_fnc_waitAndExecute;

    // Alarm: a group at a site fighting
    [{
        {
            private _site = _forEachIndex;
            if (!_x) then {
                private _alarmed = mission_hostileGroups findIf {
                    _x params ["_group", "_s"];
                    _s == _site
                    && {!isNull leader _group}
                    && {alive leader _group}
                    && {behaviour leader _group == "COMBAT"}
                } != -1;
                if (_alarmed) then {
                    mission_alarms set [_site, true];
                    [format ["Alarm at site %1", _site]] call mission_fnc_log;
                    [_site] call mission_fnc_spawnQRF;
                };
            };
        } forEach mission_alarms;
    }, 3] call CBA_fnc_addPerFrameHandler;
};

// Players can spend an hour at base gearing up before they leave, so nothing is
// spawned and no clock runs until the first player (not Zeus) leaves the staging area.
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
