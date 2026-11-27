// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {BaseTest} from "../Base.t.sol";
import {CustosVault} from "../../src/CustosVault.sol";
import {CustosEscrow} from "../../src/CustosEscrow.sol";

/// @notice Drives random agent payments, time jumps and escrow settlements.
contract DailyCapHandler is Test {
    CustosVault public vault;
    CustosEscrow public escrow;
    address public agent;
    address public seller;

    mapping(uint256 day => uint256) public paidOnDay;
    uint256[] public days_;
    uint256 public openedCount;

    constructor(CustosVault v, CustosEscrow e, address a, address s) {
        vault = v;
        escrow = e;
        agent = a;
        seller = s;
    }

    function pay(uint256 amount) external {
        amount = bound(amount, 1, 5e6); // includes amounts above the 2 USD cap
        vm.prank(agent);
        try vault.pay(seller, amount, bytes32(0)) returns (uint256) {
            uint256 d = block.timestamp / 1 days;
            if (paidOnDay[d] == 0) days_.push(d);
            paidOnDay[d] += amount;
            openedCount++;
        } catch {}
    }

    function warp(uint256 secs) external {
        vm.warp(block.timestamp + bound(secs, 1, 2 days));
    }

    /// @dev Refunds return money to the vault; they must NOT reopen today's budget.
    function refundOldest(uint256 seed) external {
        if (openedCount == 0) return;
        uint256 id = bound(seed, 1, openedCount);
        try escrow.refund(id) {} catch {}
    }

    function dayCount() external view returns (uint256) {
        return days_.length;
    }
}

contract DailyCapInvariant is BaseTest {
    DailyCapHandler handler;

    function setUp() public override {
        super.setUp();
        token.mint(address(vault), 10_000 * USD);
        // long-lived mandate so the fuzzer can cross many days
        vm.prank(owner);
        CustosVault.MandateParams memory p = _params(2 * USD, 10 * USD, 0, 2);
        p.expiry = uint64(block.timestamp + 3650 days);
        vault.setMandate(p, new address[](0), pqPub, pqSig);

        handler = new DailyCapHandler(vault, escrow, agent, seller);
        targetContract(address(handler));
    }

    /// @notice Total paid out on any single day never exceeds maxPerDay.
    function invariant_PaidPerDayNeverExceedsCap() public view {
        for (uint256 i; i < handler.dayCount(); i++) {
            assertLe(handler.paidOnDay(handler.days_(i)), vault.maxPerDay());
        }
    }

    /// @notice The vault's own counter never exceeds the cap.
    function invariant_SpentTodayNeverExceedsCap() public view {
        assertLe(vault.spentToday(), vault.maxPerDay());
    }
}
