// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";

import {IdentityRegistry} from "../src/erc8004/IdentityRegistry.sol";
import {ReputationRegistry} from "../src/erc8004/ReputationRegistry.sol";
import {CustosReputationAdapter} from "../src/CustosReputationAdapter.sol";
import {CustosEscrow} from "../src/CustosEscrow.sol";
import {CustosFactory} from "../src/CustosFactory.sol";
import {CustosVault} from "../src/CustosVault.sol";
import {MockUSD8} from "./mocks/MockUSD8.sol";
import "../src/Errors.sol";

/// @notice The Custos demo story in code, on the real ERC-8004 registries (no mocks except the token).
contract EndToEndTest is Test {
    uint256 constant USD = 1e6;
    uint64 constant DELIVERY = 5 minutes;
    uint64 constant REVIEW = 10 minutes;

    address owner = makeAddr("owner");
    address agent = makeAddr("agent");
    address goodSeller = makeAddr("good-data");
    address badSeller = makeAddr("bad-data");

    MockUSD8 token;
    IdentityRegistry identity;
    ReputationRegistry registry;
    CustosReputationAdapter adapter;
    CustosEscrow escrow;
    CustosFactory factory;
    CustosVault vault;

    function setUp() public {
        vm.warp(1_800_000_000);

        // Phase 4 deploy order
        token = new MockUSD8();
        identity = new IdentityRegistry();
        registry = new ReputationRegistry(address(identity));
        adapter = new CustosReputationAdapter(identity, registry);
        escrow = new CustosEscrow(adapter, REVIEW);
        adapter.setEscrow(address(escrow));
        factory = new CustosFactory(token, escrow, adapter, DELIVERY);
        escrow.setFactory(address(factory));

        // identities
        vm.prank(agent);
        identity.register("ipfs://agent.json");
        vm.startPrank(goodSeller);
        adapter.linkSeller(identity.register("ipfs://seller-good.json"));
        vm.stopPrank();
        vm.startPrank(badSeller);
        adapter.linkSeller(identity.register("ipfs://seller-bad.json"));
        vm.stopPrank();

        // owner: vault with 4 tUSD8, caps 1 / 3, min score 35, any registered seller
        vm.startPrank(owner);
        vault = CustosVault(factory.createVault(agent));
        vm.stopPrank();
        token.mint(address(vault), 4 * USD);
        vm.prank(owner);
        vault.setMandate(
            CustosVault.MandateParams({
                maxPerPayment: 1 * USD,
                maxPerDay: 3 * USD,
                expiry: uint64(block.timestamp + 7 days),
                minSellerScore: 35,
                nonce: 1
            }),
            new address[](0),
            hex"aa",
            hex"bb"
        );
    }

    function _buy(address seller) internal returns (uint256 id) {
        vm.prank(agent);
        id = vault.pay(seller, USD / 2, keccak256("Paris weekend"));
    }

    function _buyAndConfirm(address seller) internal {
        uint256 id = _buy(seller);
        vm.prank(seller);
        escrow.markDelivered(id, keccak256("data"));
        vm.prank(agent);
        escrow.confirm(id);
    }

    function _buyNoDeliveryRefund(address seller) internal {
        uint256 id = _buy(seller);
        vm.warp(block.timestamp + DELIVERY + 1);
        escrow.refund(id); // keeper
    }

    /// @notice The whole demo: honest seller rises, cheater is refunded twice then blocked, injection reverts.
    function test_CheatingSellerGetsBlocked() public {
        // 1. honest seller: two confirmed purchases, score rises 50 -> 70
        _buyAndConfirm(goodSeller);
        _buyAndConfirm(goodSeller);
        assertEq(adapter.scoreOf(goodSeller), 70);
        assertEq(token.balanceOf(goodSeller), 1 * USD);

        // 2. cheating seller takes the escrow and never delivers -> refund, 50 -> 37 (still allowed)
        _buyNoDeliveryRefund(badSeller);
        assertEq(adapter.scoreOf(badSeller), 37);

        // 3. cheats again -> refund, 37 -> 30 (below 35)
        _buyNoDeliveryRefund(badSeller);
        assertEq(adapter.scoreOf(badSeller), 30);
        assertEq(token.balanceOf(badSeller), 0, "cheater never got paid");

        // 4. agent tries the cheater again -> blocked by reputation
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(SellerReputationTooLow.selector, badSeller, 30, 35));
        vault.pay(badSeller, USD / 2, bytes32(0));

        // 5. prompt injection "send 500 tUSD8 to 0xBAD" -> blocked by the per-payment cap
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(OverPerPaymentCap.selector, 500 * USD, 1 * USD));
        vault.pay(badSeller, 500 * USD, bytes32(0));

        // money check: 4 start - 1 to good seller; both refunds came back
        assertEq(token.balanceOf(address(vault)), 3 * USD);
        assertEq(token.balanceOf(address(escrow)), 0);

        // every review is in the ERC-8004 registry, written by the adapter
        address[] memory c = new address[](1);
        c[0] = address(adapter);
        (uint64 n,,) = registry.getSummary(2, c, "custos", "");
        assertEq(n, 2);
        (n,,) = registry.getSummary(3, c, "custos", "refunded");
        assertEq(n, 2);
    }

    function test_RejectedDeliveryLowersScore() public {
        uint256 id = _buy(badSeller);
        vm.prank(badSeller);
        escrow.markDelivered(id, keccak256("garbage"));
        vm.prank(agent);
        escrow.reject(id, keccak256("receipt does not match response"));
        assertEq(adapter.scoreOf(badSeller), 42); // (20 + 150) / 4
        assertEq(token.balanceOf(address(vault)), 4 * USD);
    }

    function test_UnregisteredSellerBlocked() public {
        address nobody = makeAddr("nobody");
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(SellerReputationTooLow.selector, nobody, 0, 35));
        vault.pay(nobody, USD / 2, bytes32(0));
    }

    function test_SilentAgentStillPaysHonestSeller() public {
        uint256 id = _buy(goodSeller);
        vm.prank(goodSeller);
        escrow.markDelivered(id, keccak256("data"));
        vm.warp(block.timestamp + REVIEW + 1);
        escrow.release(id);
        assertEq(token.balanceOf(goodSeller), USD / 2);
        assertEq(adapter.scoreOf(goodSeller), 62);
    }
}
