// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {CustosEscrow} from "./CustosEscrow.sol";
import {IReputationReader} from "./interfaces/IReputationReader.sol";
import {IPQVerifier} from "./interfaces/IPQVerifier.sol";
import {MandateLib} from "./libraries/MandateLib.sol";
import "./Errors.sol";

/// @title CustosVault
/// @notice One per owner. Holds tUSD8 and lets one AI agent spend it only within a post-quantum signed mandate.
///         Every agent payment goes into CustosEscrow, never straight to the seller.
contract CustosVault is ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice The owner-chosen part of a mandate. chainId, vault, agent and token come from the contract itself.
    struct MandateParams {
        uint256 maxPerPayment;
        uint256 maxPerDay;
        uint64 expiry;
        uint8 minSellerScore;
        uint256 nonce;
    }

    address public immutable owner;
    address public agent;
    IERC20 public immutable token;
    CustosEscrow public immutable escrow;
    IReputationReader public immutable reputation;
    uint64 public immutable deliveryWindow;

    // live mandate
    uint256 public maxPerPayment;
    uint256 public maxPerDay;
    uint64 public expiry;
    uint8 public minSellerScore;
    bytes32 public sellersHash;
    uint256 public nonce;
    bytes32 public mandateHash;
    bytes32 public pqPublicKeyHash;
    mapping(uint256 nonce => mapping(address seller => bool)) internal _allowed;

    // state
    bool public frozen;
    /// @notice Optional freeze-only key (e.g. the owner's phone). Can call freeze() and nothing else.
    address public guardian;
    address public pqVerifier;
    uint256 public currentDay;
    uint256 public spentToday;

    event MandateSet(
        bytes32 indexed mandateHash, uint256 indexed nonce, address[] sellers, bytes pqPublicKey, bytes pqSignature
    );
    event PaymentOpened(uint256 indexed escrowId, address indexed seller, uint256 amount, bytes32 reasonHash);
    event FrozenSet(bool frozen, address indexed by);
    event GuardianSet(address indexed oldGuardian, address indexed newGuardian);
    event Withdrawn(address indexed to, uint256 amount);
    event PQVerifierSet(address verifier);
    event AgentChanged(address indexed oldAgent, address indexed newAgent);
    event MandateRevoked(bytes32 indexed mandateHash, uint256 indexed nonce);

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    constructor(
        address owner_,
        address agent_,
        IERC20 token_,
        CustosEscrow escrow_,
        IReputationReader reputation_,
        uint64 deliveryWindow_
    ) {
        if (
            owner_ == address(0) || agent_ == address(0) || address(token_) == address(0)
                || address(escrow_) == address(0) || address(reputation_) == address(0)
        ) revert ZeroAddress();
        owner = owner_;
        agent = agent_;
        token = token_;
        escrow = escrow_;
        reputation = reputation_;
        deliveryWindow = deliveryWindow_;
    }

    // ---------------------------------------------------------------- owner

    /// @notice Replace the spending rules. The owner signed `mandateHashFor(p, sellers)` off-chain with ML-DSA-65.
    /// @param sellers allowlist, strictly ascending; empty = any seller with score >= minSellerScore.
    function setMandate(MandateParams calldata p, address[] calldata sellers, bytes calldata pqPublicKey, bytes calldata pqSignature)
        external
        onlyOwner
    {
        if (p.maxPerPayment == 0 || p.maxPerPayment > p.maxPerDay || p.minSellerScore > 100 || p.expiry <= block.timestamp)
        {
            revert InvalidMandate();
        }
        if (p.nonce <= nonce) revert NonceNotIncreasing(p.nonce, nonce); // nonces only go up: no replay, even after setAgent

        bytes32 sh = MandateLib.sellersHash(sellers);
        bytes32 h = MandateLib.hash(_mandate(p, sh));

        if (pqVerifier != address(0) && !IPQVerifier(pqVerifier).verify(pqPublicKey, h, pqSignature)) {
            revert InvalidPQSignature();
        }

        maxPerPayment = p.maxPerPayment;
        maxPerDay = p.maxPerDay;
        expiry = p.expiry;
        minSellerScore = p.minSellerScore;
        sellersHash = sh;
        nonce = p.nonce;
        mandateHash = h;
        pqPublicKeyHash = keccak256(pqPublicKey);
        for (uint256 i; i < sellers.length; i++) {
            _allowed[p.nonce][sellers[i]] = true;
        }

        emit MandateSet(h, p.nonce, sellers, pqPublicKey, pqSignature);
    }

    /// @notice Hit the brakes. The owner or the guardian can freeze; only the owner can unfreeze.
    function freeze() external {
        if (msg.sender != owner && (guardian == address(0) || msg.sender != guardian)) revert NotOwnerOrGuardian();
        if (frozen) revert AlreadyFrozen();
        frozen = true;
        emit FrozenSet(true, msg.sender);
    }

    function unfreeze() external onlyOwner {
        frozen = false;
        emit FrozenSet(false, msg.sender);
    }

    /// @notice Set or replace the freeze-only guardian. address(0) removes it (lost or stolen phone).
    function setGuardian(address newGuardian) external onlyOwner {
        emit GuardianSet(guardian, newGuardian);
        guardian = newGuardian;
    }

    function withdraw(uint256 amount) external onlyOwner nonReentrant {
        if (amount == 0) revert ZeroAmount();
        token.safeTransfer(owner, amount);
        emit Withdrawn(owner, amount);
    }

    /// @notice Revoke the current agent key and authorise a new one (e.g. the old key leaked).
    /// @dev The signed mandate covers the agent address, so the old mandate is voided here.
    ///      The new agent cannot spend until the owner signs and sets a new mandate (higher nonce).
    ///      Escrows already open keep their original agent for confirm/reject; keepers can still refund/release them.
    function setAgent(address newAgent) external onlyOwner {
        if (newAgent == address(0)) revert ZeroAddress();
        emit AgentChanged(agent, newAgent);
        agent = newAgent;
        _revokeMandate();
    }

    /// @notice Kill the current rules without replacing them. The agent cannot spend until a new mandate is set.
    function revokeMandate() external onlyOwner {
        _revokeMandate();
    }

    function _revokeMandate() internal {
        if (mandateHash == bytes32(0)) return;
        emit MandateRevoked(mandateHash, nonce);
        mandateHash = bytes32(0);
    }

    /// @notice Point at QDay's ML-DSA precompile when it ships. address(0) = off-chain verification only.
    function setPqVerifier(address verifier) external onlyOwner {
        pqVerifier = verifier;
        emit PQVerifierSet(verifier);
    }

    // ---------------------------------------------------------------- agent

    /// @notice Agent pays a seller. Funds go to escrow, not the seller. Rules are checked in a fixed order.
    function pay(address seller, uint256 amount, bytes32 reasonHash) external nonReentrant returns (uint256 escrowId) {
        if (msg.sender != agent) revert NotAgent();
        if (frozen) revert Frozen();
        if (mandateHash == bytes32(0)) revert NoMandate();
        if (block.timestamp > expiry) revert MandateExpired();
        if (amount == 0) revert ZeroAmount();
        if (amount > maxPerPayment) revert OverPerPaymentCap(amount, maxPerPayment);

        uint256 today = block.timestamp / 1 days;
        uint256 spent = today == currentDay ? spentToday : 0;
        if (spent + amount > maxPerDay) revert OverDailyCap(spent, amount, maxPerDay);

        if (sellersHash != bytes32(0) && !_allowed[nonce][seller]) revert SellerNotAllowed(seller);

        uint8 score = reputation.scoreOf(seller);
        if (score < minSellerScore) revert SellerReputationTooLow(seller, score, minSellerScore);

        currentDay = today;
        spentToday = spent + amount;

        token.forceApprove(address(escrow), amount);
        escrowId = escrow.open(agent, seller, address(token), amount, uint64(block.timestamp) + deliveryWindow);
        emit PaymentOpened(escrowId, seller, amount, reasonHash);
    }

    // ---------------------------------------------------------------- views

    /// @notice The hash the owner must sign for these params (same as `custos-pq hash`).
    function mandateHashFor(MandateParams calldata p, address[] calldata sellers) external view returns (bytes32) {
        return MandateLib.hash(_mandate(p, MandateLib.sellersHash(sellers)));
    }

    function isSellerAllowed(address seller) external view returns (bool) {
        return sellersHash == bytes32(0) || _allowed[nonce][seller];
    }

    /// @notice What the agent can still spend today.
    function remainingToday() external view returns (uint256) {
        uint256 spent = block.timestamp / 1 days == currentDay ? spentToday : 0;
        return spent >= maxPerDay ? 0 : maxPerDay - spent;
    }

    function balance() external view returns (uint256) {
        return token.balanceOf(address(this));
    }

    function _mandate(MandateParams calldata p, bytes32 sh) internal view returns (MandateLib.Mandate memory) {
        return MandateLib.Mandate({
            chainId: block.chainid,
            vault: address(this),
            agent: agent,
            token: address(token),
            maxPerPayment: p.maxPerPayment,
            maxPerDay: p.maxPerDay,
            expiry: p.expiry,
            minSellerScore: p.minSellerScore,
            sellersHash: sh,
            nonce: p.nonce
        });
    }
}
