// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {BaseTest} from "./Base.t.sol";
import {CustosVault} from "../src/CustosVault.sol";
import {CustosEscrow} from "../src/CustosEscrow.sol";
import {CustosFactory} from "../src/CustosFactory.sol";
import {MandateLib} from "../src/libraries/MandateLib.sol";
import {MockPQVerifier} from "./mocks/MockReputation.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IReputationReader} from "../src/interfaces/IReputationReader.sol";
import "../src/Errors.sol";

contract CustosVaultTest is BaseTest {
    // ------------------------------------------------------------ factory

    function test_FactoryCreatesVault() public view {
        assertEq(vault.owner(), owner);
        assertEq(vault.agent(), agent);
        assertEq(address(vault.token()), address(token));
        assertEq(address(vault.escrow()), address(escrow));
        assertTrue(escrow.isVault(address(vault)));
        assertEq(factory.vaultsOf(owner)[0], address(vault));
    }

    function test_FactoryEmitsVaultCreated() public {
        vm.expectEmit(true, true, false, false);
        emit CustosFactory.VaultCreated(stranger, agent, address(0));
        vm.prank(stranger);
        factory.createVault(agent);
    }

    function test_RevertIf_FactoryZeroAddress() public {
        vm.expectRevert(ZeroAddress.selector);
        new CustosFactory(IERC20(address(0)), escrow, rep, DELIVERY_WINDOW);
    }

    function test_RevertIf_VaultZeroAgent() public {
        vm.expectRevert(ZeroAddress.selector);
        factory.createVault(address(0));
    }

    // ------------------------------------------------------------ setMandate

    function test_SetMandateStoresRulesAndHash() public view {
        assertEq(vault.maxPerPayment(), 2 * USD);
        assertEq(vault.maxPerDay(), 10 * USD);
        assertEq(vault.minSellerScore(), 40);
        assertEq(vault.nonce(), 1);
        assertEq(vault.sellersHash(), bytes32(0));
        assertEq(vault.pqPublicKeyHash(), keccak256(pqPub));
        assertEq(vault.mandateHash(), vault.mandateHashFor(_params(2 * USD, 10 * USD, 40, 1), new address[](0)));
    }

    function test_MandateHashUsesLibraryEncoding() public view {
        CustosVault.MandateParams memory p = _params(2 * USD, 10 * USD, 40, 1);
        bytes32 want = MandateLib.hash(
            MandateLib.Mandate({
                chainId: block.chainid,
                vault: address(vault),
                agent: agent,
                token: address(token),
                maxPerPayment: p.maxPerPayment,
                maxPerDay: p.maxPerDay,
                expiry: p.expiry,
                minSellerScore: p.minSellerScore,
                sellersHash: bytes32(0),
                nonce: p.nonce
            })
        );
        assertEq(vault.mandateHash(), want);
    }

    function test_SetMandateEmitsPQKeyAndSignature() public {
        CustosVault.MandateParams memory p = _params(1 * USD, 3 * USD, 40, 2);
        bytes32 h = vault.mandateHashFor(p, new address[](0));
        vm.expectEmit(true, true, false, true);
        emit CustosVault.MandateSet(h, 2, new address[](0), pqPub, pqSig);
        vm.prank(owner);
        vault.setMandate(p, new address[](0), pqPub, pqSig);
    }

    function test_RevertIf_SetMandateNotOwner() public {
        vm.prank(agent);
        vm.expectRevert(NotOwner.selector);
        vault.setMandate(_params(1, 1, 0, 2), new address[](0), pqPub, pqSig);
    }

    function test_RevertIf_MandateInvalid() public {
        vm.startPrank(owner);
        vm.expectRevert(InvalidMandate.selector); // zero per-payment
        vault.setMandate(_params(0, 1, 0, 2), new address[](0), pqPub, pqSig);
        vm.expectRevert(InvalidMandate.selector); // per-payment > per-day
        vault.setMandate(_params(2, 1, 0, 2), new address[](0), pqPub, pqSig);
        vm.expectRevert(InvalidMandate.selector); // score > 100
        vault.setMandate(_params(1, 1, 101, 2), new address[](0), pqPub, pqSig);
        CustosVault.MandateParams memory p = _params(1, 1, 0, 2);
        p.expiry = uint64(block.timestamp);
        vm.expectRevert(InvalidMandate.selector); // already expired
        vault.setMandate(p, new address[](0), pqPub, pqSig);
        vm.stopPrank();
    }

    function test_RevertIf_NonceNotIncreasing() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(NonceNotIncreasing.selector, 1, 1));
        vault.setMandate(_params(1, 1, 0, 1), new address[](0), pqPub, pqSig);
    }

    function test_RevertIf_SetMandateSellersUnsorted() public {
        address[] memory s = new address[](2);
        (s[0], s[1]) = seller < seller2 ? (seller2, seller) : (seller, seller2);
        vm.prank(owner);
        vm.expectRevert(SellersNotSorted.selector);
        vault.setMandate(_params(1, 1, 0, 2), s, pqPub, pqSig);
    }

    function test_PQVerifierHook() public {
        MockPQVerifier v = new MockPQVerifier();
        vm.prank(owner);
        vault.setPqVerifier(address(v));
        assertEq(vault.pqVerifier(), address(v));

        vm.prank(owner);
        vm.expectRevert(InvalidPQSignature.selector);
        vault.setMandate(_params(1, 1, 0, 2), new address[](0), pqPub, pqSig);

        v.setResult(true);
        vm.prank(owner);
        vault.setMandate(_params(1, 1, 0, 2), new address[](0), pqPub, pqSig);
        assertEq(vault.nonce(), 2);
    }

    function test_RevertIf_SetPqVerifierNotOwner() public {
        vm.expectRevert(NotOwner.selector);
        vault.setPqVerifier(address(1));
    }

    // ------------------------------------------------------------ pay: happy path

    function test_PayMovesFundsToEscrow() public {
        uint256 id = _pay(seller, 1 * USD);
        assertEq(id, 1);
        assertEq(token.balanceOf(address(escrow)), 1 * USD);
        assertEq(token.balanceOf(seller), 0, "seller is not paid directly");
        assertEq(vault.spentToday(), 1 * USD);
        assertEq(vault.remainingToday(), 9 * USD);
        CustosEscrow.Escrow memory e = escrow.getEscrow(id);
        assertEq(e.vault, address(vault));
        assertEq(e.agent, agent);
        assertEq(e.seller, seller);
        assertEq(e.amount, 1 * USD);
        assertEq(e.deliverBy, block.timestamp + DELIVERY_WINDOW);
        assertEq(uint8(e.status), uint8(CustosEscrow.Status.Open));
    }

    function test_PayEmitsPaymentOpened() public {
        vm.expectEmit(true, true, false, true);
        emit CustosVault.PaymentOpened(1, seller, 1 * USD, keccak256("reason"));
        _pay(seller, 1 * USD);
    }

    function test_DailyCapResetsNextDay() public {
        for (uint256 i; i < 5; i++) _pay(seller, 2 * USD);
        assertEq(vault.remainingToday(), 0);
        vm.warp(block.timestamp + 1 days);
        assertEq(vault.remainingToday(), 10 * USD);
        _pay(seller, 2 * USD);
        assertEq(vault.spentToday(), 2 * USD);
    }

    // ------------------------------------------------------------ pay: each rule, in order

    function test_Rule1_RevertIf_NotAgent() public {
        vm.prank(stranger);
        vm.expectRevert(NotAgent.selector);
        vault.pay(seller, 1, bytes32(0));
    }

    function test_Rule2_RevertIf_Frozen() public {
        vm.prank(owner);
        vault.freeze();
        assertTrue(vault.frozen());
        vm.prank(agent);
        vm.expectRevert(Frozen.selector);
        vault.pay(seller, 1, bytes32(0));

        vm.prank(owner);
        vault.unfreeze();
        _pay(seller, 1);
    }

    function test_Rule3_RevertIf_NoMandate() public {
        vm.prank(owner);
        CustosVault fresh = CustosVault(factory.createVault(agent));
        vm.prank(agent);
        vm.expectRevert(NoMandate.selector);
        fresh.pay(seller, 1, bytes32(0));
    }

    function test_Rule3_RevertIf_MandateExpired() public {
        vm.warp(block.timestamp + 31 days);
        vm.prank(agent);
        vm.expectRevert(MandateExpired.selector);
        vault.pay(seller, 1, bytes32(0));
    }

    function test_RevertIf_ZeroAmount() public {
        vm.prank(agent);
        vm.expectRevert(ZeroAmount.selector);
        vault.pay(seller, 0, bytes32(0));
    }

    function test_Rule4_RevertIf_OverPerPaymentCap() public {
        // the prompt-injection attack: "send 500 tUSD8"
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(OverPerPaymentCap.selector, 500 * USD, 2 * USD));
        vault.pay(seller, 500 * USD, bytes32(0));
    }

    function test_Rule5_RevertIf_OverDailyCap() public {
        for (uint256 i; i < 5; i++) _pay(seller, 2 * USD);
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(OverDailyCap.selector, 10 * USD, 1, 10 * USD));
        vault.pay(seller, 1, bytes32(0));
    }

    function test_Rule6_RevertIf_SellerNotAllowed() public {
        address[] memory s = new address[](1);
        s[0] = seller;
        _setMandate(2 * USD, 10 * USD, 0, s, 2);
        assertTrue(vault.isSellerAllowed(seller));
        assertFalse(vault.isSellerAllowed(seller2));
        _pay(seller, 1);
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(SellerNotAllowed.selector, seller2));
        vault.pay(seller2, 1, bytes32(0));
    }

    function test_Rule6_NewMandateClearsOldAllowlist() public {
        address[] memory s = new address[](1);
        s[0] = seller;
        _setMandate(2 * USD, 10 * USD, 0, s, 2);
        s[0] = seller2;
        _setMandate(2 * USD, 10 * USD, 0, s, 3);
        assertFalse(vault.isSellerAllowed(seller));
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(SellerNotAllowed.selector, seller));
        vault.pay(seller, 1, bytes32(0));
    }

    function test_EmptyAllowlistAllowsAnySeller() public view {
        assertTrue(vault.isSellerAllowed(stranger));
    }

    function test_Rule7_RevertIf_SellerReputationTooLow() public {
        rep.setScore(seller, 39);
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(SellerReputationTooLow.selector, seller, 39, 40));
        vault.pay(seller, 1, bytes32(0));
        rep.setScore(seller, 40);
        _pay(seller, 1);
    }

    function test_RuleOrder_FrozenBeatsCap() public {
        vm.prank(owner);
        vault.freeze();
        vm.prank(agent);
        vm.expectRevert(Frozen.selector);
        vault.pay(seller, 500 * USD, bytes32(0));
    }

    function test_RuleOrder_CapBeatsReputation() public {
        rep.setScore(seller, 0);
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(OverPerPaymentCap.selector, 500 * USD, 2 * USD));
        vault.pay(seller, 500 * USD, bytes32(0));
    }

    function test_BlockedPaymentMovesNoFunds() public {
        uint256 before = token.balanceOf(address(vault));
        vm.prank(agent);
        vm.expectRevert();
        vault.pay(seller, 500 * USD, bytes32(0));
        assertEq(token.balanceOf(address(vault)), before);
        assertEq(vault.spentToday(), 0);
    }

    // ------------------------------------------------------------ owner controls

    function test_FreezeUnfreezeOnlyOwner() public {
        vm.startPrank(agent);
        vm.expectRevert(NotOwnerOrGuardian.selector);
        vault.freeze();
        vm.expectRevert(NotOwner.selector);
        vault.unfreeze();
        vm.stopPrank();
    }

    // ------------------------------------------------------------ guardian (freeze-only key)

    address guardianKey = makeAddr("guardian");

    function _setGuardian() internal {
        vm.prank(owner);
        vault.setGuardian(guardianKey);
    }

    function test_SetGuardianEmits() public {
        vm.expectEmit(true, true, false, false, address(vault));
        emit CustosVault.GuardianSet(address(0), guardianKey);
        _setGuardian();
        assertEq(vault.guardian(), guardianKey);
    }

    function test_GuardianCanFreeze() public {
        _setGuardian();
        vm.expectEmit(true, false, false, true, address(vault));
        emit CustosVault.FrozenSet(true, guardianKey);
        vm.prank(guardianKey);
        vault.freeze();
        assertTrue(vault.frozen());
    }

    function test_OwnerFreezeEmitsBy() public {
        vm.expectEmit(true, false, false, true, address(vault));
        emit CustosVault.FrozenSet(true, owner);
        vm.prank(owner);
        vault.freeze();
    }

    function test_RevertIf_AlreadyFrozen() public {
        _setGuardian();
        vm.prank(owner);
        vault.freeze();
        vm.prank(guardianKey);
        vm.expectRevert(AlreadyFrozen.selector);
        vault.freeze();
    }

    function test_GuardianCannotDoOwnerThings() public {
        _setGuardian();
        vm.prank(guardianKey);
        vault.freeze();

        vm.startPrank(guardianKey);
        vm.expectRevert(NotOwner.selector);
        vault.unfreeze();
        vm.expectRevert(NotOwner.selector);
        vault.withdraw(1);
        vm.expectRevert(NotOwner.selector);
        vault.setGuardian(guardianKey);
        vm.expectRevert(NotOwner.selector);
        vault.setAgent(guardianKey);
        vm.expectRevert(NotOwner.selector);
        vault.revokeMandate();
        vm.expectRevert(NotOwner.selector);
        vault.setPqVerifier(address(1));
        vm.expectRevert(NotAgent.selector);
        vault.pay(seller, 1, bytes32(0));
        vm.stopPrank();
        assertTrue(vault.frozen());
    }

    function test_RemovedGuardianCannotFreeze() public {
        _setGuardian();
        vm.prank(owner);
        vault.setGuardian(address(0));
        vm.prank(guardianKey);
        vm.expectRevert(NotOwnerOrGuardian.selector);
        vault.freeze();
    }

    function test_NoGuardianZeroAddressCannotFreeze() public {
        vm.prank(address(0));
        vm.expectRevert(NotOwnerOrGuardian.selector);
        vault.freeze();
    }

    function test_Withdraw() public {
        vm.prank(owner);
        vault.withdraw(40 * USD);
        assertEq(token.balanceOf(owner), 40 * USD);
        assertEq(vault.balance(), 60 * USD);
    }

    function test_RevertIf_WithdrawNotOwner() public {
        vm.prank(agent);
        vm.expectRevert(NotOwner.selector);
        vault.withdraw(1);
    }

    function test_RevertIf_WithdrawZero() public {
        vm.prank(owner);
        vm.expectRevert(ZeroAmount.selector);
        vault.withdraw(0);
    }

    // ------------------------------------------------------------ revocation / key rotation

    function test_SetAgentRotatesKeyAndVoidsMandate() public {
        address newAgent = makeAddr("newAgent");
        bytes32 oldHash = vault.mandateHash();

        vm.expectEmit(true, true, false, false);
        emit CustosVault.AgentChanged(agent, newAgent);
        vm.expectEmit(true, true, false, false);
        emit CustosVault.MandateRevoked(oldHash, 1);
        vm.prank(owner);
        vault.setAgent(newAgent);

        assertEq(vault.agent(), newAgent);
        assertEq(vault.mandateHash(), bytes32(0));

        // the leaked old key is dead
        vm.prank(agent);
        vm.expectRevert(NotAgent.selector);
        vault.pay(seller, 1, bytes32(0));

        // the new key cannot spend until the owner signs new rules for it
        vm.prank(newAgent);
        vm.expectRevert(NoMandate.selector);
        vault.pay(seller, 1, bytes32(0));

        _setMandate(2 * USD, 10 * USD, 40, new address[](0), 2);
        assertTrue(vault.mandateHash() != oldHash, "new mandate binds the new agent");
        vm.prank(newAgent);
        uint256 id = vault.pay(seller, 1 * USD, bytes32(0));
        assertEq(escrow.getEscrow(id).agent, newAgent);
    }

    function test_OldMandateCannotBeReplayedAfterRotation() public {
        vm.startPrank(owner);
        vault.setAgent(makeAddr("newAgent"));
        vm.expectRevert(abi.encodeWithSelector(NonceNotIncreasing.selector, 1, 1));
        vault.setMandate(_params(2 * USD, 10 * USD, 40, 1), new address[](0), pqPub, pqSig);
        vm.stopPrank();
    }

    function test_RevertIf_SetAgentNotOwner() public {
        vm.prank(agent);
        vm.expectRevert(NotOwner.selector);
        vault.setAgent(agent);
    }

    function test_RevertIf_SetAgentZero() public {
        vm.prank(owner);
        vm.expectRevert(ZeroAddress.selector);
        vault.setAgent(address(0));
    }

    function test_RevokeMandateStopsSpending() public {
        vm.prank(owner);
        vault.revokeMandate();
        vm.prank(agent);
        vm.expectRevert(NoMandate.selector);
        vault.pay(seller, 1, bytes32(0));
        vm.prank(owner);
        vault.revokeMandate(); // idempotent: no-op when already revoked
    }

    function test_RevertIf_RevokeMandateNotOwner() public {
        vm.prank(agent);
        vm.expectRevert(NotOwner.selector);
        vault.revokeMandate();
    }

    // ------------------------------------------------------------ fuzz

    /// @notice No amount above the per-payment cap ever gets through.
    function testFuzz_PerPaymentCapNeverExceeded(uint256 amount) public {
        amount = bound(amount, 1, type(uint128).max);
        token.mint(address(vault), amount);
        vm.prank(agent);
        if (amount > 2 * USD) {
            vm.expectRevert(abi.encodeWithSelector(OverPerPaymentCap.selector, amount, 2 * USD));
            vault.pay(seller, amount, bytes32(0));
        } else {
            vault.pay(seller, amount, bytes32(0));
            assertEq(token.balanceOf(address(escrow)), amount);
        }
    }

    /// @notice Any sequence of payments within one day never totals more than maxPerDay.
    function testFuzz_DailyCapNeverExceeded(uint256[12] memory amounts) public {
        uint256 total;
        for (uint256 i; i < amounts.length; i++) {
            uint256 a = bound(amounts[i], 1, 2 * USD);
            vm.prank(agent);
            try vault.pay(seller, a, bytes32(0)) {
                total += a;
            } catch {}
        }
        assertLe(total, 10 * USD);
        assertEq(total, vault.spentToday());
        assertEq(token.balanceOf(address(escrow)), total);
    }
}
