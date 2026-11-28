// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Vault} from "../src/Vault.sol";
import {MockToken} from "../src/MockToken.sol";

/// Performance fee: charged only on yield, settled by minting shares, and invisible to previews.
contract VaultFeesTest is Test {
    MockToken internal token;
    Vault internal vault;

    address internal owner = makeAddr("owner");
    address internal treasury = makeAddr("treasury");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    uint256 internal constant CAP = 1_000_000e18;
    uint256 internal constant TEN_PERCENT = 1_000;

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

    function _setFee(uint256 bps) internal {
        vm.prank(owner);
        vault.setFee(bps, treasury);
    }

    function _value(address who) internal view returns (uint256) {
        return vault.convertToAssets(vault.balanceOf(who));
    }

    // ---------------------------------------------------------------------
    // Configuration
    // ---------------------------------------------------------------------

    function test_FeeDefaultsToZero() public view {
        assertEq(vault.feeBps(), 0);
        assertEq(vault.feeRecipient(), address(0));
        assertEq(vault.pendingFeeShares(), 0);
    }

    function test_OnlyOwnerCanSetFee() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vault.setFee(TEN_PERCENT, treasury);
    }

    function test_SetFeeAboveMaxReverts() public {
        uint256 maxFee = vault.MAX_FEE_BPS();
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(Vault.FeeTooHigh.selector, maxFee + 1, maxFee));
        vault.setFee(maxFee + 1, treasury);
    }

    function test_SetFeeAtMaxSucceeds() public {
        uint256 maxFee = vault.MAX_FEE_BPS();
        _setFee(maxFee);
        assertEq(vault.feeBps(), maxFee);
    }

    function test_NonZeroFeeNeedsRecipient() public {
        vm.prank(owner);
        vm.expectRevert(Vault.ZeroFeeRecipient.selector);
        vault.setFee(TEN_PERCENT, address(0));
    }

    function test_SetFeeEmitsEvent() public {
        vm.expectEmit(address(vault));
        emit Vault.FeeUpdated(0, TEN_PERCENT, address(0), treasury);
        _setFee(TEN_PERCENT);
    }

    // ---------------------------------------------------------------------
    // What gets charged
    // ---------------------------------------------------------------------

    function test_NoFeeWhenFeeIsZero() public {
        vm.prank(alice);
        vault.deposit(1_000e18, alice);
        token.mint(address(vault), 100e18);

        assertEq(vault.pendingFeeShares(), 0);

        vm.prank(bob);
        vault.deposit(1e18, bob);
        assertEq(vault.balanceOf(treasury), 0);
    }

    function test_FeeIsTakenOnYieldOnly() public {
        _setFee(TEN_PERCENT);

        vm.prank(alice);
        vault.deposit(1_000e18, alice);
        token.mint(address(vault), 100e18); // 100 tokens of yield

        assertGt(vault.pendingFeeShares(), 0);

        // Any deposit settles the fee first.
        vm.prank(bob);
        vault.deposit(1e18, bob);

        // 10% of the 100 yield goes to the treasury, 90% stays with Alice.
        assertApproxEqAbs(_value(treasury), 10e18, 1e12);
        assertApproxEqAbs(_value(alice), 1_090e18, 1e12);
    }

    function test_NoFeeOnPrincipal() public {
        _setFee(TEN_PERCENT);

        vm.prank(alice);
        uint256 shares = vault.deposit(1_000e18, alice);
        vm.prank(bob);
        vault.deposit(5_000e18, bob);

        assertEq(vault.pendingFeeShares(), 0);

        vm.prank(alice);
        vault.redeem(shares, alice, alice);

        assertEq(vault.balanceOf(treasury), 0, "deposits and withdrawals are never charged");
    }

    /// After money leaves the vault the baseline must come down with it. Otherwise the next yield
    /// is only charged once the pool has regrown past its old size, and the recipient is shorted.
    function test_FeeIsChargedOnFullYieldAfterAWithdrawal() public {
        _setFee(TEN_PERCENT);

        vm.prank(alice);
        vault.deposit(1_000e18, alice);
        vm.prank(bob);
        uint256 bobShares = vault.deposit(1_000e18, bob);

        // Bob takes half his money out, so total assets drop below the last baseline.
        vm.prank(bob);
        vault.redeem(bobShares / 2, bob, bob);
        assertEq(vault.pendingFeeShares(), 0);

        // 100 tokens of fresh yield, all of it should carry the 10% fee.
        token.mint(address(vault), 100e18);
        _setFee(TEN_PERCENT);

        assertApproxEqAbs(_value(treasury), 10e18, 1e12);
    }

    function test_GainsBeforeFeeIsEnabledAreNotCharged() public {
        vm.prank(alice);
        vault.deposit(1_000e18, alice);
        token.mint(address(vault), 100e18); // yield while fee is off

        _setFee(TEN_PERCENT);
        assertEq(vault.pendingFeeShares(), 0, "old gains must not be charged retroactively");

        vm.prank(bob);
        vault.deposit(1e18, bob);
        assertEq(vault.balanceOf(treasury), 0);
    }

    function test_SecondRoundChargesOnlyNewGain() public {
        _setFee(TEN_PERCENT);
        vm.prank(alice);
        vault.deposit(1_000e18, alice);

        token.mint(address(vault), 100e18);
        _setFee(TEN_PERCENT); // settles round one
        uint256 afterRoundOne = vault.balanceOf(treasury);

        // No new yield: nothing more to charge.
        assertEq(vault.pendingFeeShares(), 0);
        _setFee(TEN_PERCENT);
        assertEq(vault.balanceOf(treasury), afterRoundOne);

        // New yield: more fee shares.
        token.mint(address(vault), 50e18);
        assertGt(vault.pendingFeeShares(), 0);
        _setFee(TEN_PERCENT);
        assertGt(vault.balanceOf(treasury), afterRoundOne);
    }

    // ---------------------------------------------------------------------
    // Fee must be invisible to users
    // ---------------------------------------------------------------------

    function test_PendingFeeSharesEqualSharesActuallyMinted() public {
        _setFee(TEN_PERCENT);
        vm.prank(alice);
        vault.deposit(1_000e18, alice);
        token.mint(address(vault), 100e18);

        uint256 pending = vault.pendingFeeShares();

        vm.prank(bob);
        vault.deposit(1e18, bob);

        assertEq(vault.balanceOf(treasury), pending);
    }

    /// Settling the fee must not change what anyone's shares are worth.
    function test_AccrualDoesNotChangeShareValue() public {
        _setFee(TEN_PERCENT);
        vm.prank(alice);
        uint256 shares = vault.deposit(1_000e18, alice);
        token.mint(address(vault), 100e18);

        uint256 before_ = vault.convertToAssets(shares);
        assertGt(vault.pendingFeeShares(), 0);

        _setFee(TEN_PERCENT); // forces settlement

        assertEq(vault.pendingFeeShares(), 0);
        assertEq(vault.convertToAssets(shares), before_);
    }

    /// previewDeposit must match what deposit() actually mints, even with a fee waiting to settle.
    function test_PreviewDepositMatchesActualWithPendingFee() public {
        _setFee(TEN_PERCENT);
        vm.prank(alice);
        vault.deposit(1_000e18, alice);
        token.mint(address(vault), 100e18);
        assertGt(vault.pendingFeeShares(), 0);

        uint256 expected = vault.previewDeposit(500e18);
        vm.prank(bob);
        uint256 actual = vault.deposit(500e18, bob);

        assertEq(actual, expected);
        // And Bob's shares are worth what he paid, not more: he gets no share of earlier yield.
        assertApproxEqAbs(_value(bob), 500e18, 1e12);
    }

    function test_PreviewMintMatchesActualWithPendingFee() public {
        _setFee(TEN_PERCENT);
        vm.prank(alice);
        vault.deposit(1_000e18, alice);
        token.mint(address(vault), 100e18);

        uint256 sharesWanted = vault.previewDeposit(500e18);
        uint256 expectedCost = vault.previewMint(sharesWanted);

        vm.prank(bob);
        uint256 actualCost = vault.mint(sharesWanted, bob);
        assertEq(actualCost, expectedCost);
    }

    // ---------------------------------------------------------------------
    // Changing the fee or recipient
    // ---------------------------------------------------------------------

    function test_FeeChangeSettlesAtOldRate() public {
        _setFee(TEN_PERCENT);
        vm.prank(alice);
        vault.deposit(1_000e18, alice);
        token.mint(address(vault), 100e18);

        // Switch the fee off: the 100 already earned is still charged at 10%.
        vm.prank(owner);
        vault.setFee(0, treasury);
        assertApproxEqAbs(_value(treasury), 10e18, 1e12);

        // Further yield is free of fee.
        uint256 treasuryShares = vault.balanceOf(treasury);
        token.mint(address(vault), 100e18);
        vm.prank(bob);
        vault.deposit(1e18, bob);
        assertEq(vault.balanceOf(treasury), treasuryShares);
    }

    function test_RecipientChangeSettlesToOldRecipient() public {
        _setFee(TEN_PERCENT);
        vm.prank(alice);
        vault.deposit(1_000e18, alice);
        token.mint(address(vault), 100e18);

        vm.prank(owner);
        vault.setFee(TEN_PERCENT, bob); // new recipient

        assertApproxEqAbs(_value(treasury), 10e18, 1e12);
        assertEq(vault.balanceOf(bob), 0, "new recipient gets nothing for past yield");
    }

    // ---------------------------------------------------------------------
    // Fee holders can exit, and everyone stays solvent
    // ---------------------------------------------------------------------

    function test_EveryoneCanExitAfterFees() public {
        _setFee(TEN_PERCENT);
        vm.prank(alice);
        uint256 aliceShares = vault.deposit(1_000e18, alice);
        vm.prank(bob);
        uint256 bobShares = vault.deposit(2_000e18, bob);
        token.mint(address(vault), 300e18);

        _setFee(TEN_PERCENT);
        uint256 treasuryShares = vault.balanceOf(treasury);

        vm.prank(treasury);
        uint256 feePaid = vault.redeem(treasuryShares, treasury, treasury);
        vm.prank(alice);
        vault.redeem(aliceShares, alice, alice);
        vm.prank(bob);
        vault.redeem(bobShares, bob, bob);

        assertGt(feePaid, 0);
        assertEq(vault.totalSupply(), 0);
        // Only virtual-share rounding dust may remain.
        assertLe(token.balanceOf(address(vault)), 1e3);
    }

    // ---------------------------------------------------------------------
    // Slippage variants for mint and withdraw
    // ---------------------------------------------------------------------

    function test_MintWithMaxAssets() public {
        uint256 shares = vault.previewDeposit(1_000e18);
        uint256 cost = vault.previewMint(shares);

        vm.startPrank(alice);
        vm.expectPartialRevert(Vault.ExcessiveAssets.selector);
        vault.mintWithMaxAssets(shares, alice, cost - 1);

        uint256 paid = vault.mintWithMaxAssets(shares, alice, cost);
        vm.stopPrank();

        assertEq(paid, cost);
        assertEq(vault.balanceOf(alice), shares);
    }

    function test_MintWithMaxAssetsRevertsWhenPriceMovesAgainstMinter() public {
        vm.prank(bob);
        vault.deposit(1_000e18, bob);

        uint256 shares = vault.previewDeposit(1_000e18);
        uint256 maxCost = vault.previewMint(shares);

        token.mint(address(vault), 1_000e18); // price moves before the transaction lands

        vm.prank(alice);
        vm.expectPartialRevert(Vault.ExcessiveAssets.selector);
        vault.mintWithMaxAssets(shares, alice, maxCost);
    }

    function test_WithdrawWithMaxShares() public {
        vm.startPrank(alice);
        vault.deposit(1_000e18, alice);
        uint256 needed = vault.previewWithdraw(400e18);

        vm.expectPartialRevert(Vault.ExcessiveShares.selector);
        vault.withdrawWithMaxShares(400e18, alice, alice, needed - 1);

        uint256 burned = vault.withdrawWithMaxShares(400e18, alice, alice, needed);
        vm.stopPrank();

        assertEq(burned, needed);
    }

    // ---------------------------------------------------------------------
    // Fuzz: the fee is exactly feeBps of the yield, never more
    // ---------------------------------------------------------------------

    function testFuzz_FeeIsExactlyFeeBpsOfYield(uint256 deposit_, uint256 yield_, uint256 bps)
        public
    {
        deposit_ = bound(deposit_, 1e18, 1e27);
        yield_ = bound(yield_, 0, 1e27);
        bps = bound(bps, 0, vault.MAX_FEE_BPS());

        // Default cap (1e24) is lower than the deposits fuzzed here. Read the constant first:
        // vm.prank only applies to the very next call.
        uint256 maxCap = vault.MAX_DEPOSIT_CAP();
        vm.prank(owner);
        vault.setDepositCap(maxCap);

        token.mint(alice, deposit_);
        vm.prank(alice);
        vault.deposit(deposit_, alice);

        _setFee(bps);
        token.mint(address(vault), yield_);
        _setFee(bps); // settle

        uint256 expectedFee = (yield_ * bps) / 10_000;
        uint256 treasuryValue = _value(treasury);

        // Fee shares round down, so the recipient can be short by at most one share's worth of
        // assets (plus a few wei of rounding). Rounding down is the safe direction: no overcharge.
        uint256 oneShareInAssets = vault.totalAssets() / (vault.totalSupply() + 1e6);

        assertLe(treasuryValue, expectedFee, "overcharged");
        assertApproxEqAbs(treasuryValue, expectedFee, oneShareInAssets + 10, "undercharged");

        // Alice keeps everything else, less the sliver the virtual shares absorb.
        assertApproxEqAbs(_value(alice), deposit_ + yield_ - expectedFee, 1e10);
        assertLe(_value(alice) + treasuryValue, vault.totalAssets());
    }

    // ---------------------------------------------------------------------
    // Rounding granularity (found by the invariant suite)
    // ---------------------------------------------------------------------

    /// Fee shares are whole numbers rounded down. When a tiny donation pushes the fee over a
    /// rounding boundary, one whole fee share is minted at once, which can lower the effective
    /// share price by a sliver. The drop is capped at one fee share's worth, and the recipient is
    /// still never paid more than the exact fee (see the fuzz test above).
    function test_FeeRoundingDipsEffectivePriceByAtMostOneShare() public {
        // Exact values from an invariant counterexample: a tiny deposit, a 15.01% fee, a large
        // donation, then a 1 wei donation that pushes the fee over a whole-share rounding boundary.
        vm.prank(alice);
        vault.deposit(666_174_414_400_176_904, alice);
        _setFee(1_501);
        token.mint(address(vault), 873359794941092078066548);

        uint256 a0 = vault.totalAssets();
        uint256 s0 = vault.totalSupply() + vault.pendingFeeShares();

        token.mint(address(vault), 1);

        uint256 a1 = vault.totalAssets();
        uint256 s1 = vault.totalSupply() + vault.pendingFeeShares();
        uint256 offset = 1e6;

        // Strictly lower in this case: the effect is real, not hypothetical...
        assertLt((a1 + 1) * (s0 + offset), (a0 + 1) * (s1 + offset));
        // ...but never by more than one fee share.
        assertGe((a1 + 1) * (s0 + offset), (a0 + 1) * (s1 + offset - 1));
    }
}
