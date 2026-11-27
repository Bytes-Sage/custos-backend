// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";

import {IReputationReader, IFeedbackWriter} from "./interfaces/IReputationReader.sol";
import {IdentityRegistry} from "./erc8004/IdentityRegistry.sol";
import {ReputationRegistry} from "./erc8004/ReputationRegistry.sol";
import {ZeroAddress, NotOwner} from "./Errors.sol";

/// @title CustosReputationAdapter
/// @notice Bridges Custos to ERC-8004:
///   - seller wallet address -> ERC-8004 agentId (a SellerDirectory)
///   - CustosEscrow -> ReputationRegistry.giveFeedback (only the escrow may write, so every review is a paid purchase)
///   - agentId -> 0-100 score for the vault
///
/// Score = Bayesian average with a "new seller" prior of 50 weighted as 3 reviews:
///     score = (sumOfFeedback + 50 * 3) / (reviews + 3)
/// A new seller starts at 50 and each settled purchase moves the score, so a cheater falls fast
/// while one bad review can't destroy an established seller.
contract CustosReputationAdapter is IReputationReader, IFeedbackWriter {
    using Strings for uint256;

    uint8 public constant NEW_SELLER_SCORE = 50;
    uint8 public constant PRIOR_WEIGHT = 3;
    string public constant TAG = "custos";

    IdentityRegistry public immutable identity;
    ReputationRegistry public immutable registry;
    address public immutable deployer;
    address public escrow;

    mapping(address seller => uint256 agentId) public agentIdOf;
    mapping(uint256 agentId => uint256) public reviewCount;
    mapping(uint256 agentId => uint256) public reviewSum;

    error NotEscrow();
    error EscrowAlreadySet();
    error NotAgentWallet(uint256 agentId);
    error SellerNotRegistered(address seller);

    event EscrowSet(address escrow);
    event SellerLinked(address indexed seller, uint256 indexed agentId);
    event FeedbackRecorded(uint256 indexed agentId, address indexed seller, uint256 indexed escrowId, uint8 score, string tag);

    constructor(IdentityRegistry identity_, ReputationRegistry registry_) {
        if (address(identity_) == address(0) || address(registry_) == address(0)) revert ZeroAddress();
        identity = identity_;
        registry = registry_;
        deployer = msg.sender;
    }

    /// @notice One-time: authorise CustosEscrow as the only feedback writer.
    function setEscrow(address escrow_) external {
        if (msg.sender != deployer) revert NotOwner();
        if (escrow != address(0)) revert EscrowAlreadySet();
        if (escrow_ == address(0)) revert ZeroAddress();
        escrow = escrow_;
        emit EscrowSet(escrow_);
    }

    /// @notice A seller links its paying wallet to its ERC-8004 identity. Must be called from that identity's agentWallet.
    function linkSeller(uint256 agentId) external {
        if (identity.getAgentWallet(agentId) != msg.sender) revert NotAgentWallet(agentId);
        agentIdOf[msg.sender] = agentId;
        emit SellerLinked(msg.sender, agentId);
    }

    // ------------------------------------------------------------ IFeedbackWriter (escrow only)

    function recordFeedback(address seller, uint256 escrowId, uint8 score, string calldata tag) external {
        if (msg.sender != escrow) revert NotEscrow();
        uint256 agentId = agentIdOf[seller];
        if (agentId == 0) revert SellerNotRegistered(seller);

        reviewCount[agentId] += 1;
        reviewSum[agentId] += score;

        registry.giveFeedback(
            agentId,
            int128(uint128(score)),
            0,
            TAG,
            tag,
            "",
            string.concat("custos-escrow:", escrowId.toString()),
            keccak256(abi.encode(escrow, escrowId))
        );
        emit FeedbackRecorded(agentId, seller, escrowId, score, tag);
    }

    // ------------------------------------------------------------ IReputationReader

    /// @notice 0 for an unregistered seller (Custos only pays ERC-8004 identities when minSellerScore > 0).
    function scoreOf(address seller) external view returns (uint8) {
        uint256 agentId = agentIdOf[seller];
        if (agentId == 0) return 0;
        return scoreOfAgent(agentId);
    }

    function scoreOfAgent(uint256 agentId) public view returns (uint8) {
        uint256 n = reviewCount[agentId];
        return uint8((reviewSum[agentId] + uint256(NEW_SELLER_SCORE) * PRIOR_WEIGHT) / (n + PRIOR_WEIGHT));
    }
}
