// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {Hello} from "../src/Hello.sol";

contract DeployHello is Script {
    function run() external returns (Hello hello) {
        vm.startBroadcast(vm.envUint("OWNER_PK"));
        hello = new Hello();
        vm.stopBroadcast();
        console.log("Hello deployed at", address(hello));
    }
}
