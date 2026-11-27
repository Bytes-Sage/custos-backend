// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {SellersNotSorted} from "../Errors.sol";

/// @title MandateLib
/// @notice Canonical mandate hash. MUST match pq/mandate/mandate.go byte for byte:
///   keccak256(abi.encode("CUSTOS_MANDATE_V1", chainId, vault, agent, token,
///             maxPerPayment, maxPerDay, uint64 expiry, uint8 minSellerScore, sellersHash, nonce))
/// @dev Every Mandate field is static, so abi.encode(TAG, m) is identical to encoding the fields one by one.
library MandateLib {
    string internal constant DOMAIN_TAG = "CUSTOS_MANDATE_V1";

    struct Mandate {
        uint256 chainId;
        address vault;
        address agent;
        address token;
        uint256 maxPerPayment;
        uint256 maxPerDay;
        uint64 expiry;
        uint8 minSellerScore;
        bytes32 sellersHash;
        uint256 nonce;
    }

    function hash(Mandate memory m) internal pure returns (bytes32) {
        return keccak256(abi.encode(DOMAIN_TAG, m));
    }

    /// @notice 0x0 for an empty list (any seller), else keccak256(abi.encode(sellers)).
    /// @dev Requires strictly ascending order, which also rules out duplicates.
    function sellersHash(address[] memory sellers) internal pure returns (bytes32) {
        if (sellers.length == 0) return bytes32(0);
        for (uint256 i = 1; i < sellers.length; i++) {
            if (sellers[i] <= sellers[i - 1]) revert SellersNotSorted();
        }
        return keccak256(abi.encode(sellers));
    }
}
