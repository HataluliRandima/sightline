defmodule Fixture.Case do
  @moduledoc false
  # Tests against the fixture app. By default the sandbox runs in shared
  # mode, so any process can query and the test cannot be async. With
  # `async: true` each test owns its connection, and only processes that
  # have it in `$callers` (LiveViews from live/2, their Tasks) can query, as
  # in an app's own async LiveView tests (FR23).
  use ExUnit.CaseTemplate

  alias Ecto.Adapters.SQL.Sandbox

  using do
    quote do
      import Phoenix.ConnTest
      # live/2 retried after a clock step (Fixture.Live)
      import Phoenix.LiveViewTest, except: [live: 2]
      import Fixture.Live
      @endpoint Fixture.Endpoint
    end
  end

  setup tags do
    Sightline.TestHelpers.await_sightline()

    owners =
      for repo <- [Fixture.Repo, Fixture.RepoNoStack],
          do:
            Sandbox.start_owner!(repo,
              shared: not tags[:async],
              # the sandbox reclaims a connection after 120 s by default
              ownership_timeout: Map.get(tags, :ownership_timeout, 120_000)
            )

    on_exit(fn -> Enum.each(owners, &Sandbox.stop_owner/1) end)
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end
end
