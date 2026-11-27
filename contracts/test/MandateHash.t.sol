// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {MandateLib} from "../src/libraries/MandateLib.sol";
import {SellersNotSorted} from "../src/Errors.sol";

/// @dev Exposes the library so reverts can be tested at the right call depth.
contract MandateLibHarness {
    function sellersHash(address[] memory s) external pure returns (bytes32) {
        return MandateLib.sellersHash(s);
    }
}

/// @notice The Solidity hash must equal the Go tool's hash (pq/testdata/mandate.json) byte for byte.
contract MandateHashTest is Test {
    // Same reference values as pq/mandate/mandate_test.go
    bytes32 constant WANT_SELLERS_HASH = 0x83a0f6d7490f85430c4e11af16f145afe84a0e6e88d73644829be2f6192559f2;
    bytes32 constant WANT_HASH = 0x84de14c9a906753add9aaaf337c2d4fef8c120f41b79cee44e90eb2100f82b14;
    bytes32 constant WANT_HASH_NO_LIST = 0xc6f3f48cb0969e1900f953628297b128fa974bba72991693574d387e1866eb79;

    MandateLibHarness h = new MandateLibHarness();

    function _sellers() internal pure returns (address[] memory s) {
        s = new address[](2);
        s[0] = 0x3333333333333333333333333333333333333333;
        s[1] = 0x4444444444444444444444444444444444444444;
    }

    function _sample(bytes32 sh) internal pure returns (MandateLib.Mandate memory) {
        return MandateLib.Mandate({
            chainId: 44005,
            vault: 0x1111111111111111111111111111111111111111,
            agent: 0x2222222222222222222222222222222222222222,
            token: 0x456569838f1d43009A91ebA4263147Afd7233483,
            maxPerPayment: 2_000_000,
            maxPerDay: 10_000_000,
            expiry: 1798761600,
            minSellerScore: 40,
            sellersHash: sh,
            nonce: 1
        });
    }

    function test_SellersHashMatchesGo() public view {
        assertEq(h.sellersHash(_sellers()), WANT_SELLERS_HASH);
    }

    function test_MandateHashMatchesGo() public view {
        assertEq(MandateLib.hash(_sample(h.sellersHash(_sellers()))), WANT_HASH);
    }

    function test_EmptySellersHashMatchesGo() public view {
        assertEq(h.sellersHash(new address[](0)), bytes32(0));
        assertEq(MandateLib.hash(_sample(bytes32(0))), WANT_HASH_NO_LIST);
    }

    /// @notice Reads the Go tool's own test input, so a change on either side breaks this test.
    function test_MatchesPqTestdataFile() public view {
        string memory json = vm.readFile("../pq/testdata/mandate.json");
        MandateLib.Mandate memory m = MandateLib.Mandate({
            chainId: vm.parseUint(vm.parseJsonString(json, ".chainId")),
            vault: vm.parseJsonAddress(json, ".vault"),
            agent: vm.parseJsonAddress(json, ".agent"),
            token: vm.parseJsonAddress(json, ".token"),
            maxPerPayment: vm.parseUint(vm.parseJsonString(json, ".maxPerPayment")),
            maxPerDay: vm.parseUint(vm.parseJsonString(json, ".maxPerDay")),
            expiry: uint64(vm.parseJsonUint(json, ".expiry")),
            minSellerScore: uint8(vm.parseJsonUint(json, ".minSellerScore")),
            sellersHash: h.sellersHash(_sellers()), // file lists them unsorted; Go sorts, we pass sorted
            nonce: vm.parseUint(vm.parseJsonString(json, ".nonce"))
        });
        assertEq(MandateLib.hash(m), WANT_HASH);
    }

    function test_RevertIf_SellersUnsorted() public {
        address[] memory s = _sellers();
        (s[0], s[1]) = (s[1], s[0]);
        vm.expectRevert(SellersNotSorted.selector);
        h.sellersHash(s);
    }

    function test_RevertIf_SellersDuplicate() public {
        address[] memory s = new address[](2);
        s[0] = address(0x33);
        s[1] = address(0x33);
        vm.expectRevert(SellersNotSorted.selector);
        h.sellersHash(s);
    }
}
