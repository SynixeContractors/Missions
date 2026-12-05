// Runs on every machine
// Smoke rising from the wreck, visible above the trees. A local effect, so every player makes their own.
[{!isNil "mission_sitePos"}, {
    if (hasInterface) then {
        "test_EmptyObjectForSmoke" createVehicleLocal mission_sitePos;
    };
}] call CBA_fnc_waitUntilAndExecute;

// The analyst's laptop: copy its data, then wipe it so Syndikat finds nothing.
// The onStart and onComplete callbacks only run on the server.
[{!isNil "mission_laptop"}, {
    [
        mission_laptop,
        1,  // screen texture
        12, // size in GB
        90, // seconds to copy
        {},
        {
            params ["_object"];
            _object setVariable ["mission_uploaded", true, true];
            [format ["Laptop data copied at mission time %1", round CBA_missionTime]] call mission_fnc_log;
        }
    ] call synixe_missions_fnc_computerUpload;

    [
        mission_laptop,
        "Wipe the laptop",
        {
            [_player, "PutDown"] call ace_common_fnc_doGesture;
            _target setObjectTextureGlobal [1, ""];
            ["mission_wiped", []] call CBA_fnc_serverEvent;
        },
        false,
        {
            (_target getVariable ["mission_uploaded", false])
            && {!(_target getVariable ["mission_wiped", false])}
        }
    ] call synixe_missions_fnc_action;
}] call CBA_fnc_waitUntilAndExecute;
