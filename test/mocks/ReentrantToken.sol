// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @title ReentrantToken
/// @author Brian Obonyo (https://github.com/BrianObonyo)
/// @notice A hostile ERC-20 used to test the vault's reentrancy guard.
/// @dev TEST ONLY. Once armed, it makes one arbitrary low-level call to a target in the middle of
///      its first transfer between two real accounts, like an ERC-777 style transfer hook. The
///      result of that call is recorded so a test can check it failed for the right reason.
contract ReentrantToken is ERC20 {
    address public hookTarget;
    bytes public hookData;
    bool public armed;

    bool public hookFired;
    bool public hookSucceeded;
    bytes public hookReturnData;

    constructor() ERC20("Reentrant", "RE") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function arm(address target, bytes calldata data) external {
        hookTarget = target;
        hookData = data;
        armed = true;
    }

    function _update(address from, address to, uint256 value) internal override {
        super._update(from, to, value);
        if (armed && from != address(0) && to != address(0)) {
            armed = false;
            hookFired = true;
            (hookSucceeded, hookReturnData) = hookTarget.call(hookData);
        }
    }
}
