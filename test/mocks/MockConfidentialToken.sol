// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {FHE, euint64, externalEuint64} from "@fhevm/solidity/lib/FHE.sol";
import {ZamaBscConfig} from "@fhevm/solidity/config/ZamaConfig.sol";
import {IERC7984} from "../../src/interfaces/IERC7984.sol";

/// @notice Test-only stand-in for the BSC testnet cUSDCMock (ERC-7984).
/// @dev Deliberately simplified versus the real token, and only used to
///      prove VeilPay's settlement calls locally on the cleartext stack:
///      - `mint` replaces wrap() of an underlying ERC-20 (no underlying).
///      - Balances are assumed sufficient: `confidentialTransfer` subtracts
///        without the real token's cap-at-balance behaviour, so tests must
///        fund at least the payroll total (mirroring VeilPay's documented
///        employer obligation).
///      - ACL behaviour mirrors the ERC-7984 expectation: the caller must
///        be ACL-allowed on the amount handle; the recipient and the
///        caller are allowed on the transferred-amount handle and on the
///        recipient's new balance handle.
///      This mock proves VeilPay logic, NOT the deployed cUSDCMock's exact
///      behaviour; that was verified only at ABI/selector level via RPC
///      (see ../../../MOCK-VERIFICATION.md).
contract MockConfidentialToken is ZamaBscConfig, IERC7984 {
    mapping(address account => euint64) private _balances;

    error AmountNotAllowed();

    /// @notice Test faucet: credit an encrypted amount to `to`.
    /// @dev Input must be encrypted for this contract and for msg.sender.
    function mint(address to, externalEuint64 encryptedAmount, bytes calldata inputProof) external {
        euint64 amount = FHE.fromExternal(encryptedAmount, inputProof);
        FHE.allowThis(amount);
        _credit(to, amount);
    }

    /// @inheritdoc IERC7984
    function confidentialTransfer(address to, euint64 amount) external returns (euint64 transferred) {
        if (!FHE.isAllowed(amount, msg.sender)) revert AmountNotAllowed();
        FHE.allowThis(amount);

        euint64 fromBalance = _balances[msg.sender];
        euint64 newFromBalance = FHE.sub(fromBalance, amount);
        _balances[msg.sender] = newFromBalance;
        FHE.allowThis(newFromBalance);
        FHE.allow(newFromBalance, msg.sender);

        _credit(to, amount);

        // Transferred handle: recipient and caller may decrypt it.
        FHE.allow(amount, to);
        FHE.allow(amount, msg.sender);
        return amount;
    }

    /// @inheritdoc IERC7984
    function confidentialBalanceOf(address account) external view returns (euint64) {
        return _balances[account];
    }

    /// @inheritdoc IERC7984
    function underlying() external pure returns (address) {
        return address(0); // Mock has no underlying; real cUSDCMock does.
    }

    /// @inheritdoc IERC7984
    function decimals() external pure returns (uint8) {
        return 6; // Matches verified cUSDCMock decimals.
    }

    function _credit(address to, euint64 amount) private {
        euint64 current = _balances[to];
        euint64 updated = euint64.unwrap(current) == bytes32(0)
            ? amount
            : FHE.add(current, amount);
        _balances[to] = updated;
        FHE.allowThis(updated);
        FHE.allow(updated, to);
    }
}
