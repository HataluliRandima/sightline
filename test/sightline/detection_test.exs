defmodule Sightline.DetectionTest do
  # FR11-FR13 against the fixture app: every planted N+1 (P*) is found with
  # its count, call site and hint, and no true negative (N*, X1) is flagged
  # (0.1 exit criterion). The verdicts come from Fixture.Expectations.
  use Sightline.CaptureCase

  alias Fixture.{Post, PostsLive, Repo}
  alias Sightline.{Finding, Hint}

  defp posts_view(conn) do
    {:ok, view, _html} = live(conn, "/posts")
    view
  end

  # Runs a scenario and returns the fields of the unit its queries land in,
  # with the unit's total query count.
  defp drive("P1", conn) do
    _ = posts_view(conn)
    [kind: :mount, connected?: true, queries: 1 + Fixture.Seeds.posts()]
  end

  defp drive("N1", conn) do
    {:ok, _view, _html} = live(conn, "/preloaded")
    [kind: :mount, connected?: true, view: Fixture.PreloadedLive, queries: 2]
  end

  defp drive("P6", conn) do
    assert get(conn, "/plain/posts").status == 200
    [kind: :request, path: "/plain/posts", queries: 11]
  end

  defp drive("P4", conn) do
    view = posts_view(conn)
    send(view.pid, :refresh)
    render(view)
    [kind: :other, queries: 10]
  end

  defp drive("P7", conn) do
    conn |> posts_view() |> render_click("badges", %{})
    [kind: :render, connected?: true, queries: 10]
  end

  defp drive("P3", conn) do
    conn |> posts_view() |> render_click("cards", %{})
    [kind: :lc_update, queries: 10]
  end

  defp drive("P8", conn) do
    view = posts_view(conn)
    render_click(view, "cards", %{})
    view |> with_target("#card-1") |> render_click("like", %{})
    [kind: :lc_handle_event, event: "like", queries: 4]
  end

  defp drive("N3" <> _, conn) do
    {:ok, _view, _html} = live(conn, "/posts?view=paged")
    [kind: :handle_params, connected?: true, queries: 3]
  end

  defp drive("X1", conn) do
    [first | _] = Repo.all(Post)
    conn |> posts_view() |> render_click("save", %{"id" => first.id})
    [kind: :handle_event, event: "save", queries: 1]
  end

  defp drive(id, conn) do
    {:handle_event, event} = Expectations.scenario(id).unit
    conn |> posts_view() |> render_click(event, %{})

    queries =
      case id do
        "N6" -> 7
        "N5" <> _ -> 2
        _ -> Expectations.scenario(id).queries
      end

    [kind: :handle_event, event: event, queries: queries]
  end

  defp hint_of(%Finding{hint: %{kind: :uncertain}}), do: :uncertain
  defp hint_of(%Finding{hint: %{kind: kind, schema: s, association: a}}), do: {kind, s, a}

  describe "FR11, FR12: every planted N+1 is found" do
    for %{id: id, verdict: {:n_plus_one, count}} = scenario <- Expectations.scenarios() do
      @scenario scenario
      test "#{id}: one N+1 with count #{count}, its call site and hint #{inspect(scenario.hint)}",
           %{conn: conn} do
        unit = unit!(drive(@scenario.id, conn))

        # the only finding in the unit: its repeated lookups are not reported
        # again as duplicates
        assert [%Finding{type: :n_plus_one} = finding] = unit.findings
        assert finding.count == unquote(count)
        assert hint_of(finding) == @scenario.hint
        assert is_binary(Finding.hint_text(finding))

        case @scenario.id do
          "P5" ->
            # the query is the Task function's tail call (DESIGN.md section 5)
            assert finding.call_site_status == :initial_call
            assert finding.call_site.module == PostsLive

          "P9" ->
            # no stacktrace: grouped by fingerprint alone
            assert finding.call_site == nil
            assert finding.call_site_status == :disabled
            assert Finding.hint_text(finding) == "consider preloading"

          id ->
            assert finding.call_site.line == Expectations.line(id)
            assert Path.expand(finding.call_site.file) == Expectations.source_file()
        end
      end
    end

    test "FR11 acceptance: 10 posts with their comments give one finding with count 10; the preloaded version none",
         %{conn: conn} do
      unit = unit!(drive("P1", conn))

      assert [%Finding{type: :n_plus_one, count: 10, source: "comments"} = finding] =
               unit.findings

      assert Finding.hint_text(finding) == "preload(:comments) on Fixture.Post"

      Sightline.reset()
      preloaded = unit!(drive("N1", conn))
      assert preloaded.findings == []
    end

    test "repeated lookups inside an N+1 are counted in it (P2: 10 lookups of 3 authors)",
         %{conn: conn} do
      unit = unit!(drive("P2", conn))
      assert [%Finding{count: 10, repeats: 7}] = unit.findings
    end
  end

  describe "FR11: no true negative is flagged" do
    for %{id: id, verdict: :none} <- Expectations.scenarios() do
      @id id
      test "#{id}", %{conn: conn} do
        unit = unit!(drive(@id, conn))
        assert unit.findings == []
      end
    end
  end

  describe "FR13: duplicate queries" do
    test "N5: the same SQL with the same parameters twice, from two call sites", %{conn: conn} do
      unit = unit!(drive("N5a", conn))

      assert [%Finding{type: :duplicate, count: 2, source: "posts", hint: nil} = dup] =
               unit.findings

      assert Enum.map(dup.call_sites, & &1.line) == [
               Expectations.line("N5a"),
               Expectations.line("N5b")
             ]

      assert Finding.hint_text(dup) == nil
    end

    # Ecto reports the table of a write, so a write between two equal reads
    # ends the run (the later read can return different data)
    test "a write to the same table between two equal reads ends the run" do
      Repo.get(Fixture.Author, 1)
      Repo.update_all(Fixture.Author, set: [name: "renamed"])
      Repo.get(Fixture.Author, 1)

      assert unit!(kind: :background, queries: 3).findings == []
    end

    test "so does a write to a table the read joins" do
      import Ecto.Query

      count = fn ->
        Repo.aggregate(from(c in Fixture.Comment, join: p in Post, on: p.id == c.post_id), :count)
      end

      count.()
      Repo.update_all(Post, set: [title: "renamed"])
      count.()

      assert unit!(kind: :background, queries: 3).findings == []
    end

    test "a write to another table does not" do
      Repo.get(Fixture.Author, 1)
      Repo.update_all(Post, set: [title: "renamed"])
      Repo.get(Fixture.Author, 1)

      assert [%Finding{type: :duplicate, count: 2, source: "authors"}] =
               unit!(kind: :background, queries: 3).findings
    end
  end

  describe "FR11: the same query repeated is a duplicate, not an N+1" do
    test "three equal lookups from one line are one duplicate with count 3, without a hint" do
      for _ <- 1..3, do: Repo.get(Fixture.Author, 1)

      assert [%Finding{type: :duplicate, count: 3, hint: nil}] =
               unit!(kind: :background, queries: 3).findings
    end
  end

  describe "FR11 with FR9: counts cover queries past the per-unit cap" do
    test "an N+1 of 10 is counted as 10 when only 5 queries are kept", %{conn: conn} do
      :ok =
        Sightline.attach(
          repos: [Repo, Fixture.RepoNoStack],
          otp_apps: [:sightline],
          max_queries_per_unit: 5
        )

      view = posts_view(conn)
      Sightline.reset()
      render_click(view, "load_authors", %{})

      unit = unit!(kind: :handle_event, event: "load_authors", queries: 10)
      assert length(unit.queries) == 5
      assert unit.dropped_queries == 5
      assert [%Finding{type: :n_plus_one, count: 10}] = unit.findings
    end
  end

  describe "FR11: the threshold is configurable" do
    test "N4 (2 runs) is flagged at threshold 2; P1 (10 runs) is not at 11", %{conn: conn} do
      opts = [repos: [Repo, Fixture.RepoNoStack], otp_apps: [:sightline]]
      :ok = Sightline.attach([n_plus_one_threshold: 2] ++ opts)

      unit = unit!(drive("N4", conn))
      assert [%Finding{type: :n_plus_one, count: 2}] = unit.findings

      :ok = Sightline.attach([n_plus_one_threshold: 11] ++ opts)
      Sightline.reset()
      unit = unit!(drive("P1", conn))
      assert unit.findings == []
    end
  end

  describe "0.1 exit criterion: one session over the whole fixture app" do
    test "exactly the planted N+1s and the planted duplicate are flagged", %{conn: conn} do
      view = posts_view(conn)

      for event <- ~w(save load_authors stats preload_all twice dup bulk_insert no_stack_loop) do
        args = if event == "save", do: %{"id" => hd(Repo.all(Post)).id}, else: %{}
        render_click(view, event, args)
      end

      send(view.pid, :refresh)
      render(view)
      render_click(view, "badges", %{})
      render_click(view, "cards", %{})
      view |> with_target("#card-1") |> render_click("like", %{})
      assert get(build_conn(), "/plain/posts").status == 200
      {:ok, _view, _html} = live(build_conn(), "/preloaded")
      {:ok, _view, _html} = live(build_conn(), "/posts?view=paged")

      expected =
        Enum.sort([
          # P1 runs in each connected mount of PostsLive (two in this session)
          {"P1", :n_plus_one, 10},
          {"P1", :n_plus_one, 10},
          {"P2", :n_plus_one, 10},
          {"P3", :n_plus_one, 10},
          {"P4", :n_plus_one, 10},
          {"P5", :n_plus_one, 10},
          {"P6", :n_plus_one, 10},
          {"P7", :n_plus_one, 10},
          {"P8", :n_plus_one, 3},
          {"P9", :n_plus_one, 10},
          {"N5a", :duplicate, 2}
        ])

      lines = Map.new(Expectations.scenarios(), &{Expectations.line(&1.id), &1.id})

      found = fn ->
        for unit <- Sightline.units(), f <- unit.findings do
          id =
            cond do
              f.call_site == nil -> "P9"
              f.call_site_status == :initial_call -> "P5"
              true -> Map.get(lines, f.call_site.line, {:unexpected, f.call_site})
            end

          {id, f.type, f.count}
        end
        |> Enum.sort()
      end

      eventually(fn -> found.() == expected end, 2_000)
    end
  end

  test "Hint.text of every hint kind is one line" do
    for hint <- [
          %{kind: :preload, schema: Post, association: :comments},
          %{kind: :aggregate, schema: Post, association: :comments, foreign_key: "post_id"},
          %{kind: :uncertain},
          nil
        ] do
      refute Hint.text(hint) =~ "\n"
    end
  end
end
