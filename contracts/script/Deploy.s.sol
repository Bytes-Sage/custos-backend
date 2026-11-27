// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {IdentityRegistry} from "../src/erc8004/IdentityRegistry.sol";
import {ReputationRegistry} from "../src/erc8004/ReputationRegistry.sol";
import {CustosReputationAdapter} from "../src/CustosReputationAdapter.sol";
import {CustosEscrow} from "../src/CustosEscrow.sol";
import {CustosFactory} from "../src/CustosFactory.sol";

/// @notice Deploys every Custos contract in the Phase 4 order and writes deployments/<DEPLOY_NAME>.json.
///
///   forge script script/Deploy.s.sol --rpc-url aevum --broadcast --verify \
///     --verifier blockscout --verifier-url https://explorer-test.qday.info/api/
///
/// Env: OWNER_PK, TUSD8, DEPLOY_NAME (default "aevum"),
///      DELIVERY_WINDOW (default 60s), REVIEW_WINDOW (default 120s) — short so the live demo flows.
contract Deploy is Script {
    function run() external {
        uint256 pk = vm.envUint("OWNER_PK");
        address token = vm.envAddress("TUSD8");
        string memory name = vm.envOr("DEPLOY_NAME", string("aevum"));
        uint64 delivery = uint64(vm.envOr("DELIVERY_WINDOW", uint256(60)));
        uint64 review = uint64(vm.envOr("REVIEW_WINDOW", uint256(120)));
        uint256 startBlock = block.number;

        vm.startBroadcast(pk);
        IdentityRegistry identity = new IdentityRegistry(); //            1
        ReputationRegistry registry = new ReputationRegistry(address(identity)); // 2
        CustosReputationAdapter adapter = new CustosReputationAdapter(identity, registry); // 3
        CustosEscrow escrow = new CustosEscrow(adapter, review); //       4
        adapter.setEscrow(address(escrow)); //                            only feedback writer
        CustosFactory factory = new CustosFactory(IERC20(token), escrow, adapter, delivery); // 5
        escrow.setFactory(address(factory));
        vm.stopBroadcast();

        string memory o = "deploy";
        vm.serializeUint(o, "chainId", block.chainid);
        vm.serializeUint(o, "deployBlock", startBlock);
        vm.serializeAddress(o, "deployer", vm.addr(pk));
        vm.serializeAddress(o, "tUSD8", token);
        vm.serializeAddress(o, "IdentityRegistry", address(identity));
        vm.serializeAddress(o, "ReputationRegistry", address(registry));
        vm.serializeAddress(o, "CustosReputationAdapter", address(adapter));
        vm.serializeAddress(o, "CustosEscrow", address(escrow));
        vm.serializeUint(o, "deliveryWindow", delivery);
        vm.serializeUint(o, "reviewWindow", review);
        string memory json = vm.serializeAddress(o, "CustosFactory", address(factory));
        string memory path = string.concat("deployments/", name, ".json");
        vm.writeJson(json, path);

        console.log("IdentityRegistry        ", address(identity));
        console.log("ReputationRegistry      ", address(registry));
        console.log("CustosReputationAdapter ", address(adapter));
        console.log("CustosEscrow            ", address(escrow));
        console.log("CustosFactory           ", address(factory));
        console.log("wrote", path);
    }
}
