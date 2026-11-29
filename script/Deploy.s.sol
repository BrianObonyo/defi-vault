// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {Vault} from "../src/Vault.sol";
import {MockToken} from "../src/MockToken.sol";

/// @title Deploy
/// @author Brian Obonyo (https://github.com/BrianObonyo)
/// @notice Deploys a MockToken and a Vault that holds it. TESTNET USE ONLY: MockToken has an open
///         mint, so the token is worthless by design.
/// @dev Example (Base Sepolia, signing with a Foundry keystore account):
///        forge script script/Deploy.s.sol --rpc-url $RPC_URL --account <keystore-name> --broadcast
///      Optional environment variable: DEPOSIT_CAP, in wei (default 1,000,000e18).
///
///      The performance fee starts at zero. To turn it on later, the owner calls proposeFee(),
///      waits FEE_CHANGE_DELAY (2 days), then calls executeFee().
contract Deploy is Script {
    function run() external returns (MockToken token, Vault vault) {
        // Read the cap from the environment, falling back to a default.
        uint256 cap = vm.envOr("DEPOSIT_CAP", uint256(1_000_000e18));

        vm.startBroadcast();

        // Inside a broadcast, `msg.sender` is the script's default sender, not the account that
        // actually signs the transactions. readCallers() returns the real broadcaster, which is
        // the address that should own the vault.
        (, address deployer,) = vm.readCallers();

        token = new MockToken("Mock Token", "MOCK");
        vault = new Vault(token, "Vault Share", "vMOCK", deployer, cap);

        vm.stopBroadcast();

        console.log("MockToken:", address(token));
        console.log("Vault:    ", address(vault));
        console.log("Owner:    ", deployer);
    }
}
