defmodule Fixture.Expectations do
  @moduledoc false
  # The fixture app's manifest: every planted N+1 (P*) and true negative
  # (N*, X1) with the unit of work its queries must be attributed to (FR6,
  # FR7) and its expected verdict for the analysis step (FR11-FR13, build
  # order step 2).
  #
  # Call sites are found by marker: `# sightline:<ID>` sits on its own line
  # directly above the line that issues the query.

  @source Path.expand("web.ex", __DIR__)

  # `hint` is the FR12 suggestion for an N+1: {kind, schema, association},
  # or :uncertain. Post and Comment both belong_to Author, so a lookup by
  # authors.id is only named when the unit read one of their tables first.
  @scenarios [
    %{
      id: "P1",
      unit: :mount,
      queries: 10,
      verdict: {:n_plus_one, 10},
      hint: {:preload, Fixture.Post, :comments}
    },
    %{
      id: "P2",
      unit: {:handle_event, "load_authors"},
      queries: 10,
      verdict: {:n_plus_one, 10},
      hint: :uncertain
    },
    %{id: "P3", unit: :lc_update, queries: 10, verdict: {:n_plus_one, 10}, hint: :uncertain},
    %{id: "P4", unit: :other, queries: 10, verdict: {:n_plus_one, 10}, hint: :uncertain},
    %{
      id: "P5",
      unit: {:handle_event, "stats"},
      queries: 10,
      verdict: {:n_plus_one, 10},
      hint: {:aggregate, Fixture.Post, :comments}
    },
    %{
      id: "P6",
      unit: :request,
      queries: 10,
      verdict: {:n_plus_one, 10},
      hint: {:preload, Fixture.Post, :author}
    },
    %{id: "P7", unit: :render, queries: 10, verdict: {:n_plus_one, 10}, hint: :uncertain},
    %{
      id: "P8",
      unit: {:lc_handle_event, "like"},
      queries: 3,
      verdict: {:n_plus_one, 3},
      hint: {:preload, Fixture.Comment, :author}
    },
    %{
      id: "P9",
      unit: {:handle_event, "no_stack_loop"},
      queries: 10,
      verdict: {:n_plus_one, 10},
      hint: :uncertain
    },
    %{id: "N1", unit: :mount, queries: 2, verdict: :none},
    %{id: "N2", unit: {:handle_event, "preload_all"}, queries: 2, verdict: :none},
    %{id: "N3a", unit: :handle_params, queries: 1, verdict: :none},
    %{id: "N3b", unit: :handle_params, queries: 1, verdict: :none},
    %{id: "N3c", unit: :handle_params, queries: 1, verdict: :none},
    %{id: "N4", unit: {:handle_event, "twice"}, queries: 2, verdict: :none},
    %{id: "N5a", unit: {:handle_event, "dup"}, queries: 1, verdict: {:duplicate, 2}},
    %{id: "N5b", unit: {:handle_event, "dup"}, queries: 1, verdict: {:duplicate, 2}},
    # writes in a loop are not analysed (spec decision, DESIGN.md section 6)
    %{id: "N6", unit: {:handle_event, "bulk_insert"}, queries: 5, verdict: :none},
    %{id: "X1", unit: {:handle_event, "save"}, queries: 1, verdict: :none}
  ]

  def scenarios, do: @scenarios
  def scenario(id), do: Enum.find(@scenarios, &(&1.id == id)) || raise("no scenario #{id}")
  def source_file, do: @source

  @doc "The line that issues the query marked `# sightline:<id>`."
  def line(id) do
    marker = "# sightline:#{id}"

    @source
    |> File.read!()
    |> String.split("\n")
    |> Enum.with_index(1)
    |> Enum.find_value(fn {text, n} -> if String.trim(text) == marker, do: n + 1 end) ||
      raise "marker #{marker} not found in #{@source}"
  end
end
