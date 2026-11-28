defmodule Sightline.CaptureCase do
  @moduledoc false
  # Fixture-app tests with Sightline attached to both fixture repos. The
  # fixture modules live in the :sightline application, so that is the app
  # whose modules count as call sites (FR8).
  use ExUnit.CaseTemplate

  using do
    quote do
      use Fixture.Case
      import Sightline.CaptureCase
      import Sightline.TestHelpers
      alias Fixture.Expectations
    end
  end

  setup tags do
    Sightline.TestHelpers.await_sightline()
    :ok = Sightline.attach(repos: [Fixture.Repo, Fixture.RepoNoStack], otp_apps: [:sightline])
    Sightline.reset()
    failures_before = Sightline.stats().handler_failures

    on_exit(fn ->
      # handlers swallow their own errors (FR3); a test must not pass on top
      # of a failing handler, unless it causes the failures on purpose
      failures = Sightline.stats().handler_failures - failures_before
      Sightline.detach()
      Sightline.reset()

      if failures > 0 and not Map.get(tags, :handler_failures_expected, false),
        do: raise("#{failures} Sightline handler failure(s) during the test")
    end)

    :ok
  end

  @doc """
  Waits until a unit matching `fields` exists (and, with `:queries`, holds that
  many queries), then returns it. Capture messages come from other processes,
  so they can arrive just after the action under test returns.
  """
  def unit!(fields, opts \\ []) do
    {queries, fields} = Keyword.pop(fields, :queries)
    timeout = Keyword.get(opts, :timeout, 1_000)

    Sightline.TestHelpers.eventually(
      fn ->
        Enum.find(Sightline.units(), fn unit ->
          Enum.all?(fields, fn {k, v} -> Map.get(unit, k) == v end) and
            (queries == nil or unit.query_count == queries)
        end)
      end,
      timeout
    )
  end

  def units_where(fields) do
    Enum.filter(Sightline.units(), fn unit ->
      Enum.all?(fields, fn {k, v} -> Map.get(unit, k) == v end)
    end)
  end

  @doc "The line of a captured query's call site, or nil."
  def line(%Sightline.Query{call_site: %{line: line}}), do: line
  def line(_query), do: nil
end
