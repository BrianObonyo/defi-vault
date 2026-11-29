// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {Vault} from "../src/Vault.sol";
import {MockToken} from "../src/MockToken.sol";

/// @title VaultFuzzTest
/// @author Brian Obonyo (https://github.com/BrianObonyo)
/// @notice Property tests with random inputs. Foundry runs each test many times with different
///         values: a deposit/redeem round trip never pays out more than was put in, a late
///         depositor can't extract earlier yield, and the max* functions never revert.
contract VaultFuzzTest is Test {
    MockToken internal token;
    Vault internal vault;

    address internal owner = makeAddr("owner");
    address internal alice = makeAddr("alice");

    function setUp() public {
        token = new MockToken("Mock Token", "MOCK");
        vault = new Vault(token, "Vault Share", "vMOCK", owner, type(uint128).max);

        vm.prank(alice);
        token.approve(address(vault), type(uint256).max);
    }

    /// A single depositor who deposits and immediately redeems everything can never end up with
    /// more than they put in, and loses at most 1 wei to rounding.
    function testFuzz_DepositRedeemRoundTrip(uint128 amount) public {
        amount = uint128(bound(amount, 1, type(uint96).max));
        token.mint(alice, amount);

        vm.startPrank(alice);
        uint256 shares = vault.deposit(amount, alice);
        uint256 out = vault.redeem(shares, alice, alice);
        vm.stopPrank();

        assertLe(out, amount, "payout exceeds deposit");
        assertGe(out + 1, amount, "lost more than 1 wei to rounding");
    }

    /// With an existing depositor and yield already in the pool, a new depositor never withdraws
    /// more than they deposited.
    function testFuzz_NewDepositorCannotExtractYield(uint96 first, uint96 yield_, uint96 second)
        public
    {
        first = uint96(bound(first, 1e6, type(uint88).max));
        second = uint96(bound(second, 1, type(uint88).max));
        yield_ = uint96(bound(yield_, 0, type(uint88).max));

        address bob = makeAddr("bob");
        token.mint(bob, first);
        vm.startPrank(bob);
        token.approve(address(vault), type(uint256).max);
        vault.deposit(first, bob);
        vm.stopPrank();

        token.mint(address(vault), yield_);

        // A deposit that would mint zero shares reverts by design (see ZeroShares). Skip those.
        vm.assume(vault.previewDeposit(second) > 0);

        token.mint(alice, second);
        vm.startPrank(alice);
        uint256 shares = vault.deposit(second, alice);
        uint256 out = vault.redeem(shares, alice, alice);
        vm.stopPrank();

        assertLe(out, second, "late depositor extracted value");
    }

    /// ERC-4626: maxDeposit and maxMint must never revert, whatever the cap and pool state.
    function testFuzz_MaxFunctionsNeverRevert(uint256 cap, uint96 deposit_, uint96 donation)
        public
    {
        uint256 maxCap = vault.MAX_DEPOSIT_CAP();
        cap = bound(cap, 0, maxCap);
        vm.prank(owner);
        vault.setDepositCap(cap);

        deposit_ = uint96(bound(deposit_, 0, cap < type(uint96).max ? cap : type(uint96).max));
        if (deposit_ > 0) {
            token.mint(alice, deposit_);
            vm.prank(alice);
            vault.deposit(deposit_, alice);
        }
        token.mint(address(vault), donation);

        vault.maxDeposit(alice);
        vault.maxMint(alice);
        vault.maxWithdraw(alice);
        vault.maxRedeem(alice);
    }
}
