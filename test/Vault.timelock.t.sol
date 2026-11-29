// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Vault} from "../src/Vault.sol";
import {MockToken} from "../src/MockToken.sol";
import {ReentrantToken} from "./mocks/ReentrantToken.sol";

/// @title VaultFeeTimelockTest
/// @author Brian Obonyo (https://github.com/BrianObonyo)
/// @notice Tests for how the fee is administered: propose, wait, execute (or cancel), the instant
///         decrease, and the public settleFee(). The maths of the fee itself is in Vault.fees.t.sol.
/// @dev Time is controlled with vm.warp. The delay is read from the contract rather than
///      hard-coded, except in test_DelayIsTwoDays which pins the documented value.
contract VaultFeeTimelockTest is Test {
    MockToken internal token;
    Vault internal vault;

    address internal owner = makeAddr("owner");
    address internal treasury = makeAddr("treasury");
    address internal newRecipient = makeAddr("newRecipient");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    uint256 internal constant CAP = 1_000_000e18;
    uint256 internal constant TEN_PERCENT = 1_000;
    uint256 internal constant TWENTY_PERCENT = 2_000;

    uint256 internal delay;

    function setUp() public {
        token = new MockToken("Mock Token", "MOCK");
        vault = new Vault(token, "Vault Share", "vMOCK", owner, CAP);
        delay = vault.FEE_CHANGE_DELAY();

        token.mint(alice, 100_000e18);
        token.mint(bob, 100_000e18);
        vm.prank(alice);
        token.approve(address(vault), type(uint256).max);
        vm.prank(bob);
        token.approve(address(vault), type(uint256).max);
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    function _propose(uint256 bps, address recipient) internal {
        vm.prank(owner);
        vault.proposeFee(bps, recipient);
    }

    /// Propose, wait out the delay, execute.
    function _enable(uint256 bps) internal {
        _propose(bps, treasury);
        vm.warp(block.timestamp + delay);
        vm.prank(owner);
        vault.executeFee();
    }

    function _value(address who) internal view returns (uint256) {
        return vault.convertToAssets(vault.balanceOf(who));
    }

    // ---------------------------------------------------------------------
    // Proposing
    // ---------------------------------------------------------------------

    function test_DelayIsTwoDays() public view {
        assertEq(delay, 2 days);
    }

    function test_OnlyOwnerCanPropose() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vault.proposeFee(TEN_PERCENT, treasury);
    }

    function test_ProposeAboveMaxReverts() public {
        uint256 maxFee = vault.MAX_FEE_BPS();
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(Vault.FeeTooHigh.selector, maxFee + 1, maxFee));
        vault.proposeFee(maxFee + 1, treasury);
    }

    function test_ProposeNonZeroFeeNeedsRecipient() public {
        vm.prank(owner);
        vm.expectRevert(Vault.ZeroFeeRecipient.selector);
        vault.proposeFee(TEN_PERCENT, address(0));
    }

    function test_ProposingZeroFeeNeedsNoRecipient() public {
        vm.prank(owner);
        vault.proposeFee(0, address(0));

        (uint256 f,, uint256 at) = vault.pendingFee();
        assertEq(f, 0);
        assertGt(at, 0);
    }

    function test_ProposeStoresProposalAndEmits() public {
        uint256 expectedAt = block.timestamp + delay;

        vm.expectEmit(address(vault));
        emit Vault.FeeProposed(TEN_PERCENT, treasury, expectedAt);
        _propose(TEN_PERCENT, treasury);

        (uint256 f, address r, uint256 at) = vault.pendingFee();
        assertEq(f, TEN_PERCENT);
        assertEq(r, treasury);
        assertEq(at, expectedAt);
    }

    /// A proposal is only an announcement. Nothing about the live fee changes.
    function test_ProposeDoesNotChangeActiveFee() public {
        vm.prank(alice);
        vault.deposit(1_000e18, alice);
        token.mint(address(vault), 100e18);

        _propose(TWENTY_PERCENT, treasury);

        assertEq(vault.feeBps(), 0);
        assertEq(vault.feeRecipient(), address(0));
        assertEq(vault.pendingFeeShares(), 0);
    }

    // ---------------------------------------------------------------------
    // Executing
    // ---------------------------------------------------------------------

    function test_CannotExecuteBeforeDelay() public {
        uint256 executableAt = block.timestamp + delay;
        _propose(TEN_PERCENT, treasury);

        vm.warp(executableAt - 1);
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(Vault.FeeChangeNotReady.selector, executableAt));
        vault.executeFee();

        assertEq(vault.feeBps(), 0, "fee must not have changed");
    }

    function test_CanExecuteExactlyAtDelay() public {
        uint256 executableAt = block.timestamp + delay;
        _propose(TEN_PERCENT, treasury);

        vm.warp(executableAt);
        vm.prank(owner);
        vault.executeFee();

        assertEq(vault.feeBps(), TEN_PERCENT);
    }

    function test_ExecuteWithoutProposalReverts() public {
        vm.prank(owner);
        vm.expectRevert(Vault.NoPendingFee.selector);
        vault.executeFee();
    }

    function test_OnlyOwnerCanExecute() public {
        _propose(TEN_PERCENT, treasury);
        vm.warp(block.timestamp + delay);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vault.executeFee();
    }

    function test_ExecuteAppliesFeeAndClearsProposal() public {
        _propose(TEN_PERCENT, treasury);
        vm.warp(block.timestamp + delay);

        vm.expectEmit(address(vault));
        emit Vault.FeeUpdated(0, TEN_PERCENT, address(0), treasury);
        vm.prank(owner);
        vault.executeFee();

        assertEq(vault.feeBps(), TEN_PERCENT);
        assertEq(vault.feeRecipient(), treasury);

        (,, uint256 at) = vault.pendingFee();
        assertEq(at, 0, "proposal must be cleared");

        // A proposal can only ever be executed once.
        vm.prank(owner);
        vm.expectRevert(Vault.NoPendingFee.selector);
        vault.executeFee();
    }

    /// Yield earned while the change was waiting is charged at the OLD rate, not the new one.
    function test_ExecuteSettlesEarlierYieldAtTheOldRate() public {
        _enable(TEN_PERCENT);
        vm.prank(alice);
        vault.deposit(1_000e18, alice);
        token.mint(address(vault), 100e18); // yield before the proposal

        _propose(TWENTY_PERCENT, treasury);
        token.mint(address(vault), 100e18); // yield during the waiting period

        vm.warp(block.timestamp + delay);
        vm.prank(owner);
        vault.executeFee();

        // All 200 earned so far is charged at the old 10%, so ~20 tokens, not 40.
        assertEq(vault.feeBps(), TWENTY_PERCENT);
        assertApproxEqAbs(_value(treasury), 20e18, 1e12);
    }

    // ---------------------------------------------------------------------
    // Cancelling and replacing
    // ---------------------------------------------------------------------

    function test_CancelClearsProposal() public {
        _propose(TEN_PERCENT, treasury);

        vm.expectEmit(address(vault));
        emit Vault.FeeProposalCancelled();
        vm.prank(owner);
        vault.cancelFee();

        (,, uint256 at) = vault.pendingFee();
        assertEq(at, 0);

        // A cancelled proposal can't be executed later.
        vm.warp(block.timestamp + delay);
        vm.prank(owner);
        vm.expectRevert(Vault.NoPendingFee.selector);
        vault.executeFee();
    }

    function test_OnlyOwnerCanCancel() public {
        _propose(TEN_PERCENT, treasury);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vault.cancelFee();
    }

    function test_CancelWithoutProposalReverts() public {
        vm.prank(owner);
        vm.expectRevert(Vault.NoPendingFee.selector);
        vault.cancelFee();
    }

    /// Proposing again replaces the old proposal and restarts the clock, so the owner can't
    /// sneak a different change in under a delay that was announced for another one.
    function test_ReProposingReplacesAndRestartsTheTimer() public {
        uint256 t0 = block.timestamp;
        _propose(500, treasury);

        vm.warp(t0 + 1 days);
        _propose(TWENTY_PERCENT, newRecipient);

        // Two days after the FIRST proposal is not enough any more.
        vm.warp(t0 + delay);
        vm.prank(owner);
        vm.expectRevert(
            abi.encodeWithSelector(Vault.FeeChangeNotReady.selector, t0 + 1 days + delay)
        );
        vault.executeFee();

        // Two days after the SECOND one is, and it applies the second proposal.
        vm.warp(t0 + 1 days + delay);
        vm.prank(owner);
        vault.executeFee();

        assertEq(vault.feeBps(), TWENTY_PERCENT);
        assertEq(vault.feeRecipient(), newRecipient);
    }

    // ---------------------------------------------------------------------
    // Instant decrease
    // ---------------------------------------------------------------------

    function test_DecreaseFeeIsImmediate() public {
        _enable(TWENTY_PERCENT);

        vm.expectEmit(address(vault));
        emit Vault.FeeUpdated(TWENTY_PERCENT, TEN_PERCENT, treasury, treasury);
        vm.prank(owner);
        vault.decreaseFee(TEN_PERCENT); // no warp: no waiting

        assertEq(vault.feeBps(), TEN_PERCENT);
        assertEq(vault.feeRecipient(), treasury, "recipient must not change");
    }

    function test_DecreaseFeeToZeroStopsTheFee() public {
        _enable(TEN_PERCENT);
        vm.prank(alice);
        vault.deposit(1_000e18, alice);

        vm.prank(owner);
        vault.decreaseFee(0);
        assertEq(vault.feeBps(), 0);

        token.mint(address(vault), 100e18);
        assertEq(vault.pendingFeeShares(), 0);
    }

    function test_DecreaseFeeMustBeStrictlyLower() public {
        _enable(TEN_PERCENT);

        vm.prank(owner);
        vm.expectRevert(
            abi.encodeWithSelector(Vault.FeeNotDecreased.selector, TEN_PERCENT, TEN_PERCENT)
        );
        vault.decreaseFee(TEN_PERCENT);

        // And it can never be used to skip the delay when raising the fee.
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(Vault.FeeNotDecreased.selector, 1_500, TEN_PERCENT));
        vault.decreaseFee(1_500);
    }

    function test_DecreaseFeeFromZeroReverts() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(Vault.FeeNotDecreased.selector, 0, 0));
        vault.decreaseFee(0);
    }

    function test_OnlyOwnerCanDecrease() public {
        _enable(TEN_PERCENT);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vault.decreaseFee(0);
    }

    function test_DecreaseFeeSettlesEarlierYieldAtTheOldRate() public {
        _enable(TEN_PERCENT);
        vm.prank(alice);
        vault.deposit(1_000e18, alice);
        token.mint(address(vault), 100e18);

        vm.prank(owner);
        vault.decreaseFee(0);

        assertApproxEqAbs(_value(treasury), 10e18, 1e12);
    }

    /// An instant decrease does not cancel a proposal that is already waiting. The proposal is
    /// public and executes as announced. (Cancel it explicitly if that isn't wanted.)
    function test_PendingProposalSurvivesADecrease() public {
        _enable(TEN_PERCENT);
        _propose(TWENTY_PERCENT, treasury);

        vm.prank(owner);
        vault.decreaseFee(500);
        (uint256 f,,) = vault.pendingFee();
        assertEq(f, TWENTY_PERCENT);

        vm.warp(block.timestamp + delay);
        vm.prank(owner);
        vault.executeFee();
        assertEq(vault.feeBps(), TWENTY_PERCENT);
    }

    // ---------------------------------------------------------------------
    // settleFee
    // ---------------------------------------------------------------------

    function test_AnyoneCanSettleTheFee() public {
        _enable(TEN_PERCENT);
        vm.prank(alice);
        vault.deposit(1_000e18, alice);
        token.mint(address(vault), 100e18);

        uint256 aliceBefore = _value(alice);
        assertGt(vault.pendingFeeShares(), 0);

        vm.prank(bob); // a stranger, not the owner
        vault.settleFee();

        assertEq(vault.pendingFeeShares(), 0);
        assertApproxEqAbs(_value(treasury), 10e18, 1e12);
        assertEq(_value(alice), aliceBefore, "settling must not change anyone's share value");
    }

    function test_SettleFeeWithNoFeeIsHarmless() public {
        vm.prank(alice);
        vault.deposit(1_000e18, alice);
        token.mint(address(vault), 100e18);

        vault.settleFee();

        assertEq(vault.totalSupply(), vault.balanceOf(alice));
        assertEq(vault.lastTotalAssets(), vault.totalAssets());
    }

    /// If settleFee() could run in the middle of a deposit (tokens already in, shares not yet
    /// minted), it would see the deposited principal as yield and mint fee shares on it. A
    /// hostile token tries exactly that. The reentrancy guard has to stop it.
    function test_SettleFeeCannotRunInsideADeposit() public {
        ReentrantToken rt = new ReentrantToken();
        Vault rv = new Vault(rt, "Vault Share", "vRE", owner, CAP);
        rt.mint(alice, 100_000e18);
        vm.prank(alice);
        rt.approve(address(rv), type(uint256).max);

        // Turn on a 10% fee for this vault.
        vm.startPrank(owner);
        rv.proposeFee(TEN_PERCENT, treasury);
        vm.warp(block.timestamp + delay);
        rv.executeFee();
        vm.stopPrank();

        // During the vault's transferFrom, the token calls rv.settleFee().
        rt.arm(address(rv), abi.encodeCall(rv.settleFee, ()));

        vm.prank(alice);
        rv.deposit(1_000e18, alice);

        assertTrue(rt.hookFired(), "hook never ran, test proves nothing");
        assertFalse(rt.hookSucceeded(), "settleFee must not run mid-deposit");
        assertEq(
            bytes4(rt.hookReturnData()),
            ReentrancyGuard.ReentrancyGuardReentrantCall.selector,
            "must fail because of the reentrancy guard"
        );
        assertEq(rv.balanceOf(treasury), 0, "a deposit is principal and must never be charged");
    }
}
