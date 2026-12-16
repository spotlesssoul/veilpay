# VeilPay — confidential payroll with selective disclosure

Onchain payroll normally publishes everyone's salary. VeilPay runs
payroll over FHE-encrypted amounts (Zama Protocol) on BNB Smart Chain
testnet: the employer submits an encrypted salary per employee, the
contract accumulates an encrypted total without ever seeing a plaintext
amount, each employee can decrypt only their own salary, and an auditor
gets selective disclosure of the run total alone for compliance checks.
Settlement moves as a confidential ERC-7984 token.

Built for the Zama track of the BNB Privacy Hackathon. The dashboard
in `index.html` is the live website: **https://veilpay-one.vercel.app/**
It is a working wallet console, not a static snapshot: connect a
wallet and the role is detected automatically from the address
(employer, roster employee, or public observer), and the payroll
actions below execute against the deployed testnet contract.

## Honest status (2026-12-16)

### Verified

- **Deployed on BSC testnet (chain 97):**
  `0x2d78729d1a2f65927dd535f67d09d71d0fcedcb5`
  (deploy tx `0x3b00d7addb271bf56da6557678f89a7eb5ae3853e2b7351e702b87ba7c4291d9`,
  block 148818164). Onchain bytecode matched the local build outside the
  employer/auditor/token immutables; `employer() = auditor() = deployer`,
  `token()` = cUSDCMock below.
- **Funded + payroll run 1 executed on testnet:** mint → approve → wrap
  10 USDCMock into cUSDCMock for VeilPay, `startRun()` → run 1, then
  three FHE-encrypted salaries submitted (amounts never appear in any
  transaction) and the run finalized. Final on-page state read back
  after each step: `employeeCount=3`, `finalized=true`, all three
  employees `hasSalary=true`.
  - Salary 1: `0x819aa14d41870c26e948349c5e6bcecfd1fe4ebc252782ad2a142f94676a32a4` (block 148824029)
  - Salary 2: `0x54294cd29287d18c0d64851559f942084675e2c3a3c60c2e09d3009b1f51b86f` (block 148824289)
  - Salary 3: `0x70482f6bd7b026c2e968c6b8f8de48eabc7cd9d78d4518444e123386a2e6b10a` (block 148824747)
  - Finalize: `0x878c5bba1230803940b338a2dce6eb78834ee2b4ab059aa7b028484670c26eb6` (block 148825060)
  - Explorer: `https://testnet.bscscan.com/tx/<hash>`
- **Live settlement executed end to end (2026-12-16 evening WIB):**
  all three employees claimed their encrypted salary from their own
  wallets (`claimSalary`), each approved in MetaMask by the account
  holder. Encrypted amounts moved without any plaintext amount
  appearing publicly.
  - Claim 1: `0x39a08c6e1fbf4674193027a0663bfc117fd4ac80a38e4f544b4b03c716d577b5` (block 148828825)
  - Claim 2: `0x3c7c679c76868d6047168fa6bf14ca1dc4be2043fcdbb2d3d5b7c5e819ee80b8` (block 148829189)
  - Claim 3: `0xc66a3952b69b1e7566fa1b8c626889d315330fd98218c054f90c1270bac1dbaf` (block 148829714)
  - Independently re-verified 2026-12-16 via public BSC testnet RPC
    (`eth_getTransactionReceipt`): deploy, 3 salary submissions,
    finalize, and 3 claims all returned status `0x1` at the blocks
    listed above, addressed to the VeilPay contract.
- **13/13 local tests pass** (10 payroll/ACL + 3 settlement) on the
  cleartext FHEVM stack `@fhevm/forge@0.14.2`: 3-employee payroll
  (auditor total = exact sum, each employee decrypts only their own
  salary), ACL design (auditor/peer/employer not allowed on salary
  handles; employee not allowed on the total; nothing publicly
  decryptable), 1-employee total-handle aliasing regression, run
  independence, auditor rotation, amount-free events, reverts for
  non-employer/duplicate/finalized/unknown/zero/empty run, chain gating
  (chain 97 ok, unsupported chain reverts), anti-double-claim settlement.
- Contract `src/VeilPay.sol` compiles (solc 0.8.24, cancun) inheriting
  `ZamaBscConfig` from `@fhevm/solidity@0.14.9` — the only release with
  BSC support (tag `next`; `latest` 0.13.4 has no BSC, verified from
  the tarball contents).
- **Mock settlement token verified onchain via RPC** 2026-12-16:
  cUSDCMock `0xbD875FBC6048461f703691793049Da082CeF9e78`, decimals 6,
  rate 1, underlying USDCMock, full ERC-7984 selector set, permissionless
  USDCMock mint (faucet). 
- Input encryption uses `@zama-fhe/sdk@3.9.2`, preset `bscTestnet`,
  testnet relayer without an API key. The SDK reads host contracts
  through the connected wallet (EIP-1193 provider) instead of a public
  RPC URL, which proved unreliable from the browser.
- **Live dashboard verified end to end (2026-12-16 night WIB)** at
  https://veilpay-one.vercel.app/ , every wallet popup approved by the
  account holder in MetaMask:
  - **Wallet login with automatic role detection:** Connect Wallet /
    Login opens the MetaMask account picker; when MetaMask permits
    several accounts, the page shows a role-labelled in-page picker
    and never picks the first account for you. Employer address →
    HR Admin / Employer, roster address → Employee (own slip only),
    any other address → Public Observer. Switch Account / Disconnect
    included.
  - **Decrypt Total (real decryption):** employer wallet signed the
    EIP-712 permit and the run-1 total decrypted in-browser to
    **9 cUSDCMock**; nothing was revealed before the signature.
  - **Top-Up Vault (real transactions):** mint → approve → wrap
    10 cUSDCMock into the contract from the dashboard
    (wrap tx `0xac2b9fb37ca5a48c7b4ee0d63dc1a9a8c1b4b56ddf47a9a91b7a04fc40d8d5a34`,
    block 148836617).
  - **Run Batch Payroll (real run 2):** `startRun` → three encrypted
    `submitSalary` → `finalizeRun` executed from the dashboard;
    run #2 finalized with `employeeCount=3`
    (finalize tx `0xd8bf14432a877d316811e9ad6767feef94fb0d698d50585c7abc9f5e71049cf5`,
    block 148837055). Amounts stayed encrypted throughout.
  - **Employee View Slip (real decryption):** logged in as Employee 1,
    colleagues' rows stayed sealed, and the employee's own run-1 slip
    decrypted in-browser to **2 cUSDCMock** after that employee wallet
    signed the permit. A mismatched connected wallet is refused and
    reveals nothing.
  - Add Employee (local roster entry, included in the next run),
    editable Settings (stored locally, applied to the dashboard),
    role views, search, and CSV export all work; actions locked for a
    role show the reason.

### Not yet done / not yet verified

- Dashboard display data (roster, Batch #01, audit trail) reflects the
  verified run-1 state; newly added employees and settings are stored
  in the browser only until submitted onchain. In this demo the
  auditor address equals the employer address, so the Auditor view is
  a role preview of the same wallet, not a separate party.
- Demo video published: https://youtu.be/JprWWxz2AHI (2:45, narrated;
  total/slip decryption narrated as the verified live wallet test
  above, not repeated on camera). X introduction thread published:
  https://x.com/spotlesssoulhq/status/2133243408881987863 . The
  hackathon submission itself is still pending.
- Live decryption latency and relayer/KMS behaviour under load are
  untested beyond the runs above.

## Confidentiality design — what is public vs encrypted

| Public (any observer) | Encrypted |
|---|---|
| Employer/employee/auditor addresses | Each employee's salary amount |
| Run timing and structure, employee count | Payroll total (employer + auditor only) |
| `SalarySubmitted(runId, employee)` events | Handle contents — handles are visible, values are not |

Employee names never go onchain; only wallet addresses are recorded.
The address-to-name mapping stays in the company's offchain records.

Honest limits, not hidden: FHE ACL grants cannot be revoked (rotating
the auditor does not revoke access to old totals), and on a 1-employee
run the exact total equals that salary — a minimum batch size is
recommended. The wrap amount that funds the contract is plaintext, so
employers should over-fund with a round amount to hide the exact total.
Details in the NatSpec of `src/VeilPay.sol`.

## Run the local tests

Requires Node.js + Foundry (`forge`).

```sh
npm install
forge test -vv
# Ran 13 tests ... 13 passed; 0 failed; 0 skipped
```

Versions pinned exactly in `package.json`: `@fhevm/solidity 0.14.9`,
`@fhevm/forge 0.14.2`, `encrypted-types 0.0.4`, `forge-std v1.11.0`.

## Layout

```
src/VeilPay.sol              payroll + settlement (ZamaBscConfig, euint64)
src/interfaces/IERC7984.sol  confidential-token interface (selectors RPC-verified)
test/VeilPay.t.sol           10 payroll/ACL cleartext tests (TestFhevm)
test/VeilPaySettlement.t.sol 3 claim/settlement tests + local ERC-7984 mock
foundry.toml                 solc 0.8.24, evm cancun
index.html                   live wallet dashboard / website (veilpay-one.vercel.app)
script/Deploy.s.sol          BSC testnet deploy script (chain 97 only)
```
