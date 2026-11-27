// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Test, console} from "forge-std/Test.sol";
import {Vault} from "../src/Vault.sol";
import {MockToken} from "../src/MockToken.sol";
import {VaultHandler} from "./handlers/VaultHandler.sol";

/// Properties that must hold after ANY sequence of deposits, mints, withdrawals, redemptions,
/// donations, cap changes and pause toggles.
contract VaultInvariantTest is Test {
    MockToken internal token;
    Vault internal vault;
    VaultHandler internal handler;

    address internal owner = makeAddr("owner");

    function setUp() public {
        token = new MockToken("Mock Token", "MOCK");
        vault = new Vault(token, "Vault Share", "vMOCK", owner, 1e30);
        handler = new VaultHandler(vault, token, owner, 3);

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

    /// If every shareholder redeemed at once, the vault could pay everyone.
    function invariant_VaultIsSolvent() public view {
        assertLe(vault.previewRedeem(vault.totalSupply()), vault.totalAssets());
    }

    /// Share balances across all users add up to total supply (no shares created from nothing).
    function invariant_SharesAddUp() public view {
        uint256 sum;
        for (uint256 i = 0; i < handler.actorsLength(); i++) {
            sum += vault.balanceOf(handler.actors(i));
        }
        assertEq(sum, vault.totalSupply());
    }

    /// No action ever lowers the share price (rounding always favors the vault).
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
        console.log("togglePause", handler.calls("togglePause"));
    }
}
