// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @notice Hook for on-chain ML-DSA-65 verification (QDay's future precompile).
/// The vault calls it only when `pqVerifier != address(0)`.
interface IPQVerifier {
    function verify(bytes calldata publicKey, bytes32 message, bytes calldata signature)
        external
        view
        returns (bool);
}
