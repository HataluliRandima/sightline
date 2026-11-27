defmodule SightlineTest do
  use ExUnit.Case, async: true

  test "the application starts" do
    assert {:ok, _} = Application.ensure_all_started(:sightline)
  end
end
