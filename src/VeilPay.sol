// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {FHE, euint64, externalEuint64} from "@fhevm/solidity/lib/FHE.sol";
import {ZamaBscConfig} from "@fhevm/solidity/config/ZamaConfig.sol";
import {IERC7984} from "./interfaces/IERC7984.sol";

/// @title VeilPay — confidential payroll with selective disclosure
/// @notice Employer submits each salary as an FHE-encrypted `euint64`. The
///         contract accumulates an encrypted payroll total without ever
///         seeing a plaintext amount. Each employee is ACL-allowed to
///         decrypt only their own salary; the auditor is ACL-allowed to
///         decrypt only the run total (selective disclosure for compliance).
///
/// @dev Privacy boundary (honest): employee/employer/auditor addresses,
///      run ids, employee counts and timing are public metadata. Salary
///      amounts and the payroll total exist on-chain only as encrypted
///      handles. Events deliberately carry no amounts and no handles.
///
/// @dev Settlement: if a confidential token (ERC-7984, e.g. BSC testnet
///      cUSDCMock) is configured at deployment, each employee claims their
///      salary from this contract's confidential balance after the run is
///      finalized ({claimSalary}). The employer funds the contract by
///      wrapping underlying tokens to this address
///      (`token.wrap(address(veilPay), amount)`); the wrap amount is
///      plaintext calldata, so employers who want to hide the exact run
///      total should over-fund by a round amount. The contract cannot
///      compare the encrypted total against its encrypted balance without
///      leaking a bit, so funding at least the run total before claims
///      open is an employer obligation: an under-funded claim may transfer
///      less than the salary (token implementations cap at balance) and
///      claims are one-shot. With `token == address(0)` the contract is a
///      ledger only and claims revert.
///      Amounts are `euint64` in the token's smallest unit (e.g. micro-USDC
///      at 6 decimals). FHE addition wraps modulo 2^64 with no on-chain
///      overflow check possible without decryption, so the employer must
///      keep a run total below 2^64 smallest units (at 6 decimals that is
///      ~1.8e13 whole tokens, far above any realistic payroll).
///
/// @dev Cohort note: the auditor decrypts the exact total and the employee
///      count is public, so a 1-employee run's total equals that salary.
///      Selective disclosure only hides individual salaries in runs with
///      at least 2 employees; employers should batch accordingly.
///
/// @dev ACL note: `FHE.allow` grants are persistent and cannot be revoked.
///      Rotating the auditor grants the new auditor the existing run totals
///      and stops granting future totals to the old auditor, but totals the
///      old auditor was already allowed on remain decryptable by them.
///
/// @dev Network: inherits `ZamaBscConfig`, so construction succeeds on BSC
///      mainnet (56), BSC testnet (97) and local chain 31337 (cleartext
///      test stack), and reverts on any other chain.
contract VeilPay is ZamaBscConfig {
    struct Run {
        euint64 total;
        uint32 employeeCount;
        bool finalized;
        bool exists;
    }

    /// @notice The only address allowed to run payroll. Set at deployment.
    address public immutable employer;

    /// @notice Address allowed to decrypt run totals (never salaries).
    address public auditor;

    /// @notice Confidential token used for settlement, or zero for
    ///         ledger-only mode. Set at deployment, never changes.
    IERC7984 public immutable token;

    /// @notice Id of the most recently started run. Runs start at 1.
    uint256 public latestRunId;

    mapping(uint256 runId => Run) private _runs;
    mapping(uint256 runId => mapping(address employee => euint64)) private _salaries;
    mapping(uint256 runId => mapping(address employee => bool)) private _submitted;
    mapping(uint256 runId => mapping(address employee => bool)) private _claimed;
    mapping(uint256 runId => mapping(address employee => euint64)) private _claimedAmounts;

    // Events carry metadata only: no amounts, no encrypted handles.
    event RunStarted(uint256 indexed runId);
    event SalarySubmitted(uint256 indexed runId, address indexed employee);
    event RunFinalized(uint256 indexed runId, uint32 employeeCount);
    event AuditorUpdated(address indexed previousAuditor, address indexed newAuditor);
    event SalaryClaimed(uint256 indexed runId, address indexed employee);

    error NotEmployer();
    error ZeroAddress();
    error RunNotFound(uint256 runId);
    error RunAlreadyFinalized(uint256 runId);
    error RunEmpty(uint256 runId);
    error DuplicateSalary(uint256 runId, address employee);
    error SettlementNotConfigured();
    error RunNotFinalized(uint256 runId);
    error NoSalary(uint256 runId, address employee);
    error AlreadyClaimed(uint256 runId, address employee);

    modifier onlyEmployer() {
        if (msg.sender != employer) revert NotEmployer();
        _;
    }

    /// @param auditor_ Address allowed to decrypt run totals.
    /// @param token_ ERC-7984 confidential token for settlement, or
    ///        `address(0)` for ledger-only mode (claims disabled).
    constructor(address auditor_, address token_) {
        if (auditor_ == address(0)) revert ZeroAddress();
        employer = msg.sender;
        auditor = auditor_;
        token = IERC7984(token_);
    }

    /// @notice Start a new payroll run. Returns its id (1-based).
    function startRun() external onlyEmployer returns (uint256 runId) {
        runId = ++latestRunId;
        Run storage run = _runs[runId];
        run.exists = true;
        // Seed the total with an encrypted zero so every submission goes
        // through FHE.add and the total handle is never aliased to an
        // individual salary handle (which would ACL-allow the auditor on
        // that salary when the total is granted).
        run.total = FHE.asEuint64(0);
        FHE.allowThis(run.total);
        emit RunStarted(runId);
    }

    /// @notice Submit one employee's encrypted salary into an open run.
    /// @param runId Run started with {startRun}, not yet finalized.
    /// @param employee Employee who will be allowed to decrypt this salary.
    /// @param encryptedSalary Salary encrypted client-side for this contract
    ///        and for `msg.sender` (the employer) as the input user.
    /// @param inputProof Proof binding the encrypted input to this contract
    ///        and sender, verified by `FHE.fromExternal`.
    function submitSalary(
        uint256 runId,
        address employee,
        externalEuint64 encryptedSalary,
        bytes calldata inputProof
    ) external onlyEmployer {
        Run storage run = _openRun(runId);
        if (employee == address(0)) revert ZeroAddress();
        if (_submitted[runId][employee]) revert DuplicateSalary(runId, employee);

        euint64 salary = FHE.fromExternal(encryptedSalary, inputProof);

        // Employee can decrypt their own salary; contract keeps access so
        // the handle stays usable. Nobody else is allowed on this handle:
        // not the auditor, not other employees, not even the employer
        // (who already knows the plaintext they encrypted off-chain).
        FHE.allowThis(salary);
        FHE.allow(salary, employee);
        _salaries[runId][employee] = salary;
        _submitted[runId][employee] = true;

        // Accumulate the encrypted total on ciphertexts only.
        euint64 newTotal = FHE.add(run.total, salary);
        run.total = newTotal;
        run.employeeCount += 1;

        // Every FHE operation produces a new handle, so ACL grants for the
        // total must be re-issued on each update: contract itself, auditor
        // (selective disclosure of the total only) and employer.
        FHE.allowThis(newTotal);
        FHE.allow(newTotal, auditor);
        FHE.allow(newTotal, employer);

        emit SalarySubmitted(runId, employee);
    }

    /// @notice Lock a run. After finalization no salary can be added.
    function finalizeRun(uint256 runId) external onlyEmployer {
        Run storage run = _openRun(runId);
        if (run.employeeCount == 0) revert RunEmpty(runId);
        run.finalized = true;
        emit RunFinalized(runId, run.employeeCount);
    }

    /// @notice Claim your salary for a finalized run. The encrypted salary
    ///         amount is transferred from this contract's confidential token
    ///         balance to you; the amount stays encrypted end-to-end and
    ///         the event carries no amount.
    /// @dev One-shot per employee per run. The token is granted transient
    ///      ACL access to the salary handle for this call only. The
    ///      employer must have funded this contract with at least the run
    ///      total (see contract-level settlement note): if under-funded,
    ///      the token may transfer less than the salary, and the shortfall
    ///      is visible to the employee via {claimedAmountHandle}.
    /// @return transferred Encrypted amount actually transferred.
    function claimSalary(uint256 runId) external returns (euint64 transferred) {
        if (address(token) == address(0)) revert SettlementNotConfigured();
        Run storage run = _runs[runId];
        if (!run.exists) revert RunNotFound(runId);
        if (!run.finalized) revert RunNotFinalized(runId);
        if (!_submitted[runId][msg.sender]) revert NoSalary(runId, msg.sender);
        if (_claimed[runId][msg.sender]) revert AlreadyClaimed(runId, msg.sender);

        // Mark before the external call: no re-claim even if the token
        // were to call back.
        _claimed[runId][msg.sender] = true;

        euint64 salary = _salaries[runId][msg.sender];
        FHE.allowTransient(salary, address(token));
        transferred = token.confidentialTransfer(msg.sender, salary);
        _claimedAmounts[runId][msg.sender] = transferred;

        emit SalaryClaimed(runId, msg.sender);
    }

    /// @notice Rotate the auditor. The new auditor is granted every existing
    ///         run total; future totals go only to the new auditor. Grants
    ///         already given to the previous auditor cannot be revoked
    ///         (FHE ACL has no revoke), see contract-level note.
    /// @dev Loops over all runs; intended for rare rotation, not per-run use.
    function setAuditor(address newAuditor) external onlyEmployer {
        if (newAuditor == address(0)) revert ZeroAddress();
        address previousAuditor = auditor;
        auditor = newAuditor;
        for (uint256 runId = 1; runId <= latestRunId; ++runId) {
            Run storage run = _runs[runId];
            if (run.employeeCount > 0) {
                FHE.allow(run.total, newAuditor);
            }
        }
        emit AuditorUpdated(previousAuditor, newAuditor);
    }

    /// @notice Encrypted salary handle for an employee in a run.
    /// @dev Returns the zero handle if nothing was submitted. Holding the
    ///      handle is not enough to decrypt: the FHE ACL decides that.
    function salaryHandle(uint256 runId, address employee) external view returns (euint64) {
        return _salaries[runId][employee];
    }

    /// @notice Encrypted total handle for a run (zero handle if empty).
    function totalHandle(uint256 runId) external view returns (euint64) {
        return _runs[runId].total;
    }

    /// @notice Public metadata of a run. Contains no amounts.
    function runInfo(uint256 runId)
        external
        view
        returns (uint32 employeeCount, bool finalized, bool exists)
    {
        Run storage run = _runs[runId];
        return (run.employeeCount, run.finalized, run.exists);
    }

    /// @notice Whether a salary was already submitted for this employee.
    function hasSalary(uint256 runId, address employee) external view returns (bool) {
        return _submitted[runId][employee];
    }

    /// @notice Whether an employee already claimed their salary in a run.
    function hasClaimed(uint256 runId, address employee) external view returns (bool) {
        return _claimed[runId][employee];
    }

    /// @notice Encrypted amount actually transferred to an employee on
    ///         claim (zero handle before claiming). Lets the employee
    ///         verify they received the full salary; decryption rights on
    ///         this handle are granted by the token implementation.
    function claimedAmountHandle(uint256 runId, address employee) external view returns (euint64) {
        return _claimedAmounts[runId][employee];
    }

    function _openRun(uint256 runId) private view returns (Run storage run) {
        run = _runs[runId];
        if (!run.exists) revert RunNotFound(runId);
        if (run.finalized) revert RunAlreadyFinalized(runId);
    }
}
