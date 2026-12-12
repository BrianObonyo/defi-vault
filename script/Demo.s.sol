// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {Vault} from "../src/Vault.sol";
import {MockToken} from "../src/MockToken.sol";

/// @title Demo
/// @author Brian Obonyo (https://github.com/BrianObonyo)
/// @notice Exercises a deployed vault end to end: mint test tokens, deposit, then redeem half.
///         Run it after Deploy.s.sol to leave a real, verifiable trail of transactions on the
///         explorer. TESTNET USE ONLY: it relies on MockToken's open mint.
/// @dev Required environment variables: VAULT and TOKEN (the addresses Deploy.s.sol printed).
///      Optional: DEMO_AMOUNT in wei (default 100e18).
///
///      It uses the slippage-protected entry points on purpose, so the demo also shows them
///      working: each call passes the previewed result as the limit, so it reverts if the share
///      price moves between the preview and the transaction.
contract Demo is Script {
    function run() external {
        Vault vault = Vault(vm.envAddress("VAULT"));
        MockToken token = MockToken(vm.envAddress("TOKEN"));
        uint256 amount = vm.envOr("DEMO_AMOUNT", uint256(100e18));

        vm.startBroadcast();

        // The account that signs the transactions (see the note in Deploy.s.sol).
        (, address user,) = vm.readCallers();

        // 1. Get test tokens and let the vault pull them.
        token.mint(user, amount);
        token.approve(address(vault), amount);

        // 2. Deposit, refusing any price worse than the preview.
        uint256 expectedShares = vault.previewDeposit(amount);
        uint256 shares = vault.depositWithMinShares(amount, user, expectedShares);

        // 3. Redeem half the shares, again with a limit.
        uint256 halfShares = shares / 2;
        uint256 expectedAssets = vault.previewRedeem(halfShares);
        uint256 assetsOut = vault.redeemWithMinAssets(halfShares, user, user, expectedAssets);

        vm.stopBroadcast();

        console.log("User:              ", user);
        console.log("Deposited:         ", amount);
        console.log("Shares received:   ", shares);
        console.log("Redeemed shares:   ", halfShares);
        console.log("Tokens back:       ", assetsOut);
        console.log("Vault totalAssets: ", vault.totalAssets());
        console.log("Vault totalSupply: ", vault.totalSupply());
    }
}
