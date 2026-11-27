// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {BaseTest} from "./Base.t.sol";
import {CustosEscrow} from "../src/CustosEscrow.sol";
import {MockReputation} from "./mocks/MockReputation.sol";
import {IFeedbackWriter} from "../src/interfaces/IReputationReader.sol";
import "../src/Errors.sol";

contract CustosEscrowTest is BaseTest {
    bytes32 constant RECEIPT = keccak256("weather: Paris 14C sunny");
    uint256 id;

    function setUp() public override {
        super.setUp();
        id = _pay(seller, 1 * USD);
    }

    function _deliver() internal {
        vm.prank(seller);
        escrow.markDelivered(id, RECEIPT);
    }

    function _status() internal view returns (CustosEscrow.Status) {
        return escrow.getEscrow(id).status;
    }

    function _assertFeedback(uint8 score, string memory tag) internal view {
        MockReputation.Feedback memory f = rep.lastFeedback();
        assertEq(f.seller, seller);
        assertEq(f.escrowId, id);
        assertEq(f.score, score);
        assertEq(f.tag, tag);
    }

    // ------------------------------------------------------------ wiring

    function test_RevertIf_ReputationZero() public {
        vm.expectRevert(ZeroAddress.selector);
        new CustosEscrow(IFeedbackWriter(address(0)), 1);
    }

    function test_SetFactoryOnlyOnceByDeployer() public {
        CustosEscrow e = new CustosEscrow(rep, 1);
        vm.prank(stranger);
        vm.expectRevert(NotOwner.selector);
        e.setFactory(address(1));
        vm.expectRevert(ZeroAddress.selector);
        e.setFactory(address(0));
        e.setFactory(address(1));
        vm.expectRevert(FactoryAlreadySet.selector);
        e.setFactory(address(2));
    }

    function test_RevertIf_RegisterVaultNotFactory() public {
        vm.prank(stranger);
        vm.expectRevert(NotFactory.selector);
        escrow.registerVault(stranger);
    }

    function test_RevertIf_OpenNotVault() public {
        vm.prank(stranger);
        vm.expectRevert(NotVault.selector);
        escrow.open(agent, seller, address(token), 1, uint64(block.timestamp + 1));
    }

    function test_RevertIf_UnknownEscrow() public {
        vm.expectRevert(abi.encodeWithSelector(UnknownEscrow.selector, 99));
        escrow.refund(99);
    }

    // ------------------------------------------------------------ deliver

    function test_MarkDelivered() public {
        _deliver();
        CustosEscrow.Escrow memory e = escrow.getEscrow(id);
        assertEq(uint8(e.status), uint8(CustosEscrow.Status.Delivered));
        assertEq(e.receiptHash, RECEIPT);
        assertEq(e.reviewEndsAt, block.timestamp + REVIEW_WINDOW);
    }

    function test_RevertIf_MarkDeliveredNotSeller() public {
        vm.prank(stranger);
        vm.expectRevert(NotSeller.selector);
        escrow.markDelivered(id, RECEIPT);
    }

    function test_RevertIf_MarkDeliveredTwice() public {
        _deliver();
        vm.prank(seller);
        vm.expectRevert(abi.encodeWithSelector(BadStatus.selector, id));
        escrow.markDelivered(id, RECEIPT);
    }

    function test_RevertIf_MarkDeliveredLate() public {
        vm.warp(block.timestamp + DELIVERY_WINDOW + 1);
        vm.prank(seller);
        vm.expectRevert(abi.encodeWithSelector(DeliveryDeadlinePassed.selector, id));
        escrow.markDelivered(id, RECEIPT);
    }

    // ------------------------------------------------------------ confirm

    function test_ConfirmPaysSellerAndWritesPositiveFeedback() public {
        _deliver();
        vm.prank(agent);
        escrow.confirm(id);
        assertEq(uint8(_status()), uint8(CustosEscrow.Status.Released));
        assertEq(token.balanceOf(seller), 1 * USD);
        assertEq(token.balanceOf(address(escrow)), 0);
        _assertFeedback(100, "delivered");
    }

    function test_RevertIf_ConfirmNotAgent() public {
        _deliver();
        vm.prank(seller);
        vm.expectRevert(NotEscrowAgent.selector);
        escrow.confirm(id);
    }

    function test_RevertIf_ConfirmBeforeDelivery() public {
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(BadStatus.selector, id));
        escrow.confirm(id);
    }

    // ------------------------------------------------------------ reject

    function test_RejectRefundsVaultAndWritesNegativeFeedback() public {
        uint256 before = token.balanceOf(address(vault));
        _deliver();
        vm.prank(agent);
        escrow.reject(id, keccak256("receipt hash mismatch"));
        assertEq(uint8(_status()), uint8(CustosEscrow.Status.Refunded));
        assertEq(token.balanceOf(address(vault)), before + 1 * USD);
        assertEq(token.balanceOf(seller), 0);
        _assertFeedback(20, "rejected");
    }

    function test_RevertIf_RejectNotAgent() public {
        _deliver();
        vm.prank(stranger);
        vm.expectRevert(NotEscrowAgent.selector);
        escrow.reject(id, bytes32(0));
    }

    function test_RevertIf_RejectBeforeDelivery() public {
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(BadStatus.selector, id));
        escrow.reject(id, bytes32(0));
    }

    function test_RevertIf_RejectAfterReviewWindow() public {
        _deliver();
        vm.warp(block.timestamp + REVIEW_WINDOW + 1);
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(ReviewWindowClosed.selector, id));
        escrow.reject(id, bytes32(0));
    }

    // ------------------------------------------------------------ release

    function test_ReleaseAfterSilentReviewWindow() public {
        _deliver();
        vm.warp(block.timestamp + REVIEW_WINDOW + 1);
        vm.prank(stranger); // anyone, e.g. the keeper
        escrow.release(id);
        assertEq(token.balanceOf(seller), 1 * USD);
        _assertFeedback(100, "delivered");
    }

    function test_RevertIf_ReleaseDuringReviewWindow() public {
        _deliver();
        vm.expectRevert(abi.encodeWithSelector(ReviewWindowOpen.selector, id));
        escrow.release(id);
    }

    function test_RevertIf_ReleaseBeforeDelivery() public {
        vm.expectRevert(abi.encodeWithSelector(BadStatus.selector, id));
        escrow.release(id);
    }

    // ------------------------------------------------------------ refund

    function test_RefundAfterDeadlineWithNoDelivery() public {
        uint256 before = token.balanceOf(address(vault));
        vm.warp(block.timestamp + DELIVERY_WINDOW + 1);
        vm.prank(stranger);
        escrow.refund(id);
        assertEq(uint8(_status()), uint8(CustosEscrow.Status.Refunded));
        assertEq(token.balanceOf(address(vault)), before + 1 * USD);
        _assertFeedback(0, "refunded");
    }

    function test_RevertIf_RefundBeforeDeadline() public {
        vm.expectRevert(abi.encodeWithSelector(DeliveryDeadlineNotPassed.selector, id));
        escrow.refund(id);
    }

    function test_RevertIf_RefundAfterDelivery() public {
        _deliver();
        vm.warp(block.timestamp + DELIVERY_WINDOW + 1);
        vm.expectRevert(abi.encodeWithSelector(BadStatus.selector, id));
        escrow.refund(id);
    }

    // ------------------------------------------------------------ double settle

    function test_RevertIf_DoubleSettle() public {
        _deliver();
        vm.prank(agent);
        escrow.confirm(id);

        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(BadStatus.selector, id));
        escrow.confirm(id);
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(BadStatus.selector, id));
        escrow.reject(id, bytes32(0));
        vm.warp(block.timestamp + 1 days);
        vm.expectRevert(abi.encodeWithSelector(BadStatus.selector, id));
        escrow.release(id);
        vm.expectRevert(abi.encodeWithSelector(BadStatus.selector, id));
        escrow.refund(id);
        assertEq(token.balanceOf(seller), 1 * USD, "paid exactly once");
        assertEq(rep.feedbackCount(), 1, "one review per purchase");
    }

    function test_RevertIf_DoubleRefund() public {
        vm.warp(block.timestamp + DELIVERY_WINDOW + 1);
        escrow.refund(id);
        vm.expectRevert(abi.encodeWithSelector(BadStatus.selector, id));
        escrow.refund(id);
    }

    function test_EscrowFromOtherVaultIsIndependent() public {
        vm.prank(stranger);
        address v2 = factory.createVault(agent);
        assertTrue(escrow.isVault(v2));
        assertEq(escrow.nextId(), 2);
    }
}
