defmodule Grimmorts.NativeLoginRateLimiterTest do
  use ExUnit.Case, async: true

  alias Grimmorts.NativeLoginRateLimiter

  test "normalizes email addresses and limits their opaque fingerprint" do
    limiter =
      start_limiter(
        window_ms: 5_000,
        ip_limit: 10,
        email_limit: 2
      )

    assert :ok =
             NativeLoginRateLimiter.check_at(
               limiter,
               {127, 0, 0, 1},
               " Player@Example.COM ",
               1_000
             )

    assert :ok =
             NativeLoginRateLimiter.check_at(
               limiter,
               {127, 0, 0, 2},
               "player@example.com",
               1_500
             )

    assert {:error, {:rate_limited, 4}} =
             NativeLoginRateLimiter.check_at(
               limiter,
               {127, 0, 0, 3},
               "PLAYER@example.com",
               2_000
             )
  end

  test "limits one remote IP even when every email is different" do
    limiter =
      start_limiter(
        window_ms: 5_000,
        ip_limit: 2,
        email_limit: 10
      )

    remote_ip = {192, 0, 2, 10}

    assert :ok =
             NativeLoginRateLimiter.check_at(
               limiter,
               remote_ip,
               "first@example.com",
               1_000
             )

    assert :ok =
             NativeLoginRateLimiter.check_at(
               limiter,
               remote_ip,
               "second@example.com",
               1_500
             )

    assert {:error, {:rate_limited, 4}} =
             NativeLoginRateLimiter.check_at(
               limiter,
               remote_ip,
               "third@example.com",
               2_000
             )
  end

  test "permits attempts again when the fixed window expires" do
    limiter =
      start_limiter(
        window_ms: 5_000,
        ip_limit: 1,
        email_limit: 1
      )

    remote_ip = {198, 51, 100, 20}
    email = "returning@example.com"

    assert :ok =
             NativeLoginRateLimiter.check_at(
               limiter,
               remote_ip,
               email,
               1_000
             )

    assert {:error, {:rate_limited, 4}} =
             NativeLoginRateLimiter.check_at(
               limiter,
               remote_ip,
               email,
               2_000
             )

    assert :ok =
             NativeLoginRateLimiter.check_at(
               limiter,
               remote_ip,
               email,
               6_000
             )
  end

  defp start_limiter(options) do
    start_supervised!(
      {NativeLoginRateLimiter,
       Keyword.merge(
         [
           name: nil,
           cleanup_interval_ms: 60_000
         ],
         options
       )}
    )
  end
end
