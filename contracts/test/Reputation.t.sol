// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";

import {IdentityRegistry} from "../src/erc8004/IdentityRegistry.sol";
import {ReputationRegistry} from "../src/erc8004/ReputationRegistry.sol";
import {IIdentityRegistry} from "../src/erc8004/interfaces/IIdentityRegistry.sol";
import {IReputationRegistry} from "../src/erc8004/interfaces/IReputationRegistry.sol";
import {CustosReputationAdapter} from "../src/CustosReputationAdapter.sol";
import {ZeroAddress, NotOwner} from "../src/Errors.sol";

/// @dev Minimal ERC-1271 wallet for setAgentWallet tests.
contract MockSmartWallet {
    bool public ok;

    function setOk(bool v) external {
        ok = v;
    }

    function isValidSignature(bytes32, bytes calldata) external view returns (bytes4) {
        return ok ? bytes4(0x1626ba7e) : bytes4(0xffffffff);
    }
}

contract ReputationTest is Test {
    IdentityRegistry identity;
    ReputationRegistry registry;
    CustosReputationAdapter adapter;

    address escrow = makeAddr("escrow");
    address agentOwner = makeAddr("agentOwner");
    address goodSeller = makeAddr("goodSeller");
    address badSeller = makeAddr("badSeller");
    address stranger = makeAddr("stranger");

    uint256 agentId;
    uint256 goodId;
    uint256 badId;

    function setUp() public {
        identity = new IdentityRegistry();
        registry = new ReputationRegistry(address(identity));
        adapter = new CustosReputationAdapter(identity, registry);
        adapter.setEscrow(escrow);

        vm.prank(agentOwner);
        agentId = identity.register("ipfs://agent.json");
        vm.prank(goodSeller);
        goodId = identity.register("ipfs://seller-good.json");
        vm.prank(badSeller);
        badId = identity.register("ipfs://seller-bad.json");

        vm.prank(goodSeller);
        adapter.linkSeller(goodId);
        vm.prank(badSeller);
        adapter.linkSeller(badId);
    }

    function _feedback(address seller, uint256 escrowId, uint8 score, string memory tag) internal {
        vm.prank(escrow);
        adapter.recordFeedback(seller, escrowId, score, tag);
    }

    // ------------------------------------------------------------ identity registry

    function test_RegisterAssignsIdsAndCards() public view {
        assertEq(agentId, 1);
        assertEq(goodId, 2);
        assertEq(badId, 3);
        assertEq(identity.totalAgents(), 3);
        assertEq(identity.ownerOf(goodId), goodSeller);
        assertEq(identity.tokenURI(goodId), "ipfs://seller-good.json");
        assertEq(identity.getAgentWallet(goodId), goodSeller, "agentWallet defaults to owner");
    }

    function test_RegisterEmitsEvent() public {
        vm.expectEmit(true, true, false, true);
        emit IIdentityRegistry.Registered(4, "ipfs://x", stranger);
        vm.prank(stranger);
        identity.register("ipfs://x");
    }

    function test_RegisterWithMetadata() public {
        IIdentityRegistry.MetadataEntry[] memory md = new IIdentityRegistry.MetadataEntry[](1);
        md[0] = IIdentityRegistry.MetadataEntry("price", abi.encode(uint256(500_000)));
        vm.prank(stranger);
        uint256 id = identity.register("ipfs://x", md);
        assertEq(abi.decode(identity.getMetadata(id, "price"), (uint256)), 500_000);
    }

    function test_RegisterWithoutURIThenSet() public {
        vm.startPrank(stranger);
        uint256 id = identity.register();
        vm.expectEmit(true, true, false, true);
        emit IIdentityRegistry.URIUpdated(id, "ipfs://later", stranger);
        identity.setAgentURI(id, "ipfs://later");
        vm.stopPrank();
        assertEq(identity.tokenURI(id), "ipfs://later");
    }

    function test_RevertIf_SetURINotOwner() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IdentityRegistry.NotAgentOwner.selector, goodId));
        identity.setAgentURI(goodId, "ipfs://hijack");
    }

    function test_OperatorCanSetMetadata() public {
        vm.prank(goodSeller);
        identity.setApprovalForAll(stranger, true);
        vm.prank(stranger);
        identity.setMetadata(goodId, "k", "v");
        assertEq(identity.getMetadata(goodId, "k"), bytes("v"));
    }

    function test_RevertIf_ReservedAgentWalletKey() public {
        vm.prank(goodSeller);
        vm.expectRevert(IdentityRegistry.ReservedMetadataKey.selector);
        identity.setMetadata(goodId, "agentWallet", abi.encode(stranger));
    }

    function test_SetAgentWalletWithEIP712Signature() public {
        (address w, uint256 pk) = makeAddrAndKey("newWallet");
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 structHash = keccak256(abi.encode(identity.AGENT_WALLET_TYPEHASH(), goodId, w, deadline));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", identity.domainSeparator(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, digest);

        vm.prank(goodSeller);
        identity.setAgentWallet(goodId, w, deadline, abi.encodePacked(r, s, v));
        assertEq(identity.getAgentWallet(goodId), w);
        assertEq(abi.decode(identity.getMetadata(goodId, "agentWallet"), (address)), w);

        vm.prank(goodSeller);
        identity.unsetAgentWallet(goodId);
        assertEq(identity.getAgentWallet(goodId), goodSeller);
    }

    function test_SetAgentWalletERC1271() public {
        MockSmartWallet sw = new MockSmartWallet();
        vm.prank(goodSeller);
        vm.expectRevert(IdentityRegistry.InvalidWalletSignature.selector);
        identity.setAgentWallet(goodId, address(sw), block.timestamp, "");
        sw.setOk(true);
        vm.prank(goodSeller);
        identity.setAgentWallet(goodId, address(sw), block.timestamp, "");
        assertEq(identity.getAgentWallet(goodId), address(sw));
    }

    function test_RevertIf_AgentWalletSignatureExpired() public {
        vm.prank(goodSeller);
        vm.expectRevert(IdentityRegistry.SignatureExpired.selector);
        identity.setAgentWallet(goodId, stranger, block.timestamp - 1, "");
    }

    function test_AgentWalletClearedOnTransfer() public {
        MockSmartWallet sw = new MockSmartWallet();
        sw.setOk(true);
        vm.startPrank(goodSeller);
        identity.setAgentWallet(goodId, address(sw), block.timestamp, "");
        identity.transferFrom(goodSeller, stranger, goodId);
        vm.stopPrank();
        assertEq(identity.getAgentWallet(goodId), stranger);
    }

    // ------------------------------------------------------------ reputation registry (spec behaviour)

    function test_RegistryWiring() public {
        assertEq(registry.getIdentityRegistry(), address(identity));
        vm.expectRevert(ReputationRegistry.AlreadyInitialized.selector);
        registry.initialize(address(1));
    }

    function test_GiveFeedbackStoresAndEmits() public {
        vm.expectEmit(true, true, true, true);
        emit IReputationRegistry.NewFeedback(goodId, stranger, 1, 87, 0, "quality", "quality", "fast", "/weather", "ipfs://f", bytes32(0));
        vm.prank(stranger);
        registry.giveFeedback(goodId, 87, 0, "quality", "fast", "/weather", "ipfs://f", bytes32(0));

        (int128 v, uint8 d, string memory t1, string memory t2, bool revoked) = registry.readFeedback(goodId, stranger, 1);
        assertEq(v, 87);
        assertEq(d, 0);
        assertEq(t1, "quality");
        assertEq(t2, "fast");
        assertFalse(revoked);
        assertEq(registry.getLastIndex(goodId, stranger), 1);
        assertEq(registry.getClients(goodId)[0], stranger);
    }

    function test_RevertIf_SelfFeedback() public {
        vm.prank(goodSeller);
        vm.expectRevert(ReputationRegistry.SelfFeedback.selector);
        registry.giveFeedback(goodId, 100, 0, "", "", "", "", bytes32(0));
    }

    function test_RevertIf_FeedbackUnknownAgent() public {
        vm.expectRevert(abi.encodeWithSelector(ReputationRegistry.UnknownAgent.selector, 99));
        registry.giveFeedback(99, 1, 0, "", "", "", "", bytes32(0));
        vm.expectRevert(abi.encodeWithSelector(ReputationRegistry.UnknownAgent.selector, 0));
        registry.giveFeedback(0, 1, 0, "", "", "", "", bytes32(0));
    }

    function test_RevertIf_BadDecimals() public {
        vm.expectRevert(ReputationRegistry.BadDecimals.selector);
        registry.giveFeedback(goodId, 1, 19, "", "", "", "", bytes32(0));
    }

    function test_RevokeAndSummary() public {
        vm.startPrank(stranger);
        registry.giveFeedback(goodId, 100, 0, "a", "", "", "", bytes32(0));
        registry.giveFeedback(goodId, 50, 0, "a", "", "", "", bytes32(0));
        registry.giveFeedback(goodId, 9_000, 2, "b", "", "", "", bytes32(0)); // 90.00
        vm.stopPrank();

        address[] memory c = new address[](1);
        c[0] = stranger;
        (uint64 n, int128 avg, uint8 dec) = registry.getSummary(goodId, c, "", "");
        assertEq(n, 3);
        assertEq(dec, 2);
        assertEq(avg, 8_000); // (10000 + 5000 + 9000) / 3 = 80.00

        (n, avg,) = registry.getSummary(goodId, c, "a", "");
        assertEq(n, 2);
        assertEq(avg, 75);

        vm.expectEmit(true, true, true, false);
        emit IReputationRegistry.FeedbackRevoked(goodId, stranger, 2);
        vm.prank(stranger);
        registry.revokeFeedback(goodId, 2);
        (n, avg,) = registry.getSummary(goodId, c, "a", "");
        assertEq(n, 1);
        assertEq(avg, 100);

        (address[] memory cl,,,,,, bool[] memory rv) = registry.readAllFeedback(goodId, c, "", "", true);
        assertEq(cl.length, 3);
        assertTrue(rv[1]);
        (cl,,,,,,) = registry.readAllFeedback(goodId, new address[](0), "", "", false);
        assertEq(cl.length, 2);
    }

    function test_RevertIf_SummaryWithoutClients() public {
        vm.expectRevert(ReputationRegistry.EmptyClients.selector);
        registry.getSummary(goodId, new address[](0), "", "");
    }

    function test_RevertIf_UnknownFeedback() public {
        vm.expectRevert(ReputationRegistry.UnknownFeedback.selector);
        registry.readFeedback(goodId, stranger, 1);
        vm.expectRevert(ReputationRegistry.UnknownFeedback.selector);
        registry.revokeFeedback(goodId, 0);
    }

    function test_AppendResponse() public {
        vm.prank(stranger);
        registry.giveFeedback(goodId, 10, 0, "", "", "", "", bytes32(0));
        vm.expectEmit(true, true, true, true);
        emit IReputationRegistry.ResponseAppended(goodId, stranger, 1, goodSeller, "ipfs://reply", bytes32(0));
        vm.prank(goodSeller);
        registry.appendResponse(goodId, stranger, 1, "ipfs://reply", bytes32(0));
        address[] memory r = new address[](1);
        r[0] = goodSeller;
        assertEq(registry.getResponseCount(goodId, stranger, 1, r), 1);
    }

    // ------------------------------------------------------------ Custos adapter

    function test_AdapterWiring() public {
        CustosReputationAdapter a = new CustosReputationAdapter(identity, registry);
        vm.prank(stranger);
        vm.expectRevert(NotOwner.selector);
        a.setEscrow(escrow);
        vm.expectRevert(ZeroAddress.selector);
        a.setEscrow(address(0));
        a.setEscrow(escrow);
        vm.expectRevert(CustosReputationAdapter.EscrowAlreadySet.selector);
        a.setEscrow(escrow);
        vm.expectRevert(ZeroAddress.selector);
        new CustosReputationAdapter(IdentityRegistry(address(0)), registry);
    }

    function test_LinkSellerOnlyFromAgentWallet() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(CustosReputationAdapter.NotAgentWallet.selector, goodId));
        adapter.linkSeller(goodId);
        assertEq(adapter.agentIdOf(goodSeller), goodId);
    }

    function test_OnlyEscrowCanWriteFeedback() public {
        vm.prank(stranger);
        vm.expectRevert(CustosReputationAdapter.NotEscrow.selector);
        adapter.recordFeedback(badSeller, 1, 100, "delivered");

        vm.prank(badSeller); // the seller cannot review itself either
        vm.expectRevert(CustosReputationAdapter.NotEscrow.selector);
        adapter.recordFeedback(badSeller, 1, 100, "delivered");
    }

    function test_RevertIf_FeedbackForUnregisteredSeller() public {
        vm.prank(escrow);
        vm.expectRevert(abi.encodeWithSelector(CustosReputationAdapter.SellerNotRegistered.selector, stranger));
        adapter.recordFeedback(stranger, 1, 100, "delivered");
    }

    function test_NewSellerScores50_UnregisteredScores0() public view {
        assertEq(adapter.scoreOf(goodSeller), 50);
        assertEq(adapter.scoreOf(stranger), 0);
    }

    function test_ConfirmRaisesScore_RefundDropsScore() public {
        _feedback(goodSeller, 1, 100, "delivered");
        assertEq(adapter.scoreOf(goodSeller), 62); // (100 + 150) / 4
        _feedback(goodSeller, 2, 100, "delivered");
        assertEq(adapter.scoreOf(goodSeller), 70); // (200 + 150) / 5

        _feedback(badSeller, 3, 0, "refunded");
        assertEq(adapter.scoreOf(badSeller), 37); // 150 / 4
        _feedback(badSeller, 4, 0, "refunded");
        assertEq(adapter.scoreOf(badSeller), 30); // 150 / 5
        _feedback(badSeller, 5, 20, "rejected");
        assertEq(adapter.scoreOf(badSeller), 28); // 170 / 6
    }

    function test_AdapterFeedbackLandsInERC8004Registry() public {
        vm.expectEmit(true, true, true, true, address(adapter));
        emit CustosReputationAdapter.FeedbackRecorded(badId, badSeller, 7, 0, "refunded");
        _feedback(badSeller, 7, 0, "refunded");

        (int128 v,, string memory t1, string memory t2,) = registry.readFeedback(badId, address(adapter), 1);
        assertEq(v, 0);
        assertEq(t1, "custos");
        assertEq(t2, "refunded");

        address[] memory c = new address[](1);
        c[0] = address(adapter);
        (uint64 n,,) = registry.getSummary(badId, c, "custos", "");
        assertEq(n, 1);
    }

    /// @notice Fake reviews written straight to the open registry do not move a Custos score.
    function test_FakeReviewsIgnoredByCustos() public {
        vm.startPrank(stranger);
        for (uint256 i; i < 10; i++) {
            registry.giveFeedback(badId, 100, 0, "custos", "delivered", "", "", bytes32(0));
        }
        vm.stopPrank();
        assertEq(adapter.scoreOf(badSeller), 50);
    }

    function testFuzz_ScoreAlwaysWithin0And100(uint8[20] memory scores) public {
        for (uint256 i; i < scores.length; i++) {
            _feedback(goodSeller, i, uint8(bound(scores[i], 0, 100)), "x");
            uint8 s = adapter.scoreOf(goodSeller);
            assertLe(s, 100);
        }
    }
}
