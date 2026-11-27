// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IReputationRegistry} from "./interfaces/IReputationRegistry.sol";
import {IdentityRegistry} from "./IdentityRegistry.sol";

/// @title ReputationRegistry (ERC-8004)
/// @notice Open, spec-compliant feedback store. Anyone may give feedback (except the agent's own owner/operator);
///         consumers choose whose feedback to trust via `clientAddresses`. Custos trusts only its adapter.
contract ReputationRegistry is IReputationRegistry {
    struct Feedback {
        int128 value;
        uint8 valueDecimals;
        bool isRevoked;
        string tag1;
        string tag2;
    }

    error AlreadyInitialized();
    error UnknownAgent(uint256 agentId);
    error SelfFeedback();
    error BadDecimals();
    error UnknownFeedback();
    error EmptyClients();

    IdentityRegistry internal _identity;

    mapping(uint256 agentId => mapping(address client => Feedback[])) internal _feedback; // index = position + 1
    mapping(uint256 agentId => address[]) internal _clients;
    mapping(uint256 agentId => mapping(address client => bool)) internal _isClient;
    mapping(uint256 => mapping(address => mapping(uint64 => mapping(address => uint64)))) internal _responses;

    /// @notice Spec setup hook. Can be called once; the constructor calls it for non-proxy deploys.
    function initialize(address identityRegistry_) public {
        if (address(_identity) != address(0)) revert AlreadyInitialized();
        _identity = IdentityRegistry(identityRegistry_);
    }

    constructor(address identityRegistry_) {
        initialize(identityRegistry_);
    }

    function getIdentityRegistry() external view returns (address) {
        return address(_identity);
    }

    // ------------------------------------------------------------ write

    function giveFeedback(
        uint256 agentId,
        int128 value,
        uint8 valueDecimals,
        string calldata tag1,
        string calldata tag2,
        string calldata endpoint,
        string calldata feedbackURI,
        bytes32 feedbackHash
    ) external {
        if (_identity.totalAgents() < agentId || agentId == 0) revert UnknownAgent(agentId);
        if (valueDecimals > 18) revert BadDecimals();
        if (_identity.isOwnerOrOperator(agentId, msg.sender)) revert SelfFeedback();

        if (!_isClient[agentId][msg.sender]) {
            _isClient[agentId][msg.sender] = true;
            _clients[agentId].push(msg.sender);
        }
        _feedback[agentId][msg.sender].push(Feedback(value, valueDecimals, false, tag1, tag2));
        uint64 idx = uint64(_feedback[agentId][msg.sender].length);
        emit NewFeedback(agentId, msg.sender, idx, value, valueDecimals, tag1, tag1, tag2, endpoint, feedbackURI, feedbackHash);
    }

    function revokeFeedback(uint256 agentId, uint64 feedbackIndex) external {
        _get(agentId, msg.sender, feedbackIndex).isRevoked = true;
        emit FeedbackRevoked(agentId, msg.sender, feedbackIndex);
    }

    function appendResponse(
        uint256 agentId,
        address clientAddress,
        uint64 feedbackIndex,
        string calldata responseURI,
        bytes32 responseHash
    ) external {
        _get(agentId, clientAddress, feedbackIndex);
        _responses[agentId][clientAddress][feedbackIndex][msg.sender]++;
        emit ResponseAppended(agentId, clientAddress, feedbackIndex, msg.sender, responseURI, responseHash);
    }

    // ------------------------------------------------------------ read

    /// @notice Average of non-revoked feedback from `clientAddresses`, filtered by tags ("" = any).
    ///         Values are normalised to the largest valueDecimals seen.
    function getSummary(uint256 agentId, address[] calldata clientAddresses, string calldata tag1, string calldata tag2)
        external
        view
        returns (uint64 count, int128 summaryValue, uint8 summaryValueDecimals)
    {
        if (clientAddresses.length == 0) revert EmptyClients();
        summaryValueDecimals = _maxDecimals(agentId, clientAddresses, tag1, tag2);
        int256 sum;
        (count, sum) = _sumScaled(agentId, clientAddresses, tag1, tag2, summaryValueDecimals);
        if (count != 0) summaryValue = int128(sum / int256(uint256(count)));
    }

    function _maxDecimals(uint256 agentId, address[] calldata clients, string calldata tag1, string calldata tag2)
        internal
        view
        returns (uint8 dec)
    {
        for (uint256 c; c < clients.length; c++) {
            Feedback[] storage list = _feedback[agentId][clients[c]];
            for (uint256 i; i < list.length; i++) {
                if (_match(list[i], tag1, tag2, false) && list[i].valueDecimals > dec) dec = list[i].valueDecimals;
            }
        }
    }

    function _sumScaled(
        uint256 agentId,
        address[] calldata clients,
        string calldata tag1,
        string calldata tag2,
        uint8 dec
    ) internal view returns (uint64 count, int256 sum) {
        for (uint256 c; c < clients.length; c++) {
            Feedback[] storage list = _feedback[agentId][clients[c]];
            for (uint256 i; i < list.length; i++) {
                Feedback storage f = list[i];
                if (!_match(f, tag1, tag2, false)) continue;
                sum += int256(f.value) * int256(10 ** (dec - f.valueDecimals));
                count++;
            }
        }
    }

    function readFeedback(uint256 agentId, address clientAddress, uint64 feedbackIndex)
        external
        view
        returns (int128 value, uint8 valueDecimals, string memory tag1, string memory tag2, bool isRevoked)
    {
        Feedback storage f = _get(agentId, clientAddress, feedbackIndex);
        return (f.value, f.valueDecimals, f.tag1, f.tag2, f.isRevoked);
    }

    struct FeedbackList {
        address[] clients;
        uint64[] feedbackIndexes;
        int128[] values;
        uint8[] valueDecimals;
        string[] tag1s;
        string[] tag2s;
        bool[] revokedStatuses;
    }

    function readAllFeedback(
        uint256 agentId,
        address[] calldata clientAddresses,
        string calldata tag1,
        string calldata tag2,
        bool includeRevoked
    )
        external
        view
        returns (
            address[] memory,
            uint64[] memory,
            int128[] memory,
            uint8[] memory,
            string[] memory,
            string[] memory,
            bool[] memory
        )
    {
        address[] memory from = clientAddresses;
        if (from.length == 0) from = _clients[agentId];
        FeedbackList memory out = _alloc(_countMatches(agentId, from, tag1, tag2, includeRevoked));
        uint256 k;
        for (uint256 c; c < from.length; c++) {
            k = _fill(out, k, agentId, from[c], tag1, tag2, includeRevoked);
        }
        return (out.clients, out.feedbackIndexes, out.values, out.valueDecimals, out.tag1s, out.tag2s, out.revokedStatuses);
    }

    function _countMatches(uint256 agentId, address[] memory from, string calldata tag1, string calldata tag2, bool inclRevoked)
        internal
        view
        returns (uint256 n)
    {
        for (uint256 c; c < from.length; c++) {
            Feedback[] storage list = _feedback[agentId][from[c]];
            for (uint256 i; i < list.length; i++) {
                if (_match(list[i], tag1, tag2, inclRevoked)) n++;
            }
        }
    }

    function _alloc(uint256 n) internal pure returns (FeedbackList memory out) {
        out.clients = new address[](n);
        out.feedbackIndexes = new uint64[](n);
        out.values = new int128[](n);
        out.valueDecimals = new uint8[](n);
        out.tag1s = new string[](n);
        out.tag2s = new string[](n);
        out.revokedStatuses = new bool[](n);
    }

    function _fill(
        FeedbackList memory out,
        uint256 k,
        uint256 agentId,
        address client,
        string calldata tag1,
        string calldata tag2,
        bool inclRevoked
    ) internal view returns (uint256) {
        Feedback[] storage list = _feedback[agentId][client];
        for (uint256 i; i < list.length; i++) {
            Feedback storage f = list[i];
            if (!_match(f, tag1, tag2, inclRevoked)) continue;
            out.clients[k] = client;
            out.feedbackIndexes[k] = uint64(i + 1);
            out.values[k] = f.value;
            out.valueDecimals[k] = f.valueDecimals;
            out.tag1s[k] = f.tag1;
            out.tag2s[k] = f.tag2;
            out.revokedStatuses[k] = f.isRevoked;
            k++;
        }
        return k;
    }

    function getResponseCount(uint256 agentId, address clientAddress, uint64 feedbackIndex, address[] calldata responders)
        external
        view
        returns (uint64 count)
    {
        for (uint256 i; i < responders.length; i++) {
            count += _responses[agentId][clientAddress][feedbackIndex][responders[i]];
        }
    }

    function getClients(uint256 agentId) external view returns (address[] memory) {
        return _clients[agentId];
    }

    function getLastIndex(uint256 agentId, address clientAddress) external view returns (uint64) {
        return uint64(_feedback[agentId][clientAddress].length);
    }

    // ------------------------------------------------------------ internal

    function _get(uint256 agentId, address client, uint64 idx) internal view returns (Feedback storage) {
        Feedback[] storage list = _feedback[agentId][client];
        if (idx == 0 || idx > list.length) revert UnknownFeedback();
        return list[idx - 1];
    }

    function _match(Feedback storage f, string calldata tag1, string calldata tag2, bool includeRevoked)
        internal
        view
        returns (bool)
    {
        if (f.isRevoked && !includeRevoked) return false;
        if (bytes(tag1).length != 0 && keccak256(bytes(f.tag1)) != keccak256(bytes(tag1))) return false;
        if (bytes(tag2).length != 0 && keccak256(bytes(f.tag2)) != keccak256(bytes(tag2))) return false;
        return true;
    }
}
