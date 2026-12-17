params [
    ["_mortars", [], [[]]],
    ["_marker", "", [""]],
    ["_spread", 300, [0]],
    ["_rounds", 4, [0]],
    ["_delayRange", [60, 90], [[]]]
];

if (!isServer) exitWith {};

private _aliveMortars = _mortars select { alive _x };

if (_aliveMortars isEqualTo []) exitWith {};

[
    {
        // Ignore mortars lost while waiting, so they can't hold up the rest
        params ["_aliveMortars"];
        (_aliveMortars select { alive _x }) findIf { !unitReady _x } == -1
    },
    {
        // This statement is unscheduled, so spawn the loop to be able to sleep
        _this spawn {
            params ["_aliveMortars", "_marker", "_spread", "_rounds", "_delayRange"];

            _delayRange params [["_delayMin", 60, [0]], ["_delayMax", 90, [0]]];

            if (_delayMax < _delayMin) then {
                private _tmp = _delayMin;
                _delayMin = _delayMax;
                _delayMax = _tmp;
            };

            {
                private _mortar = _x;

                for "_i" from 1 to _rounds do {
                    if (!alive _mortar) exitWith {};

                    private _impactPos = (markerPos _marker) getPos [random _spread, random 360];

                    _mortar doArtilleryFire [_impactPos, "8Rnd_82mm_Mo_Smoke_white", 1];

                    sleep (_delayMin + random (_delayMax - _delayMin));
                };
            } forEach _aliveMortars;
        };
    },
    [_aliveMortars, _marker, _spread, _rounds, _delayRange]
] call CBA_fnc_waitUntilAndExecute;
