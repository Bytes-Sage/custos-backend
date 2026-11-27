// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @notice What the vault needs from reputation: a 0-100 score for a seller address.
interface IReputationReader {
    function scoreOf(address seller) external view returns (uint8);
}

/// @notice What the escrow needs from reputation: write feedback tied to a settled escrow.
interface IFeedbackWriter {
    function recordFeedback(address seller, uint256 escrowId, uint8 score, string calldata tag) external;
}
