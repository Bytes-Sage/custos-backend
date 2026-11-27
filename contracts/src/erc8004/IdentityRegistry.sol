// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {ERC721URIStorage} from "@openzeppelin/contracts/token/ERC721/extensions/ERC721URIStorage.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";

import {IIdentityRegistry} from "./interfaces/IIdentityRegistry.sol";

/// @title IdentityRegistry (ERC-8004)
/// @notice Every agent and seller gets an ERC-721 agentId whose URI points to its registration file ("agent card").
contract IdentityRegistry is IIdentityRegistry, ERC721URIStorage, EIP712 {
    bytes32 public constant AGENT_WALLET_TYPEHASH =
        keccak256("AgentWallet(uint256 agentId,address newWallet,uint256 deadline)");
    bytes32 internal constant AGENT_WALLET_KEY = keccak256("agentWallet");

    error NotAgentOwner(uint256 agentId);
    error ReservedMetadataKey();
    error SignatureExpired();
    error InvalidWalletSignature();

    uint256 public totalAgents;
    mapping(uint256 => mapping(string => bytes)) internal _metadata;
    mapping(uint256 => address) internal _agentWallet;

    constructor() ERC721("ERC-8004 Agent Identity", "AGENT") EIP712("ERC8004IdentityRegistry", "1") {}

    // ------------------------------------------------------------ register

    function register(string calldata agentURI, MetadataEntry[] calldata metadata) external returns (uint256 agentId) {
        agentId = _register(agentURI);
        for (uint256 i; i < metadata.length; i++) {
            _setMetadata(agentId, metadata[i].metadataKey, metadata[i].metadataValue);
        }
    }

    function register(string calldata agentURI) external returns (uint256 agentId) {
        agentId = _register(agentURI);
    }

    function register() external returns (uint256 agentId) {
        agentId = _register("");
    }

    function setAgentURI(uint256 agentId, string calldata newURI) external {
        _requireOwnerOrOperator(agentId);
        _setTokenURI(agentId, newURI);
        emit URIUpdated(agentId, newURI, msg.sender);
    }

    // ------------------------------------------------------------ metadata

    function getMetadata(uint256 agentId, string memory metadataKey) external view returns (bytes memory) {
        if (keccak256(bytes(metadataKey)) == AGENT_WALLET_KEY) return abi.encode(getAgentWallet(agentId));
        return _metadata[agentId][metadataKey];
    }

    function setMetadata(uint256 agentId, string memory metadataKey, bytes memory metadataValue) external {
        _requireOwnerOrOperator(agentId);
        _setMetadata(agentId, metadataKey, metadataValue);
    }

    // ------------------------------------------------------------ agent wallet

    /// @notice Defaults to the owner. Changing it needs a signature from the new wallet (EIP-712 or ERC-1271).
    function getAgentWallet(uint256 agentId) public view returns (address) {
        _requireOwned(agentId);
        address w = _agentWallet[agentId];
        return w == address(0) ? ownerOf(agentId) : w;
    }

    function setAgentWallet(uint256 agentId, address newWallet, uint256 deadline, bytes calldata signature) external {
        _requireOwnerOrOperator(agentId);
        if (block.timestamp > deadline) revert SignatureExpired();
        bytes32 digest = _hashTypedDataV4(keccak256(abi.encode(AGENT_WALLET_TYPEHASH, agentId, newWallet, deadline)));
        if (!SignatureChecker.isValidSignatureNow(newWallet, digest, signature)) revert InvalidWalletSignature();
        _agentWallet[agentId] = newWallet;
        emit MetadataSet(agentId, "agentWallet", "agentWallet", abi.encode(newWallet));
    }

    function unsetAgentWallet(uint256 agentId) external {
        _requireOwnerOrOperator(agentId);
        delete _agentWallet[agentId];
        emit MetadataSet(agentId, "agentWallet", "agentWallet", abi.encode(address(0)));
    }

    function domainSeparator() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

    // ------------------------------------------------------------ helpers

    /// @notice True if `who` owns agentId or is approved to operate it.
    function isOwnerOrOperator(uint256 agentId, address who) public view returns (bool) {
        address o = ownerOf(agentId);
        return who == o || isApprovedForAll(o, who) || getApproved(agentId) == who;
    }

    function _register(string memory agentURI) internal returns (uint256 agentId) {
        agentId = ++totalAgents;
        _mint(msg.sender, agentId);
        if (bytes(agentURI).length != 0) _setTokenURI(agentId, agentURI);
        emit Registered(agentId, agentURI, msg.sender);
    }

    function _setMetadata(uint256 agentId, string memory key, bytes memory value) internal {
        if (keccak256(bytes(key)) == AGENT_WALLET_KEY) revert ReservedMetadataKey();
        _metadata[agentId][key] = value;
        emit MetadataSet(agentId, key, key, value);
    }

    function _requireOwnerOrOperator(uint256 agentId) internal view {
        if (!isOwnerOrOperator(agentId, msg.sender)) revert NotAgentOwner(agentId);
    }

    /// @dev ERC-8004: agentWallet is cleared when the identity is transferred.
    function _update(address to, uint256 tokenId, address auth) internal override returns (address from) {
        from = super._update(to, tokenId, auth);
        if (from != address(0)) delete _agentWallet[tokenId];
    }
}
