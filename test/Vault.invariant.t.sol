// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Test, console} from "forge-std/Test.sol";
import {Vault} from "../src/Vault.sol";
import {MockToken} from "../src/MockToken.sol";
import {VaultHandler} from "./handlers/VaultHandler.sol";

/// @title VaultInvariantTest
/// @author Brian Obonyo (https://github.com/BrianObonyo)
/// @notice Properties that must hold after ANY sequence of actions.
/// @dev How it works: Foundry repeatedly calls random functions on `VaultHandler` (deposit, mint,
///      withdraw, redeem, donate, change cap, change fee, pause). After each random sequence it
///      runs every `invariant_*` function below, and every one of them must pass. A failure
///      prints the exact sequence of calls that broke the rule.
contract VaultInvariantTest is Test {
    MockToken internal token;
    Vault internal vault;
    VaultHandler internal handler;

    address internal owner = makeAddr("owner");

    function setUp() public {
        token = new MockToken("Mock Token", "MOCK");
        vault = new Vault(token, "Vault Share", "vMOCK", owner, 1e30);
        handler = new VaultHandler(vault, token, owner, 3);

        // Start with a 10% fee so fee settlement is exercised in every run. The handler also
        // changes the rate at random.
        // Read these first: vm.prank/startPrank would be used up by the view calls.
        address treasury = handler.treasury();
        uint256 delay = vault.FEE_CHANGE_DELAY();
        vm.startPrank(owner);
        vault.proposeFee(1_000, treasury);
        vm.warp(block.timestamp + delay);
        vault.executeFee();
        vm.stopPrank();

        targetContract(address(handler));
    }

    /// The vault's accounting matches the tokens it actually holds.
    function invariant_TotalAssetsEqualsTokenBalance() public view {
        assertEq(vault.totalAssets(), token.balanceOf(address(vault)));
    }

    /// Independent bookkeeping: deposits + donations - withdrawals == what the vault holds.
    function invariant_AssetAccountingBalances() public view {
        assertEq(
            vault.totalAssets(),
            handler.ghostDeposited() + handler.ghostDonated() - handler.ghostWithdrawn()
        );
    }

    /// If every shareholder redeemed at once, the vault could pay everyone, including fee shares
    /// that are owed but not minted yet.
    function invariant_VaultIsSolvent() public view {
        uint256 allShares = vault.totalSupply() + vault.pendingFeeShares();
        assertLe(vault.previewRedeem(allShares), vault.totalAssets());
    }

    /// Share balances across all users and the fee recipient add up to total supply (no shares
    /// created from nothing).
    function invariant_SharesAddUp() public view {
        uint256 sum = vault.balanceOf(handler.treasury());
        for (uint256 i = 0; i < handler.actorsLength(); i++) {
            sum += vault.balanceOf(handler.actors(i));
        }
        assertEq(sum, vault.totalSupply());
    }

    /// The fee can never be set above the hard maximum.
    function invariant_FeeNeverExceedsMax() public view {
        assertLe(vault.feeBps(), vault.MAX_FEE_BPS());
    }

    /// No action ever lowers the effective share price (rounding favors the vault, and settling
    /// a fee must not move the price).
    function invariant_SharePriceNeverDecreases() public view {
        assertFalse(handler.priceDecreased());
    }

    /// Prints how many of each action actually executed, to confirm the run is exercising the vault.
    function invariant_CallSummary() public view {
        console.log("deposit    ", handler.calls("deposit"));
        console.log("mint       ", handler.calls("mint"));
        console.log("withdraw   ", handler.calls("withdraw"));
        console.log("redeem     ", handler.calls("redeem"));
        console.log("donate     ", handler.calls("donate"));
        console.log("setCap     ", handler.calls("setCap"));
        console.log("raiseFee   ", handler.calls("raiseFee"));
        console.log("decreaseFee", handler.calls("decreaseFee"));
        console.log("togglePause", handler.calls("togglePause"));
    }
}
