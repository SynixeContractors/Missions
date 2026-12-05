// Runs on every machine
// The generator for the yard lights can be switched off quietly with an ACE interaction.
[{!isNil "mission_generator"}, {
    [
        mission_generator,
        "Switch off generator",
        {
            [_player, "PutDown"] call ace_common_fnc_doGesture;
            ["mission_lightsOut", [_player]] call CBA_fnc_serverEvent;
        },
        false,
        { alive _target && {!(_target getVariable ["mission_off", false])} }
    ] call synixe_missions_fnc_action;
}] call CBA_fnc_waitUntilAndExecute;
