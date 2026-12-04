[{
    location_0 = createLocation ["NameLocal", [7674, 3215, 10], 1, 1]; 
    location_0 setText "Ardan Global Shipping"; 

    location_1 = createLocation ["NameLocal", [7972.23,862.718,0], 1, 1]; 
    location_1 setText "Harbour Office"; 

    location_2 = createLocation ["NameLocal", [4207.86,6281.45,0], 1, 1]; 
    location_2 setText "Vanguard Intermondial"; 

    location_3 = createLocation ["NameLocal", [3952.97,5784.56,0], 1, 1]; 
    location_3 setText "BlueWave Logistics"; 

    location_4 = createLocation ["NameLocal", [7531.27,1184.71,0], 1, 1]; 
    location_4 setText "Transline Port Freight"; 

    location_5 = createLocation ["NameLocal", [465.311,7569.88,0], 1, 1]; 
    location_5 setText "Eastern Bridge Cargo"; 

}, 4] call CBA_fnc_waitAndExecute;

["mission_applyDamage", {
    _this call ace_medical_fnc_addDamageToUnit;
}] call CBA_fnc_addEventHandler;