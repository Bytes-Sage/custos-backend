// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {CustosVault} from "./CustosVault.sol";
import {CustosEscrow} from "./CustosEscrow.sol";
import {IReputationReader} from "./interfaces/IReputationReader.sol";
import {ZeroAddress} from "./Errors.sol";

/// @title CustosFactory
/// @notice Any owner creates their own guarded vault in one transaction.
contract CustosFactory {
    IERC20 public immutable token;
    CustosEscrow public immutable escrow;
    IReputationReader public immutable reputation;
    uint64 public immutable deliveryWindow;

    mapping(address owner => address[]) internal _vaultsOf;

    event VaultCreated(address indexed owner, address indexed agent, address vault);

    constructor(IERC20 token_, CustosEscrow escrow_, IReputationReader reputation_, uint64 deliveryWindow_) {
        if (address(token_) == address(0) || address(escrow_) == address(0) || address(reputation_) == address(0)) {
            revert ZeroAddress();
        }
        token = token_;
        escrow = escrow_;
        reputation = reputation_;
        deliveryWindow = deliveryWindow_;
    }

    function createVault(address agent) external returns (address vault) {
        vault = address(new CustosVault(msg.sender, agent, token, escrow, reputation, deliveryWindow));
        escrow.registerVault(vault);
        _vaultsOf[msg.sender].push(vault);
        emit VaultCreated(msg.sender, agent, vault);
    }

    function vaultsOf(address owner) external view returns (address[] memory) {
        return _vaultsOf[owner];
    }
}
