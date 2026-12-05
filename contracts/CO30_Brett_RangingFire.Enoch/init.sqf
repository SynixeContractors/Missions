// Runs on every machine, like examples/FunctionComputerUpload.Stratis.
// The onStart and onComplete callbacks only run on the server.
// Each camp's laptop shows the grids of the other launcher sites still standing once downloaded.
[{!isNil "mission_laptops" && {!isNil "mission_launchers"} && {!isNil "mission_siteGrids"}}, {
    {
        _x params ["_laptop"];
        [
            _laptop,
            1,  // screen texture
            2,  // size in GB
            20, // seconds
            {},
            {
                params ["_laptop"];
                private _site = _laptop getVariable ["mission_site", -1];
                private _grids = [];
                {
                    private _other = _x getVariable ["mission_site", -1];
                    if (_other != _site && {alive _x}) then {
                        _grids pushBack (mission_siteGrids # _other);
                    };
                } forEach mission_launchers;
                private _text = ["SITES " + (_grids joinString " "), "NO OTHER SITES"] select (_grids isEqualTo []);
                _laptop setObjectTextureGlobal [1, format ["#(rgb,512,512,3)text(0,0,""EtelkaMonospacePro"",0.07,""#ffffffff"",""#000000"",""%1"")", _text]];
                ["mission_intel", [_site]] call CBA_fnc_serverEvent;
            }
        ] call synixe_missions_fnc_computerUpload;
    } forEach mission_laptops;
}] call CBA_fnc_waitUntilAndExecute;
