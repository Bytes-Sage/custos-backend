// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IReputationReader, IFeedbackWriter} from "../../src/interfaces/IReputationReader.sol";

/// @notice Phase 2 stand-in for the ERC-8004 adapter. Scores default to 50; records every feedback call.
contract MockReputation is IReputationReader, IFeedbackWriter {
    struct Feedback {
        address seller;
        uint256 escrowId;
        uint8 score;
        string tag;
    }

    mapping(address => uint8) internal _score;
    mapping(address => bool) internal _set;
    Feedback[] public feedback;

    function setScore(address seller, uint8 score) external {
        _score[seller] = score;
        _set[seller] = true;
    }

    function scoreOf(address seller) external view returns (uint8) {
        return _set[seller] ? _score[seller] : 50;
    }

    function recordFeedback(address seller, uint256 escrowId, uint8 score, string calldata tag) external {
        feedback.push(Feedback(seller, escrowId, score, tag));
    }

    function feedbackCount() external view returns (uint256) {
        return feedback.length;
    }

    function lastFeedback() external view returns (Feedback memory) {
        return feedback[feedback.length - 1];
    }
}

/// @notice IPQVerifier stand-in: returns whatever the test tells it to.
contract MockPQVerifier {
    bool public result;

    function setResult(bool r) external {
        result = r;
    }

    function verify(bytes calldata, bytes32, bytes calldata) external view returns (bool) {
        return result;
    }
}
