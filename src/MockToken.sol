// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @title MockToken
/// @author Brian Obonyo (https://github.com/BrianObonyo)
/// @notice A plain ERC-20 with an open `mint`, used as the vault's underlying token in tests and
///         on testnets.
/// @dev TEST ONLY. Anyone can mint any amount to any address, so the token has no value by design.
///      Never deploy it to a network where the token would hold real value.
contract MockToken is ERC20 {
    constructor(string memory name_, string memory symbol_) ERC20(name_, symbol_) {}

    /// @notice Create `amount` new tokens for `to`. Open to everyone (test only).
    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}
