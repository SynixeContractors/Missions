// onStart and onComplete only run on the server, with the laptop as _this select 0.
// Do not use player, hint or systemChat in them.
[
    laptop,
    1,  // texture source, (in the attributes of the object, Texture #X)
    50, // size in GB
    8,  // time to upload in seconds
    {
        diag_log "Upload started";
    },
    {
        diag_log "Upload finished";
        // Clear the screen after 2 seconds
        [{
            params ["_object"];
            _object setObjectTextureGlobal [1, ""];
        }, _this, 2] call CBA_fnc_waitAndExecute;
    }
] call synixe_missions_fnc_computerUpload;
