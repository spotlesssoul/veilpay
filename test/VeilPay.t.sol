// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {externalEuint64} from "encrypted-types/EncryptedTypes.sol";
import {TestFhevm} from "@fhevm/forge/TestFhevm.sol";
import {IACL} from "@fhevm/forge/interfaces/IACL.sol";
import {euint64} from "@fhevm/solidity/lib/FHE.sol";
import {VeilPay} from "../src/VeilPay.sol";

/// @notice Local cleartext tests: TestFhevm deploys the cleartext FHEVM
///         stack (ACL/executor/verifiers) at the local-config addresses, so
///         encryption, FHE.add and ACL-checked user decryption run for real
///         against the same contract source that targets BSC testnet.
///         This proves contract logic and ACL design, NOT live BSC testnet
///         behaviour (relayer/KMS/coprocessor there are different).
contract VeilPayTest is TestFhevm {
    // ACL address of the local (31337) config in @fhevm/solidity ZamaConfig.
    IACL internal constant ACL = IACL(0x50157CFfD6bBFA2DECe204a89ec419c23ef5755D);

    VeilPay internal veilPay;

    address internal employer;
    uint256 internal employerKey;
    address internal auditor;
    uint256 internal auditorKey;
    address internal alice;
    uint256 internal aliceKey;
    address internal bob;
    uint256 internal bobKey;
    address internal carol;
    uint256 internal carolKey;

    // Salaries in micro-units (6 decimals): 5,000 / 7,500 / 3,250.
    uint64 internal constant SALARY_ALICE = 5_000_000_000;
    uint64 internal constant SALARY_BOB = 7_500_000_000;
    uint64 internal constant SALARY_CAROL = 3_250_000_000;

    function setUp() public override {
        super.setUp();
        (employer, employerKey) = makeAddrAndKey("employer");
        (auditor, auditorKey) = makeAddrAndKey("auditor");
        (alice, aliceKey) = makeAddrAndKey("alice");
        (bob, bobKey) = makeAddrAndKey("bob");
        (carol, carolKey) = makeAddrAndKey("carol");

        vm.prank(employer);
        veilPay = new VeilPay(auditor, address(0));
    }

    function _submit(uint256 runId, address employee, uint64 amount) internal {
        // Input is encrypted for this contract and for the employer, who
        // must therefore be msg.sender of submitSalary.
        (externalEuint64 enc, bytes memory proof) =
            encryptUint64(amount, address(veilPay), employer);
        vm.prank(employer);
        veilPay.submitSalary(runId, employee, enc, proof);
    }

    function _startRun() internal returns (uint256 runId) {
        vm.prank(employer);
        runId = veilPay.startRun();
    }

    function test_payrollThreeEmployees_totalAndOwnSalariesDecrypt() public {
        uint256 runId = _startRun();
        _submit(runId, alice, SALARY_ALICE);
        _submit(runId, bob, SALARY_BOB);
        _submit(runId, carol, SALARY_CAROL);

        vm.prank(employer);
        veilPay.finalizeRun(runId);

        (uint32 count, bool finalized, bool exists) = veilPay.runInfo(runId);
        assertEq(count, 3);
        assertTrue(finalized);
        assertTrue(exists);

        // Auditor decrypts ONLY the total: 5,000 + 7,500 + 3,250 = 15,750.
        assertEq(
            decrypt(veilPay.totalHandle(runId), address(veilPay), auditorKey),
            SALARY_ALICE + SALARY_BOB + SALARY_CAROL
        );
        // Employer can also decrypt the total.
        assertEq(
            decrypt(veilPay.totalHandle(runId), address(veilPay), employerKey),
            SALARY_ALICE + SALARY_BOB + SALARY_CAROL
        );
        // Each employee decrypts exactly their own salary.
        assertEq(decrypt(veilPay.salaryHandle(runId, alice), address(veilPay), aliceKey), SALARY_ALICE);
        assertEq(decrypt(veilPay.salaryHandle(runId, bob), address(veilPay), bobKey), SALARY_BOB);
        assertEq(decrypt(veilPay.salaryHandle(runId, carol), address(veilPay), carolKey), SALARY_CAROL);
    }

    function test_aclDesign_auditorAndPeersCannotDecryptSalaries() public {
        uint256 runId = _startRun();
        _submit(runId, alice, SALARY_ALICE);
        _submit(runId, bob, SALARY_BOB);

        bytes32 aliceSalary = euint64.unwrap(veilPay.salaryHandle(runId, alice));
        bytes32 bobSalary = euint64.unwrap(veilPay.salaryHandle(runId, bob));
        bytes32 total = euint64.unwrap(veilPay.totalHandle(runId));

        // Salary handles: only the employee (and the contract) are allowed.
        assertTrue(ACL.isAllowed(aliceSalary, alice));
        assertTrue(ACL.isAllowed(aliceSalary, address(veilPay)));
        assertFalse(ACL.isAllowed(aliceSalary, auditor));
        assertFalse(ACL.isAllowed(aliceSalary, bob));
        assertFalse(ACL.isAllowed(aliceSalary, employer));
        assertFalse(ACL.isAllowed(bobSalary, alice));
        assertFalse(ACL.isAllowed(bobSalary, auditor));

        // Total handle: auditor + employer + contract, never employees.
        assertTrue(ACL.isAllowed(total, auditor));
        assertTrue(ACL.isAllowed(total, employer));
        assertTrue(ACL.isAllowed(total, address(veilPay)));
        assertFalse(ACL.isAllowed(total, alice));
        assertFalse(ACL.isAllowed(total, bob));

        // Nothing is publicly decryptable.
        assertFalse(ACL.isAllowedForDecryption(aliceSalary));
        assertFalse(ACL.isAllowedForDecryption(total));
    }

    function test_singleEmployeeRun_auditorNotAllowedOnSalaryHandle() public {
        // Regression: total must not alias the only salary handle, otherwise
        // granting the auditor the total would grant the salary handle too.
        uint256 runId = _startRun();
        _submit(runId, alice, SALARY_ALICE);

        bytes32 aliceSalary = euint64.unwrap(veilPay.salaryHandle(runId, alice));
        bytes32 total = euint64.unwrap(veilPay.totalHandle(runId));
        assertTrue(aliceSalary != total);
        assertFalse(ACL.isAllowed(aliceSalary, auditor));
        assertEq(decrypt(veilPay.totalHandle(runId), address(veilPay), auditorKey), SALARY_ALICE);
    }

    function test_secondRun_independentTotal() public {
        uint256 run1 = _startRun();
        _submit(run1, alice, SALARY_ALICE);
        _submit(run1, bob, SALARY_BOB);
        vm.prank(employer);
        veilPay.finalizeRun(run1);

        uint256 run2 = _startRun();
        _submit(run2, alice, SALARY_CAROL);
        _submit(run2, carol, SALARY_BOB);

        assertEq(decrypt(veilPay.totalHandle(run1), address(veilPay), auditorKey), SALARY_ALICE + SALARY_BOB);
        assertEq(decrypt(veilPay.totalHandle(run2), address(veilPay), auditorKey), SALARY_CAROL + SALARY_BOB);
        // Alice's run-2 salary is a different handle/value than run-1.
        assertEq(decrypt(veilPay.salaryHandle(run2, alice), address(veilPay), aliceKey), SALARY_CAROL);
    }

    function test_setAuditor_newAuditorGetsExistingTotals() public {
        uint256 runId = _startRun();
        _submit(runId, alice, SALARY_ALICE);
        _submit(runId, bob, SALARY_BOB);

        (address newAuditor, uint256 newAuditorKey) = makeAddrAndKey("newAuditor");
        vm.prank(employer);
        veilPay.setAuditor(newAuditor);

        assertEq(veilPay.auditor(), newAuditor);
        assertEq(
            decrypt(veilPay.totalHandle(runId), address(veilPay), newAuditorKey),
            SALARY_ALICE + SALARY_BOB
        );
        // Documented limitation: the old auditor's grant cannot be revoked.
        assertTrue(ACL.isAllowed(euint64.unwrap(veilPay.totalHandle(runId)), auditor));
    }

    function test_eventsCarryNoAmounts() public {
        uint256 runId = _startRun();
        (externalEuint64 enc, bytes memory proof) =
            encryptUint64(SALARY_ALICE, address(veilPay), employer);

        vm.expectEmit(true, true, false, true, address(veilPay));
        emit VeilPay.SalarySubmitted(runId, alice);
        vm.prank(employer);
        veilPay.submitSalary(runId, alice, enc, proof);
    }

    function test_revert_nonEmployerCannotSubmitOrStart() public {
        uint256 runId = _startRun();
        (externalEuint64 enc, bytes memory proof) =
            encryptUint64(SALARY_ALICE, address(veilPay), alice);

        vm.prank(alice);
        vm.expectRevert(VeilPay.NotEmployer.selector);
        veilPay.submitSalary(runId, alice, enc, proof);

        vm.prank(alice);
        vm.expectRevert(VeilPay.NotEmployer.selector);
        veilPay.startRun();
    }

    function test_revert_duplicateFinalizedUnknownZeroAndEmpty() public {
        uint256 runId = _startRun();
        _submit(runId, alice, SALARY_ALICE);

        // Duplicate employee in same run.
        (externalEuint64 enc, bytes memory proof) =
            encryptUint64(SALARY_BOB, address(veilPay), employer);
        vm.prank(employer);
        vm.expectRevert(abi.encodeWithSelector(VeilPay.DuplicateSalary.selector, runId, alice));
        veilPay.submitSalary(runId, alice, enc, proof);

        // Zero employee.
        vm.prank(employer);
        vm.expectRevert(VeilPay.ZeroAddress.selector);
        veilPay.submitSalary(runId, address(0), enc, proof);

        // Unknown run.
        vm.prank(employer);
        vm.expectRevert(abi.encodeWithSelector(VeilPay.RunNotFound.selector, 999));
        veilPay.submitSalary(999, bob, enc, proof);

        // Finalize, then submission must revert.
        vm.prank(employer);
        veilPay.finalizeRun(runId);
        vm.prank(employer);
        vm.expectRevert(abi.encodeWithSelector(VeilPay.RunAlreadyFinalized.selector, runId));
        veilPay.submitSalary(runId, bob, enc, proof);

        // Empty run cannot finalize.
        uint256 emptyRun = _startRun();
        vm.prank(employer);
        vm.expectRevert(abi.encodeWithSelector(VeilPay.RunEmpty.selector, emptyRun));
        veilPay.finalizeRun(emptyRun);
    }

    function test_chainGating_bscTestnetDeploys_unsupportedChainReverts() public {
        // ZamaBscConfig routes by chainid in the constructor. Deploying at
        // chainId 97 locally only proves config selection (protocol id
        // 10001 = testnet group); it does not talk to BSC testnet.
        vm.chainId(97);
        vm.prank(employer);
        VeilPay onBscTestnet = new VeilPay(auditor, address(0));
        assertEq(onBscTestnet.confidentialProtocolId(), 10001);

        vm.chainId(1); // Ethereum mainnet is not a BSC config chain.
        vm.prank(employer);
        vm.expectRevert();
        new VeilPay(auditor, address(0));

        vm.chainId(31337);
    }

    function test_revert_zeroAuditor() public {
        vm.prank(employer);
        vm.expectRevert(VeilPay.ZeroAddress.selector);
        new VeilPay(address(0), address(0));

        vm.prank(employer);
        vm.expectRevert(VeilPay.ZeroAddress.selector);
        veilPay.setAuditor(address(0));
    }
}
