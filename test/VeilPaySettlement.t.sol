// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {externalEuint64} from "encrypted-types/EncryptedTypes.sol";
import {TestFhevm} from "@fhevm/forge/TestFhevm.sol";
import {euint64} from "@fhevm/solidity/lib/FHE.sol";
import {VeilPay} from "../src/VeilPay.sol";
import {MockConfidentialToken} from "./mocks/MockConfidentialToken.sol";

/// @notice Settlement tests: VeilPay + a local ERC-7984 mock on the
///         cleartext FHEVM stack. Proves claim flow, one-shot claims and
///         encrypted balance movement locally; does NOT prove the deployed
///         BSC testnet cUSDCMock behaves identically (ABI/selector level
///         verified via RPC only, see ../../MOCK-VERIFICATION.md).
contract VeilPaySettlementTest is TestFhevm {
    MockConfidentialToken internal token;
    VeilPay internal veilPay;

    address internal employer;
    uint256 internal employerKey;
    address internal auditor;
    uint256 internal auditorKey;
    address internal alice;
    uint256 internal aliceKey;
    address internal bob;
    uint256 internal bobKey;

    // Micro-units (6 decimals): 5,000 / 7,500; funded total 12,500.
    uint64 internal constant SALARY_ALICE = 5_000_000_000;
    uint64 internal constant SALARY_BOB = 7_500_000_000;
    uint64 internal constant FUNDING = SALARY_ALICE + SALARY_BOB;

    function setUp() public override {
        super.setUp();
        (employer, employerKey) = makeAddrAndKey("employer");
        (auditor, auditorKey) = makeAddrAndKey("auditor");
        (alice, aliceKey) = makeAddrAndKey("alice");
        (bob, bobKey) = makeAddrAndKey("bob");

        token = new MockConfidentialToken();
        vm.prank(employer);
        veilPay = new VeilPay(auditor, address(token));
    }

    function _fund(uint64 amount) internal {
        // Employer mints (mock stand-in for wrap) directly to VeilPay.
        (externalEuint64 enc, bytes memory proof) =
            encryptUint64(amount, address(token), employer);
        vm.prank(employer);
        token.mint(address(veilPay), enc, proof);
    }

    function _payrollRun() internal returns (uint256 runId) {
        vm.prank(employer);
        runId = veilPay.startRun();
        (externalEuint64 encAlice, bytes memory proofAlice) =
            encryptUint64(SALARY_ALICE, address(veilPay), employer);
        vm.prank(employer);
        veilPay.submitSalary(runId, alice, encAlice, proofAlice);
        (externalEuint64 encBob, bytes memory proofBob) =
            encryptUint64(SALARY_BOB, address(veilPay), employer);
        vm.prank(employer);
        veilPay.submitSalary(runId, bob, encBob, proofBob);
    }

    function test_claim_movesEncryptedSalaryToEmployee() public {
        _fund(FUNDING);
        uint256 runId = _payrollRun();
        vm.prank(employer);
        veilPay.finalizeRun(runId);

        // Alice claims: her confidential balance becomes exactly her salary,
        // decryptable by her alone through the token balance handle.
        vm.expectEmit(true, true, false, true, address(veilPay));
        emit VeilPay.SalaryClaimed(runId, alice);
        vm.prank(alice);
        euint64 transferred = veilPay.claimSalary(runId);

        assertTrue(veilPay.hasClaimed(runId, alice));
        assertEq(decrypt(transferred, address(veilPay), aliceKey), SALARY_ALICE);
        assertEq(
            decrypt(veilPay.claimedAmountHandle(runId, alice), address(veilPay), aliceKey),
            SALARY_ALICE
        );
        assertEq(
            decrypt(token.confidentialBalanceOf(alice), address(token), aliceKey),
            SALARY_ALICE
        );

        // Bob claims his own, different amount.
        vm.prank(bob);
        veilPay.claimSalary(runId);
        assertEq(decrypt(token.confidentialBalanceOf(bob), address(token), bobKey), SALARY_BOB);

        // VeilPay's confidential balance is drained to zero after both
        // claims (funding exactly covered the run). Employer is not
        // ACL-allowed on VeilPay's balance handle by design, so this is
        // checked via the mock's balance handle ACL for the contract:
        // decrypt as the contract itself is not possible in this harness,
        // so instead assert both employees received full amounts (above)
        // and the auditor total still equals the funded total.
        assertEq(
            decrypt(veilPay.totalHandle(runId), address(veilPay), auditorKey),
            FUNDING
        );
    }

    function test_claim_reverts_doubleClaimAndStrangerAndUnfinalized() public {
        _fund(FUNDING);
        uint256 runId = _payrollRun();

        // Not finalized yet.
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(VeilPay.RunNotFinalized.selector, runId));
        veilPay.claimSalary(runId);

        vm.prank(employer);
        veilPay.finalizeRun(runId);

        // Stranger with no salary in the run.
        (address stranger,) = makeAddrAndKey("stranger");
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(VeilPay.NoSalary.selector, runId, stranger));
        veilPay.claimSalary(runId);

        // Unknown run.
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(VeilPay.RunNotFound.selector, 999));
        veilPay.claimSalary(999);

        // Double claim.
        vm.prank(alice);
        veilPay.claimSalary(runId);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(VeilPay.AlreadyClaimed.selector, runId, alice));
        veilPay.claimSalary(runId);
    }

    function test_claim_reverts_ledgerOnlyMode() public {
        vm.prank(employer);
        VeilPay ledgerOnly = new VeilPay(auditor, address(0));
        vm.prank(employer);
        uint256 runId = ledgerOnly.startRun();
        (externalEuint64 enc, bytes memory proof) =
            encryptUint64(SALARY_ALICE, address(ledgerOnly), employer);
        vm.prank(employer);
        ledgerOnly.submitSalary(runId, alice, enc, proof);
        vm.prank(employer);
        ledgerOnly.finalizeRun(runId);

        vm.prank(alice);
        vm.expectRevert(VeilPay.SettlementNotConfigured.selector);
        ledgerOnly.claimSalary(runId);
    }
}
