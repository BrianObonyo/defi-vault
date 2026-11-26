// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {Vault} from "../src/Vault.sol";
import {MockToken} from "../src/MockToken.sol";

/// Deploys MockToken and Vault. TESTNET USE ONLY: MockToken has an open mint.
///
/// Example (Base Sepolia):
///   forge script script/Deploy.s.sol --rpc-url $RPC_URL --account <keystore-name> --broadcast
///
/// Optional env: DEPOSIT_CAP (in wei, default 1,000,000e18).
contract Deploy is Script {
    function run() external returns (MockToken token, Vault vault) {
        uint256 cap = vm.envOr("DEPOSIT_CAP", uint256(1_000_000e18));

        vm.startBroadcast();
        (, address deployer,) = vm.readCallers();

        token = new MockToken("Mock Token", "MOCK");
        vault = new Vault(token, "Vault Share", "vMOCK", deployer, cap);
        vm.stopBroadcast();

        console.log("MockToken:", address(token));
        console.log("Vault:    ", address(vault));
        console.log("Owner:    ", deployer);
    }
}
