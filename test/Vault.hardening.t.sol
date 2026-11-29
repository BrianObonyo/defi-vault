// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Vault} from "../src/Vault.sol";
import {MockToken} from "../src/MockToken.sol";
import {ReentrantToken} from "./mocks/ReentrantToken.sol";
import {FeeOnTransferToken} from "./mocks/FeeOnTransferToken.sol";

/// @title VaultHardeningTest
/// @author Brian Obonyo (https://github.com/BrianObonyo)
/// @notice Tests for the safety features added on top of plain ERC-4626: two-step ownership,
///         zero-share protection, slippage entry points, the reentrancy guard (using a hostile
///         token that calls back mid-transfer) and fee-on-transfer rejection.
contract VaultHardeningTest is Test {
    MockToken internal token;
    Vault internal vault;

    address internal owner = makeAddr("owner");
    address internal newOwner = makeAddr("newOwner");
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
    // Two-step ownership
    // ---------------------------------------------------------------------

    function test_OwnershipTransferNeedsAcceptance() public {
        vm.prank(owner);
        vault.transferOwnership(newOwner);

        // Still the old owner until the new one accepts.
        assertEq(vault.owner(), owner);
        assertEq(vault.pendingOwner(), newOwner);

        vm.prank(newOwner);
        vault.acceptOwnership();

        assertEq(vault.owner(), newOwner);
        assertEq(vault.pendingOwner(), address(0));
    }

    function test_OnlyPendingOwnerCanAccept() public {
        vm.prank(owner);
        vault.transferOwnership(newOwner);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vault.acceptOwnership();
    }

    function test_TransferToWrongAddressIsRecoverable() public {
        // Owner points ownership at a wrong address that will never accept...
        vm.prank(owner);
        vault.transferOwnership(alice);

        // ...but is still the owner and can correct it.
        vm.prank(owner);
        vault.pause();
        assertTrue(vault.paused());

        vm.prank(owner);
        vault.transferOwnership(newOwner);
        vm.prank(newOwner);
        vault.acceptOwnership();
        assertEq(vault.owner(), newOwner);
    }

    function test_OldOwnerLosesPowersAfterHandover() public {
        vm.prank(owner);
        vault.transferOwnership(newOwner);
        vm.prank(newOwner);
        vault.acceptOwnership();

        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, owner));
        vault.pause();

        vm.prank(newOwner);
        vault.pause();
        assertTrue(vault.paused());
    }

    function test_RenounceOwnershipIsDisabled() public {
        vm.prank(owner);
        vm.expectRevert(Vault.RenounceDisabled.selector);
        vault.renounceOwnership();

        assertEq(vault.owner(), owner);
    }

    // ---------------------------------------------------------------------
    // Zero-share protection
    // ---------------------------------------------------------------------

    /// After a large donation into an empty vault, one wei buys less than one share. Without the
    /// check the depositor would hand over tokens and receive nothing.
    function test_DepositThatMintsZeroSharesReverts() public {
        token.mint(address(vault), 1e18);
        assertEq(vault.previewDeposit(1), 0);

        vm.prank(alice);
        vm.expectRevert(Vault.ZeroShares.selector);
        vault.deposit(1, alice);

        assertEq(token.balanceOf(address(vault)), 1e18, "no tokens taken");
    }

    function test_MintOfZeroSharesReverts() public {
        vm.prank(alice);
        vm.expectRevert(Vault.ZeroShares.selector);
        vault.mint(0, alice);
    }

    // ---------------------------------------------------------------------
    // Slippage entry points
    // ---------------------------------------------------------------------

    function test_DepositWithMinSharesSucceedsWhenPriceUnchanged() public {
        uint256 expected = vault.previewDeposit(1_000e18);

        vm.prank(alice);
        uint256 shares = vault.depositWithMinShares(1_000e18, alice, expected);

        assertEq(shares, expected);
        assertEq(vault.balanceOf(alice), expected);
    }

    /// Alice previews her deposit, then the price is pushed up (donation) before her transaction
    /// lands. Plain deposit() would silently give her fewer shares. The slippage version reverts.
    function test_DepositWithMinSharesRevertsWhenPriceMovesAgainstDepositor() public {
        vm.prank(bob);
        vault.deposit(1_000e18, bob);

        uint256 expected = vault.previewDeposit(1_000e18);

        token.mint(address(vault), 1_000e18); // price roughly doubles

        vm.prank(alice);
        vm.expectPartialRevert(Vault.InsufficientShares.selector);
        vault.depositWithMinShares(1_000e18, alice, expected);

        // The unprotected path would have gone through with roughly half the shares.
        vm.prank(alice);
        uint256 worse = vault.deposit(1_000e18, alice);
        assertLt(worse, expected);
    }

    function test_RedeemWithMinAssets() public {
        vm.startPrank(alice);
        uint256 shares = vault.deposit(1_000e18, alice);
        uint256 expected = vault.previewRedeem(shares);

        // Asking for one wei more than the payout must revert.
        vm.expectPartialRevert(Vault.InsufficientAssets.selector);
        vault.redeemWithMinAssets(shares, alice, alice, expected + 1);

        uint256 out = vault.redeemWithMinAssets(shares, alice, alice, expected);
        vm.stopPrank();

        assertEq(out, expected);
        assertEq(vault.balanceOf(alice), 0);
    }

    // ---------------------------------------------------------------------
    // Reentrancy: hostile token that calls back into the vault mid-transfer
    // ---------------------------------------------------------------------

    function _deployWithReentrantToken() internal returns (ReentrantToken rt, Vault rv) {
        rt = new ReentrantToken();
        rv = new Vault(rt, "Vault Share", "vRE", owner, CAP);
        rt.mint(alice, 100_000e18);
        vm.prank(alice);
        rt.approve(address(rv), type(uint256).max);
    }

    function test_ReentrancyDuringDepositIsBlocked() public {
        (ReentrantToken rt, Vault rv) = _deployWithReentrantToken();

        // During the vault's transferFrom, the token tries to call deposit() again.
        rt.arm(address(rv), abi.encodeCall(rv.deposit, (uint256(1), alice)));

        vm.prank(alice);
        rv.deposit(1_000e18, alice);

        assertTrue(rt.hookFired(), "hook never ran, test proves nothing");
        assertFalse(rt.hookSucceeded(), "reentrant call must fail");
        assertEq(
            bytes4(rt.hookReturnData()),
            ReentrancyGuard.ReentrancyGuardReentrantCall.selector,
            "must fail because of the reentrancy guard"
        );
        assertEq(rv.totalAssets(), 1_000e18);
    }

    function test_ReentrancyDuringRedeemIsBlocked() public {
        (ReentrantToken rt, Vault rv) = _deployWithReentrantToken();

        vm.prank(alice);
        uint256 shares = rv.deposit(1_000e18, alice);

        // During the vault's transfer out, the token tries to call redeem() again. Alice redeems
        // only half, so she still holds shares: the re-entry passes ERC-4626's own balance checks
        // and can only be stopped by the reentrancy guard.
        rt.arm(address(rv), abi.encodeCall(rv.redeem, (uint256(1), alice, alice)));

        vm.prank(alice);
        rv.redeem(shares / 2, alice, alice);

        assertTrue(rt.hookFired(), "hook never ran, test proves nothing");
        assertFalse(rt.hookSucceeded(), "reentrant call must fail");
        assertEq(
            bytes4(rt.hookReturnData()),
            ReentrancyGuard.ReentrancyGuardReentrantCall.selector,
            "must fail because of the reentrancy guard"
        );
        assertEq(rv.balanceOf(alice), shares - shares / 2);
    }

    // ---------------------------------------------------------------------
    // Fee-on-transfer tokens are rejected, not mispriced
    // ---------------------------------------------------------------------

    function test_FeeOnTransferDepositReverts() public {
        FeeOnTransferToken ft = new FeeOnTransferToken();
        Vault fv = new Vault(ft, "Vault Share", "vFOT", owner, CAP);
        ft.mint(alice, 100_000e18);
        vm.prank(alice);
        ft.approve(address(fv), type(uint256).max);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Vault.UnsupportedAsset.selector, 1_000e18, 990e18));
        fv.deposit(1_000e18, alice);

        assertEq(ft.balanceOf(alice), 100_000e18, "everything rolled back");
        assertEq(fv.totalSupply(), 0);
    }
}
