// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {VeilPay} from "../src/VeilPay.sol";

/// @notice Deploy VeilPay to BSC testnet (chain 97).
/// @dev Signing: the deployer signs with their own wallet. NEVER put a private key in this repo,
///      chat, or shell history. Use a Foundry keystore account imported
///      locally by the deployer, e.g.:
///        cast wallet import spotlesssoul-testnet --interactive
///        forge script script/Deploy.s.sol --rpc-url https://bsc-testnet-rpc.publicnode.com \
///          --account spotlesssoul-testnet --broadcast
///      Env: AUDITOR (address, defaults to deployer for the smoke demo),
///           TOKEN (defaults to BSC testnet cUSDCMock, verified on-chain
///           2026-12-16, verified on-chain 2026-12-16).
contract Deploy is Script {
    address internal constant C_USDC_MOCK = 0xbD875FBC6048461f703691793049Da082CeF9e78;

    function run() external returns (VeilPay veilPay) {
        require(block.chainid == 97, "Deploy: BSC testnet (97) only");
        address auditor = vm.envOr("AUDITOR", msg.sender);
        address token = vm.envOr("TOKEN", C_USDC_MOCK);
        vm.startBroadcast();
        veilPay = new VeilPay(auditor, token);
        vm.stopBroadcast();
        console.log("VeilPay deployed:", address(veilPay));
        console.log("Employer (deployer):", veilPay.employer());
        console.log("Auditor:", auditor);
        console.log("Token (cUSDCMock):", token);
    }
}
