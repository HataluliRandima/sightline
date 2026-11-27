defmodule Fixture.Case do
  @moduledoc false
  # Tests against the fixture app. The sandbox runs in shared mode so the
  # LiveView process, its Task children and Ecto's preloader tasks can all
  # query, so these tests cannot be async.
  use ExUnit.CaseTemplate

  alias Ecto.Adapters.SQL.Sandbox

  using do
    quote do
      import Phoenix.ConnTest
      import Phoenix.LiveViewTest
      @endpoint Fixture.Endpoint
    end
  end

  setup tags do
    if tags[:async], do: raise("Fixture.Case tests must not be async")

    owners =
      for repo <- [Fixture.Repo, Fixture.RepoNoStack],
          do:
            Sandbox.start_owner!(repo,
              shared: true,
              # the sandbox reclaims a connection after 120 s by default
              ownership_timeout: Map.get(tags, :ownership_timeout, 120_000)
            )

    on_exit(fn -> Enum.each(owners, &Sandbox.stop_owner/1) end)
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end
end
