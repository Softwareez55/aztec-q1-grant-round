// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Aztec Labs.
pragma solidity >=0.8.27;

// Minimal Uniswap v4 interfaces for the canonical AZTEC/ETH pool.

struct PoolKey {
  address currency0;
  address currency1;
  uint24 fee;
  int24 tickSpacing;
  address hooks;
}

struct SwapParams {
  bool zeroForOne;
  int256 amountSpecified;
  uint160 sqrtPriceLimitX96;
}

interface IPoolManager {
  function unlock(bytes calldata data) external returns (bytes memory);
  function swap(PoolKey calldata key, SwapParams calldata params, bytes calldata hookData)
    external
    returns (int256 delta);
  function take(address currency, address to, uint256 amount) external;
  function sync(address currency) external;
  function settle() external returns (uint256);
}
