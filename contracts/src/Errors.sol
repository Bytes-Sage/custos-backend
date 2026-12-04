// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @notice Every way a Custos call can fail. One error per rule so the dashboard can say exactly why.

// ---- Vault: pay() rules, checked in this order ----
error NotAgent();
error Frozen();
error NoMandate();
error MandateExpired();
error OverPerPaymentCap(uint256 amount, uint256 cap);
error OverDailyCap(uint256 spentToday, uint256 amount, uint256 cap);
error SellerNotAllowed(address seller);
error SellerReputationTooLow(address seller, uint8 score, uint8 minScore);

// ---- Vault: owner / mandate ----
error NotOwner();
error NotOwnerOrGuardian();
error AlreadyFrozen();
error ZeroAmount();
error ZeroAddress();
error InvalidMandate();
error NonceNotIncreasing(uint256 nonce, uint256 current);
error SellersNotSorted();
error InvalidPQSignature();

// ---- Escrow ----
error NotVault();
error NotFactory();
error FactoryAlreadySet();
error NotSeller();
error NotEscrowAgent();
error UnknownEscrow(uint256 id);
error BadStatus(uint256 id);
error DeliveryDeadlinePassed(uint256 id);
error DeliveryDeadlineNotPassed(uint256 id);
error ReviewWindowOpen(uint256 id);
error ReviewWindowClosed(uint256 id);
