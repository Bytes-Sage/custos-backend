// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IFeedbackWriter} from "./interfaces/IReputationReader.sol";
import "./Errors.sol";

/// @title CustosEscrow
/// @notice Holds each agent payment until the seller delivers. Shared by all vaults.
///         The only contract allowed to write reputation feedback, so every review is tied to a real, paid purchase.
///
/// Status flow: Open -> Delivered -> Released      (confirm, or release after the review window)
///              Open -> Refunded                    (refund after deliverBy with no delivery)
///              Delivered -> Refunded               (agent rejects inside the review window)
contract CustosEscrow is ReentrancyGuard {
    using SafeERC20 for IERC20;

    enum Status {
        None,
        Open,
        Delivered,
        Released,
        Refunded
    }

    struct Escrow {
        address vault;
        address agent;
        address seller;
        address token;
        uint256 amount;
        uint64 deliverBy;
        uint64 reviewEndsAt;
        Status status;
        bytes32 receiptHash;
    }

    uint8 public constant SCORE_DELIVERED = 100;
    uint8 public constant SCORE_REJECTED = 20;
    uint8 public constant SCORE_REFUNDED = 0;

    IFeedbackWriter public immutable reputation;
    uint64 public immutable reviewWindow;
    address public immutable deployer;

    address public factory;
    mapping(address => bool) public isVault;
    mapping(uint256 => Escrow) internal _escrows;
    uint256 public nextId = 1;

    event FactorySet(address factory);
    event VaultRegistered(address indexed vault);
    event EscrowOpened(
        uint256 indexed id, address indexed vault, address indexed seller, address agent, uint256 amount, uint64 deliverBy
    );
    event EscrowDelivered(uint256 indexed id, bytes32 receiptHash, uint64 reviewEndsAt);
    event EscrowReleased(uint256 indexed id, address indexed seller, uint256 amount, bool byAgent);
    event EscrowRefunded(uint256 indexed id, address indexed vault, uint256 amount, bool rejected, bytes32 reasonHash);

    constructor(IFeedbackWriter reputation_, uint64 reviewWindow_) {
        if (address(reputation_) == address(0)) revert ZeroAddress();
        reputation = reputation_;
        reviewWindow = reviewWindow_;
        deployer = msg.sender;
    }

    // ---------------------------------------------------------------- wiring

    /// @notice One-time link to the factory that is allowed to register vaults.
    function setFactory(address factory_) external {
        if (msg.sender != deployer) revert NotOwner();
        if (factory != address(0)) revert FactoryAlreadySet();
        if (factory_ == address(0)) revert ZeroAddress();
        factory = factory_;
        emit FactorySet(factory_);
    }

    function registerVault(address vault) external {
        if (msg.sender != factory) revert NotFactory();
        isVault[vault] = true;
        emit VaultRegistered(vault);
    }

    // ---------------------------------------------------------------- lifecycle

    /// @notice Called by a vault inside pay(). Pulls `amount` of `token` from the vault (vault approved it).
    function open(address agent, address seller, address token, uint256 amount, uint64 deliverBy)
        external
        nonReentrant
        returns (uint256 id)
    {
        if (!isVault[msg.sender]) revert NotVault();
        id = nextId++;
        _escrows[id] = Escrow({
            vault: msg.sender,
            agent: agent,
            seller: seller,
            token: token,
            amount: amount,
            deliverBy: deliverBy,
            reviewEndsAt: 0,
            status: Status.Open,
            receiptHash: bytes32(0)
        });
        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);
        emit EscrowOpened(id, msg.sender, seller, agent, amount, deliverBy);
    }

    /// @notice Seller proves delivery with keccak256(responseBody). Starts the agent's review window.
    function markDelivered(uint256 id, bytes32 receiptHash) external {
        Escrow storage e = _get(id);
        if (msg.sender != e.seller) revert NotSeller();
        if (e.status != Status.Open) revert BadStatus(id);
        if (block.timestamp > e.deliverBy) revert DeliveryDeadlinePassed(id);
        e.status = Status.Delivered;
        e.receiptHash = receiptHash;
        e.reviewEndsAt = uint64(block.timestamp) + reviewWindow;
        emit EscrowDelivered(id, receiptHash, e.reviewEndsAt);
    }

    /// @notice Agent accepts the delivery: seller is paid, positive feedback.
    function confirm(uint256 id) external nonReentrant {
        Escrow storage e = _get(id);
        if (msg.sender != e.agent) revert NotEscrowAgent();
        if (e.status != Status.Delivered) revert BadStatus(id);
        _release(id, e, true);
    }

    /// @notice Agent rejects a bad delivery inside the review window: vault refunded, negative feedback.
    /// @param reasonHash public commitment to why (rejections are visible on-chain).
    function reject(uint256 id, bytes32 reasonHash) external nonReentrant {
        Escrow storage e = _get(id);
        if (msg.sender != e.agent) revert NotEscrowAgent();
        if (e.status != Status.Delivered) revert BadStatus(id);
        if (block.timestamp > e.reviewEndsAt) revert ReviewWindowClosed(id);
        _refund(id, e, true, reasonHash, SCORE_REJECTED, "rejected");
    }

    /// @notice Anyone may release after the review window if the agent stayed silent (protects honest sellers).
    function release(uint256 id) external nonReentrant {
        Escrow storage e = _get(id);
        if (e.status != Status.Delivered) revert BadStatus(id);
        if (block.timestamp <= e.reviewEndsAt) revert ReviewWindowOpen(id);
        _release(id, e, false);
    }

    /// @notice Anyone may refund after deliverBy if the seller never delivered.
    function refund(uint256 id) external nonReentrant {
        Escrow storage e = _get(id);
        if (e.status != Status.Open) revert BadStatus(id);
        if (block.timestamp <= e.deliverBy) revert DeliveryDeadlineNotPassed(id);
        _refund(id, e, false, bytes32(0), SCORE_REFUNDED, "refunded");
    }

    // ---------------------------------------------------------------- views

    function getEscrow(uint256 id) external view returns (Escrow memory) {
        return _escrows[id];
    }

    // ---------------------------------------------------------------- internal

    function _get(uint256 id) internal view returns (Escrow storage e) {
        e = _escrows[id];
        if (e.status == Status.None) revert UnknownEscrow(id);
    }

    function _release(uint256 id, Escrow storage e, bool byAgent) internal {
        e.status = Status.Released;
        IERC20(e.token).safeTransfer(e.seller, e.amount);
        reputation.recordFeedback(e.seller, id, SCORE_DELIVERED, "delivered");
        emit EscrowReleased(id, e.seller, e.amount, byAgent);
    }

    function _refund(uint256 id, Escrow storage e, bool rejected, bytes32 reasonHash, uint8 score, string memory tag)
        internal
    {
        e.status = Status.Refunded;
        IERC20(e.token).safeTransfer(e.vault, e.amount);
        reputation.recordFeedback(e.seller, id, score, tag);
        emit EscrowRefunded(id, e.vault, e.amount, rejected, reasonHash);
    }
}
