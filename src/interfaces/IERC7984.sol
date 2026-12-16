// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {euint64} from "@fhevm/solidity/lib/FHE.sol";

/// @title Minimal ERC-7984 confidential-token interface used by VeilPay.
/// @notice Selectors verified 2026-12-16 against the deployed BSC testnet
///         cUSDCMock implementation bytecode (see ../../MOCK-VERIFICATION.md):
///         confidentialTransfer(address,bytes32) = 0x5bebed7e,
///         confidentialBalanceOf(address) = 0x344ff101,
///         underlying() = 0x6f307dc3, decimals() = 0x313ce567.
///         `euint64` is a bytes32 handle type, so these signatures match
///         the on-chain selectors exactly.
interface IERC7984 {
    /// @notice Transfer an encrypted amount from the caller to `to`.
    /// @dev The caller must be ACL-allowed on `amount` (VeilPay grants the
    ///      token transient access immediately before calling). Returns the
    ///      encrypted amount actually transferred, which token
    ///      implementations may cap at the caller's confidential balance —
    ///      VeilPay therefore requires the employer to fund at least the
    ///      run total before claims open.
    function confidentialTransfer(address to, euint64 amount) external returns (euint64 transferred);

    /// @notice Encrypted balance handle of `account` (zero handle if none).
    function confidentialBalanceOf(address account) external view returns (euint64);

    /// @notice Underlying ERC-20 wrapped by this confidential token.
    function underlying() external view returns (address);

    /// @notice Decimals of the confidential token (6 for cUSDCMock, verified).
    function decimals() external view returns (uint8);
}
