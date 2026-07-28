defmodule Grimmorts.Simulation.RNG do
  @moduledoc """
  Small, explicit pseudo-random number generator for deterministic zone replay.

  The simulation never reads process-global randomness. A zone owns one integer
  seed in its immutable state and threads the returned seed through every roll.
  """

  import Bitwise

  @mask 0xFFFFFFFF
  @fallback_seed 0x6D2B79F5

  @spec next(non_neg_integer()) :: {non_neg_integer(), non_neg_integer()}
  def next(seed) when is_integer(seed) and seed >= 0 do
    seed = if band(seed, @mask) == 0, do: @fallback_seed, else: band(seed, @mask)
    value = bxor(seed, bsl(seed, 13)) |> band(@mask)
    value = bxor(value, bsr(value, 17)) |> band(@mask)
    value = bxor(value, bsl(value, 5)) |> band(@mask)
    {value, value}
  end

  @spec uniform(non_neg_integer(), pos_integer()) ::
          {non_neg_integer(), non_neg_integer()}
  def uniform(seed, upper_bound) when is_integer(upper_bound) and upper_bound > 0 do
    {value, next_seed} = next(seed)
    {rem(value, upper_bound), next_seed}
  end
end
