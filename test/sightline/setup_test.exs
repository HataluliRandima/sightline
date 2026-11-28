defmodule Sightline.SetupTest do
  # FR1 and FR2: what Sightline does on start, by environment. These run the
  # decision for each environment in this VM; test/sightline/quickstart_test.exs
  # boots a real app in dev and in prod.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Sightline.Setup

  setup do
    Sightline.TestHelpers.await_sightline()
    Sightline.detach()
    on_exit(fn -> Sightline.detach() end)
  end

  defp config(opts \\ []), do: Sightline.Config.build(opts)

  describe "FR2: do nothing outside dev" do
    test "dev attaches; test and every other environment do not" do
      assert Setup.decide(:dev, config()) == :attach
      assert Setup.decide(:test, config()) == :idle
      assert Setup.decide(:prod, config()) == :refuse
      assert Setup.decide(:staging, config()) == :refuse
    end

    test "the environment is the app's Mix environment, read at run time" do
      assert Setup.env() == :test
    end

    test "in test, starting attaches nothing (the assertions attach their own)" do
      assert capture_log(fn -> assert Setup.run(:test) == :ok end) == ""
      refute Sightline.attached?()
    end

    test "in prod, starting attaches nothing and logs one warning" do
      before = :telemetry.list_handlers([])

      log = capture_log(fn -> assert Setup.run(:prod) == :ok end)

      assert :telemetry.list_handlers([]) == before
      assert [line] = log |> String.split("\n") |> Enum.filter(&(&1 =~ "Sightline"))
      assert line =~ "[warning]"
      assert line =~ "does nothing in :prod"
    end

    test "attach/1 is refused outside dev and test" do
      assert Setup.attach_allowed?(:dev)
      assert Setup.attach_allowed?(:test)
      refute Setup.attach_allowed?(:prod)
    end
  end

  describe "FR1: in dev, adding the dependency is enough" do
    test "starting in dev attaches the capture, with repos found as they start" do
      assert Setup.run(:dev) == :ok
      assert Sightline.attached?()
    end

    test "enabled: false keeps it off in dev" do
      Application.put_env(:sightline, :enabled, false)

      try do
        assert Setup.run(:dev) == :ok
        refute Sightline.attached?()
      after
        Application.delete_env(:sightline, :enabled)
      end
    end

    test "a broken configuration is logged, never raised: the app still starts (FR3)" do
      Application.put_env(:sightline, :ignore, :not_a_list)

      try do
        log = capture_log(fn -> assert Setup.run(:dev) == :ok end)
        assert log =~ "Sightline could not start its capture"
        refute Sightline.attached?()
      after
        Application.delete_env(:sightline, :ignore)
      end
    end
  end
end
