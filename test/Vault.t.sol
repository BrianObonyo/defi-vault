// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {Vault} from "../src/Vault.sol";
import {MockToken} from "../src/MockToken.sol";

/// @title VaultTest
/// @author Brian Obonyo (https://github.com/BrianObonyo)
/// @notice Core behaviour of the vault: deposit and redeem, yield, the deposit cap, pause, access
///         control, and the first-depositor (share inflation) attack.
/// @dev Fee maths is tested in Vault.fees.t.sol and fee administration in Vault.timelock.t.sol.
///      Hostile tokens, ownership and slippage are in Vault.hardening.t.sol.
contract VaultTest is Test {
    MockToken internal token;
    Vault internal vault;

    address internal owner = makeAddr("owner");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    uint256 internal constant CAP = 1_000_000e18;

    function setUp() public {
        token = new MockToken("Mock Token", "MOCK");
        vault = new Vault(token, "Vault Share", "vMOCK", owner, CAP);

        token.mint(alice, 100_000e18);
        token.mint(bob, 100_000e18);

        vm.prank(alice);
        token.approve(address(vault), type(uint256).max);
        vm.prank(bob);
        token.approve(address(vault), type(uint256).max);
    }

    // ---------------------------------------------------------------------
    // Setup / metadata
    // ---------------------------------------------------------------------

    function test_Setup() public view {
        assertEq(vault.asset(), address(token));
        assertEq(vault.owner(), owner);
        assertEq(vault.depositCap(), CAP);
        assertEq(vault.totalAssets(), 0);
        assertEq(vault.totalSupply(), 0);
        assertFalse(vault.paused());
    }

    // ---------------------------------------------------------------------
    // Deposit / redeem
    // ---------------------------------------------------------------------

    function test_DepositMintsShares() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(1_000e18, alice);

        assertGt(shares, 0);
        assertEq(vault.balanceOf(alice), shares);
        assertEq(vault.totalAssets(), 1_000e18);
        assertEq(token.balanceOf(address(vault)), 1_000e18);
    }

    function test_RedeemReturnsAssets() public {
        vm.startPrank(alice);
        uint256 shares = vault.deposit(1_000e18, alice);
        uint256 assetsOut = vault.redeem(shares, alice, alice);
        vm.stopPrank();

        assertEq(vault.balanceOf(alice), 0);
        assertLe(assetsOut, 1_000e18, "vault must never pay out more than was deposited");
        assertApproxEqAbs(assetsOut, 1_000e18, 1);
    }

    function test_YieldRaisesShareValue() public {
        vm.prank(alice);
        vault.deposit(1_000e18, alice);

        // Simulate yield by sending tokens straight to the vault.
        token.mint(address(vault), 100e18);

        // Alice's claim should now be ~1,100 tokens (tiny rounding loss to virtual shares).
        assertApproxEqAbs(vault.maxWithdraw(alice), 1_100e18, 10);

        // A later depositor does not get a share of yield earned before they joined.
        vm.prank(bob);
        vault.deposit(1_000e18, bob);
        assertApproxEqAbs(vault.maxWithdraw(bob), 1_000e18, 10);
    }

    function test_WithdrawByApprovedSpender() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(1_000e18, alice);

        // Bob cannot redeem Alice's shares without allowance.
        vm.prank(bob);
        vm.expectRevert();
        vault.redeem(shares, bob, alice);

        vm.prank(alice);
        vault.approve(bob, shares);

        vm.prank(bob);
        vault.redeem(shares, bob, alice);
        assertEq(vault.balanceOf(alice), 0);
        assertGt(token.balanceOf(bob), 100_000e18);
    }

    // ---------------------------------------------------------------------
    // Deposit cap
    // ---------------------------------------------------------------------

    function test_MaxDepositShrinksAsPoolFills() public {
        assertEq(vault.maxDeposit(alice), CAP);

        vm.prank(alice);
        vault.deposit(10_000e18, alice);

        assertEq(vault.maxDeposit(alice), CAP - 10_000e18);
    }

    function test_DepositAboveCapReverts() public {
        vm.prank(owner);
        vault.setDepositCap(5_000e18);

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                ERC4626.ERC4626ExceededMaxDeposit.selector, alice, 5_001e18, 5_000e18
            )
        );
        vault.deposit(5_001e18, alice);
    }

    function test_DepositUpToCapSucceeds() public {
        vm.prank(owner);
        vault.setDepositCap(5_000e18);

        vm.prank(alice);
        vault.deposit(5_000e18, alice);

        assertEq(vault.maxDeposit(alice), 0);
    }

    function test_MintAtMaxMintStaysWithinCap() public {
        vm.prank(owner);
        vault.setDepositCap(5_000e18);

        uint256 maxShares = vault.maxMint(alice);
        vm.prank(alice);
        vault.mint(maxShares, alice);

        assertLe(vault.totalAssets(), 5_000e18);
    }

    function test_LoweringCapDoesNotAffectWithdrawals() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(10_000e18, alice);

        vm.prank(owner);
        vault.setDepositCap(1e18);

        assertEq(vault.maxDeposit(alice), 0);

        vm.prank(alice);
        vault.redeem(shares, alice, alice);
        assertEq(vault.balanceOf(alice), 0);
    }

    // ---------------------------------------------------------------------
    // Pause
    // ---------------------------------------------------------------------

    function test_PauseBlocksDepositsAndMints() public {
        vm.prank(owner);
        vault.pause();

        assertEq(vault.maxDeposit(alice), 0);
        assertEq(vault.maxMint(alice), 0);

        vm.startPrank(alice);
        vm.expectRevert();
        vault.deposit(1e18, alice);
        vm.expectRevert();
        vault.mint(1e18, alice);
        vm.stopPrank();
    }

    function test_PauseDoesNotBlockWithdrawals() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(1_000e18, alice);

        vm.prank(owner);
        vault.pause();

        vm.prank(alice);
        uint256 assetsOut = vault.redeem(shares, alice, alice);
        assertApproxEqAbs(assetsOut, 1_000e18, 1);
    }

    function test_UnpauseRestoresDeposits() public {
        vm.startPrank(owner);
        vault.pause();
        vault.unpause();
        vm.stopPrank();

        vm.prank(alice);
        vault.deposit(1e18, alice);
        assertGt(vault.balanceOf(alice), 0);
    }

    // ---------------------------------------------------------------------
    // Access control
    // ---------------------------------------------------------------------

    function test_OnlyOwnerCanPause() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vault.pause();
    }

    function test_OnlyOwnerCanUnpause() public {
        vm.prank(owner);
        vault.pause();

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vault.unpause();
    }

    function test_OnlyOwnerCanSetCap() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vault.setDepositCap(1);
    }

    function test_SetCapAboveMaxReverts() public {
        // Read the constant first: vm.prank only applies to the very next call.
        uint256 maxCap = vault.MAX_DEPOSIT_CAP();
        uint256 tooHigh = maxCap + 1;

        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(Vault.DepositCapTooHigh.selector, tooHigh, maxCap));
        vault.setDepositCap(tooHigh);
    }

    function test_ConstructorRejectsCapAboveMax() public {
        uint256 tooHigh = type(uint256).max;
        vm.expectRevert(
            abi.encodeWithSelector(Vault.DepositCapTooHigh.selector, tooHigh, type(uint128).max)
        );
        new Vault(token, "Vault Share", "vMOCK", owner, tooHigh);
    }

    /// Regression: with an uncapped (uint256.max) cap, maxMint() used to revert on overflow.
    function test_MaxMintDoesNotRevertAtMaxCap() public {
        uint256 maxCap = vault.MAX_DEPOSIT_CAP();

        vm.prank(owner);
        vault.setDepositCap(maxCap);
        assertGt(vault.maxMint(alice), 0);
    }

    function test_SetCapEmitsEvent() public {
        vm.expectEmit(address(vault));
        emit Vault.DepositCapUpdated(CAP, 42);
        vm.prank(owner);
        vault.setDepositCap(42);
    }

    // ---------------------------------------------------------------------
    // First-depositor (inflation) attack
    // ---------------------------------------------------------------------

    /// Attacker deposits 1 wei, donates a large amount directly to the vault to inflate the share
    /// price, hoping the victim's deposit rounds down to zero shares. With the decimals offset the
    /// attack must lose money and the victim must keep (almost) everything.
    function test_InflationAttackIsUnprofitable() public {
        address attacker = makeAddr("attacker");
        uint256 donation = 10_000e18;
        uint256 victimDeposit = 10_000e18;

        token.mint(attacker, donation + 1);

        vm.startPrank(attacker);
        token.approve(address(vault), type(uint256).max);
        vault.deposit(1, attacker);
        token.transfer(address(vault), donation);
        vm.stopPrank();

        vm.prank(alice);
        uint256 victimShares = vault.deposit(victimDeposit, alice);
        assertGt(victimShares, 0, "victim must not be rounded down to zero shares");

        uint256 victimOut = vault.previewRedeem(victimShares);
        uint256 attackerOut = vault.previewRedeem(vault.balanceOf(attacker));

        assertLt(attackerOut, donation + 1, "attacker must lose money");
        assertGt(victimOut, (victimDeposit * 999) / 1000, "victim loses less than 0.1%");
    }
}
