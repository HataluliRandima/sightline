defmodule Sightline.QueryCaptureTest do
  # FR5: each query records SQL, repo, source table, row count and queue,
  # query and decode times. The suite runs on SQLite locally and on Postgres
  # and MySQL in CI (SIGHTLINE_DB), so these tests cover all three adapters.
  use Sightline.CaptureCase

  alias Fixture.{Post, Repo}

  # A raw handler beside Sightline's: what Ecto reported is the reference.
  defp with_raw_events(fun) do
    test_pid = self()
    id = {__MODULE__, make_ref()}

    :telemetry.attach(
      id,
      [:fixture, :repo, :query],
      fn _event, measurements, meta, _ -> send(test_pid, {:raw, measurements, meta}) end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(id)
    end

    receive do
      {:raw, measurements, meta} -> {measurements, meta}
    after
      1_000 -> flunk("no raw query event")
    end
  end

  defp to_us(nil), do: nil
  defp to_us(native), do: System.convert_time_unit(native, :native, :microsecond)

  describe "FR5: query fields (adapter: #{Fixture.DB.kind()})" do
    test "SQL, repo, source, row count, and queue, query and decode times", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/posts")
      [first | _] = Repo.all(Post)
      Sightline.reset()

      {measurements, meta} =
        with_raw_events(fn -> render_click(view, "save", %{"id" => first.id}) end)

      [query] = unit!(kind: :handle_event, event: "save", queries: 1).queries

      assert query.sql == meta.query
      assert query.sql_truncated? == false
      assert query.repo == Repo
      assert query.source == "posts"
      assert query.num_rows == 1
      assert query.result == :ok

      assert query.queue_us == to_us(measurements[:queue_time])
      assert query.query_us == to_us(measurements[:query_time])
      assert query.decode_us == to_us(measurements[:decode_time])
      assert query.total_us == to_us(measurements[:total_time])
      # the adapter reports at least the execution time
      assert is_integer(query.query_us)
    end

    test "row counts follow the result", %{conn: conn} do
      conn = get(conn, "/plain/posts")
      assert conn.status == 200

      unit = unit!(kind: :request, path: "/plain/posts", queries: 11)
      [all | lookups] = unit.queries
      assert all.num_rows == Fixture.Seeds.posts()
      assert Enum.all?(lookups, &(&1.num_rows == 1 and &1.source == "authors"))
    end

    test "a failed query is recorded with result :error" do
      Repo.query("SELECT * FROM table_that_does_not_exist")

      unit = unit!(kind: :background, queries: 1)
      assert [%{result: :error, num_rows: nil, sql: sql}] = unit.queries
      assert sql =~ "table_that_does_not_exist"
    end

    test "SQL longer than max_sql_bytes is truncated and flagged" do
      :ok =
        Sightline.attach(
          repos: [Repo, Fixture.RepoNoStack],
          otp_apps: [:sightline],
          max_sql_bytes: 16
        )

      Repo.all(Post)

      [query] = unit!(kind: :background, queries: 1).queries
      assert byte_size(query.sql) == 16
      assert query.sql_truncated? == true
    end
  end

  describe "repo discovery (DESIGN.md section 2)" do
    test "a repo started after attach/1 is watched, and its application is the app's own" do
      # no repos and no otp_apps: everything comes from [:ecto, :repo, :init]
      :ok = Sightline.attach([])
      assert Sightline.Collector.units() == []

      pid = start_supervised!({Repo, name: nil, pool_size: 1})

      previous = Repo.put_dynamic_repo(pid)

      try do
        Fixture.Helpers.outer()
      after
        Repo.put_dynamic_repo(previous)
      end

      [query] = unit!(kind: :background, queries: 1).queries
      assert query.repo == Repo
      # :sightline (the repo's application) was added to the app's modules
      assert query.call_site.module == Fixture.Helpers
    end
  end

  describe "NFR5: parameters are not stored" do
    test "only a hash is kept: equal for the same parameters, different otherwise",
         %{conn: conn} do
      {:ok, view, _html} = live(conn, "/posts")
      Sightline.reset()

      render_click(view, "dup", %{})
      [a, b] = unit!(kind: :handle_event, event: "dup", queries: 2).queries
      assert a.params_hash == b.params_hash

      render_click(view, "load_authors", %{})
      lookups = unit!(kind: :handle_event, event: "load_authors", queries: 10).queries
      assert lookups |> Enum.map(& &1.params_hash) |> Enum.uniq() |> length() > 1

      refute Map.has_key?(a, :params)
    end
  end
end
