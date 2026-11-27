// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {CustosVault} from "../src/CustosVault.sol";

/// @notice Step 3 of the demo reset: submit the ML-DSA-65 signed mandate (from custos-pq) to the vault.
///         Refuses to send if the contract would compute a different hash than the one the owner signed.
contract SetMandate is Script {
    function run() external {
        string memory name = vm.envOr("DEPLOY_NAME", string("aevum"));
        string memory s = vm.readFile(string.concat("deployments/", name, ".mandate.signed.json"));

        CustosVault vault = CustosVault(vm.parseJsonAddress(s, ".mandate.vault"));
        CustosVault.MandateParams memory p = CustosVault.MandateParams({
            maxPerPayment: vm.parseUint(vm.parseJsonString(s, ".mandate.maxPerPayment")),
            maxPerDay: vm.parseUint(vm.parseJsonString(s, ".mandate.maxPerDay")),
            expiry: uint64(vm.parseJsonUint(s, ".mandate.expiry")),
            minSellerScore: uint8(vm.parseJsonUint(s, ".mandate.minSellerScore")),
            nonce: vm.parseUint(vm.parseJsonString(s, ".mandate.nonce"))
        });
        address[] memory sellers = vm.parseJsonAddressArray(s, ".mandate.sellers");
        bytes memory pub = vm.parseJsonBytes(s, ".pqPublicKey");
        bytes memory sig = vm.parseJsonBytes(s, ".pqSignature");
        bytes32 signedHash = vm.parseJsonBytes32(s, ".mandateHash");

        require(vault.mandateHashFor(p, sellers) == signedHash, "contract hash != signed hash");

        vm.broadcast(vm.envUint("OWNER_PK"));
        vault.setMandate(p, sellers, pub, sig);

        console.log("mandate set on vault", address(vault));
        console.logBytes32(signedHash);
    }
}
