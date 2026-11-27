// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";

import {CustosFactory} from "../src/CustosFactory.sol";
import {CustosVault} from "../src/CustosVault.sol";
import {CustosEscrow} from "../src/CustosEscrow.sol";
import {MockUSD8} from "./mocks/MockUSD8.sol";
import {MockReputation} from "./mocks/MockReputation.sol";

/// @notice Shared setup: token, mock reputation, escrow, factory, one funded vault with a mandate.
abstract contract BaseTest is Test {
    uint64 constant DELIVERY_WINDOW = 5 minutes;
    uint64 constant REVIEW_WINDOW = 10 minutes;
    uint256 constant USD = 1e6; // 1 tUSD8

    address owner = makeAddr("owner");
    address agent = makeAddr("agent");
    address seller = makeAddr("seller");
    address seller2 = makeAddr("seller2");
    address stranger = makeAddr("stranger");

    MockUSD8 token;
    MockReputation rep;
    CustosEscrow escrow;
    CustosFactory factory;
    CustosVault vault;

    bytes pqPub = hex"aa01";
    bytes pqSig = hex"bb02";

    function setUp() public virtual {
        vm.warp(1_800_000_000);
        token = new MockUSD8();
        rep = new MockReputation();
        escrow = new CustosEscrow(rep, REVIEW_WINDOW);
        factory = new CustosFactory(token, escrow, rep, DELIVERY_WINDOW);
        escrow.setFactory(address(factory));

        vm.prank(owner);
        vault = CustosVault(factory.createVault(agent));
        token.mint(address(vault), 100 * USD);

        _setMandate(2 * USD, 10 * USD, 40, new address[](0), 1);
    }

    function _params(uint256 perPay, uint256 perDay, uint8 minScore, uint256 nonce)
        internal
        view
        returns (CustosVault.MandateParams memory)
    {
        return CustosVault.MandateParams({
            maxPerPayment: perPay,
            maxPerDay: perDay,
            expiry: uint64(block.timestamp + 30 days),
            minSellerScore: minScore,
            nonce: nonce
        });
    }

    function _setMandate(uint256 perPay, uint256 perDay, uint8 minScore, address[] memory sellers, uint256 nonce)
        internal
    {
        vm.prank(owner);
        vault.setMandate(_params(perPay, perDay, minScore, nonce), sellers, pqPub, pqSig);
    }

    function _pay(address to, uint256 amount) internal returns (uint256 id) {
        vm.prank(agent);
        id = vault.pay(to, amount, keccak256("reason"));
    }
}
