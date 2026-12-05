// Runs on every machine
// The relay laptop: reloading the relay software takes 15 minutes (mission_uploadTime in
// contract.sqf). The onStart and onComplete callbacks only run on the server.
[{!isNil "mission_laptop"}, {
    [
        mission_laptop,
        1,   // screen texture
        4,   // size in GB
        900, // seconds to reload
        {
            call mission_fnc_startDefence;
        },
        {
            call mission_fnc_reloaded;
        },
        "relay-07", // host shown on the screen
        "ldf"       // user shown on the screen
    ] call synixe_missions_fnc_computerUpload;
}] call CBA_fnc_waitUntilAndExecute;
